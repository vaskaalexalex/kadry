import Combine
import Foundation
#if !MOCK_LIBRARY
import Photos
#endif

// Discovery and pagination use PhotoKit metadata only. The array of dates is
// intentionally unweighted: a day with one photo gets the same chance as 500.
enum DaySelection {
    struct Page {
        let ids: [String]
        let remaining: Int
    }

    /// Input must be ordered newest first. Convert one timestamp per eligible
    /// day, and avoid building an array of all accessible media or identifiers.
    static func dates(count: Int, excluding seen: Set<String>, calendar: Calendar,
                      assetAt: (Int) -> PHAsset) throws -> [Date] {
        var dates: [Date] = []
        for start in stride(from: 0, to: count, by: 256) {
            try Task.checkCancellation()
            autoreleasepool {
                for i in start..<min(start + 256, count) {
                    let asset = assetAt(i)
                    guard let date = asset.creationDate else { continue }
                    if let newest = dates.last, date >= newest { continue }
                    if asset.isHidden || (!seen.isEmpty && seen.contains(asset.localIdentifier)) { continue }
                    dates.append(calendar.startOfDay(for: date))
                }
            }
        }
        return dates
    }

    /// Group by burst even if timestamps interleave. Count the entire day, but
    /// retain only groups starting in the first 80. Defer a burst that would
    /// straddle the boundary, except when the burst alone exceeds the limit.
    static func page(count: Int, excluding seen: Set<String>, assetAt: (Int) -> PHAsset) throws -> Page {
        let limit = 80
        var total = 0
        var groups: [[String]] = []
        var bursts: [String: Int] = [:]
        for start in stride(from: 0, to: count, by: 256) {
            try Task.checkCancellation()
            autoreleasepool {
                for i in start..<min(start + 256, count) {
                    let asset = assetAt(i)
                    guard !asset.isHidden, !seen.contains(asset.localIdentifier) else { continue }
                    if let burst = asset.burstIdentifier, let index = bursts[burst] {
                        if groups[index].count < limit { groups[index].append(asset.localIdentifier) }
                    } else if total < limit {
                        if let burst = asset.burstIdentifier { bursts[burst] = groups.count }
                        groups.append([asset.localIdentifier])
                    }
                    total += 1
                }
            }
        }
        var ids: [String] = []
        for group in groups {
            guard ids.count + group.count <= limit else { break }
            ids.append(contentsOf: group)
        }
        return Page(ids: ids, remaining: total - ids.count)
    }
}

/// A permutation of lightweight offsets into one immutable PhotoKit snapshot.
/// Pull a few chronological neighbours of each random photo so Rust can find
/// similar frames without eagerly requesting the whole library from iCloud.
@MainActor
final class ShuffleDeck {
    private let assetAt: (Int) -> PHAsset
    private let burst: (String) -> [PHAsset]
    private let count: Int
    private var offsets: [Int]
    private var used: Set<String>

    init(count: Int, excluding: Set<String>, assetAt: @escaping (Int) -> PHAsset,
         burst: @escaping (String) -> [PHAsset]) {
        self.count = count
        self.offsets = Array(0..<count).shuffled()
        self.used = excluding
        self.assetAt = assetAt
        self.burst = burst
    }

    func next() async throws -> [PHAsset] {
        var page: [PHAsset] = []
        let calendar = Calendar.current
        func include(_ asset: PHAsset) {
            if !asset.isHidden, asset.mediaType == .image, used.insert(asset.localIdentifier).inserted {
                page.append(asset)
            }
        }
        while page.count < 16, let offset = offsets.popLast() {
            if offsets.count.isMultiple(of: 64) { await Task.yield() }
            try Task.checkCancellation()
            let first = assetAt(offset)
            guard !first.isHidden, first.mediaType == .image, !used.contains(first.localIdentifier) else { continue }
            include(first)
            if let id = first.burstIdentifier {
                // Pull complete bursts even when timestamps are interleaved.
                // Cap exceptional bursts at 80 images, as in the day picker.
                let limit = page.count + 79
                for other in burst(id) {
                    if page.count == limit { break }
                    include(other)
                }
            } else if let date = first.creationDate {
                for i in max(0, offset - 4)..<min(count, offset + 5) where i != offset {
                    let other = assetAt(i)
                    guard other.burstIdentifier == nil, let time = other.creationDate,
                          abs(time.timeIntervalSince(date)) <= 90, calendar.isDate(time, inSameDayAs: date)
                    else { continue }
                    include(other)
                }
            }
        }
        page.shuffle()
        return page
    }
}

/// One model owns the main-thread Rust review engine for the app's lifetime.
@MainActor
final class ReviewModel: ObservableObject {
    let library = PhotoLibrary()
    @Published private(set) var assets: [PHAsset] = []
    @Published private(set) var current = 0
    @Published private(set) var bin: [Int] = []
    @Published private(set) var kept = 0
    @Published private(set) var series: [Int] = []
    @Published private(set) var pair: [Int] = []
    @Published private(set) var processed = 0
    @Published private(set) var remainingToday = 0
    @Published private(set) var access: PHAuthorizationStatus
    @Published private(set) var busy = false
    @Published private(set) var deleting = false
    @Published private(set) var progress = 0.0
    @Published private(set) var exhausted = false
    @Published var error: String?

    private struct Entry: Codable {
        let id: String
        let state: UInt32
    }

    // A replay starts a fresh photo deck without forgetting the history used
    // by "Recent" or day mode (including videos).
    private struct History: Codable {
        var seen: Set<String>
        var replay: Set<String>?
    }

    private struct Archive: Codable {
        var items: [Entry] = []
        var deleted = 0
        var deletedVideos = 0
        // Optional additions keep previously saved v1.0 sessions decodable.
        var day: Date?
        var lastDay: Date?
        var deferredBin: [String]?
        var shuffleCount: Int?
        var shuffleEnd: Bool?
    }

    private enum Source {
        case recent, selection([String]), random, next(Date)
    }

    private static let archiveKey = "kadry.review.v1"
    #if MOCK_LIBRARY
    private static let historyURL = URL.currentDirectory().appendingPathComponent("kept.json")
    private let defaults = Defaults.store
    #else
    private static let historyURL = URL.applicationSupportDirectory.appendingPathComponent("kept.json")
    private let defaults = UserDefaults.standard
    #endif
    @Published private var archive = Archive()
    @Published private var seen: Set<String> = []
    private var replay: Set<String>?
    private var loading: Task<Void, Never>?
    private struct Undo {
        var pair: [Int] = []
        var steps = 1
        var reviewed: [String] = []
    }
    private struct ShufflePage {
        let ids: [String]
        var samples: [String: [UInt8]]
    }
    private var undoStack: [Undo] = []
    private var deck: ShuffleDeck?
    private var upcoming: Task<ShufflePage, Error>?
    private var readyPage: ShufflePage?
    private var shuffleSamples: [String: [UInt8]] = [:]
    private var lastCard: String?
    private var recommended: Int?
    private var dayCandidates: [Date]?

    var deleted: Int { archive.deleted }
    var deletedVideos: Int { archive.deletedVideos }
    var reviewDay: Date? { archive.day }
    var dayMode: Bool { reviewDay != nil }
    var limitedAccess: Bool { access == .limited }
    var seenCount: Int { seen.count }
    var shuffleMode: Bool { archive.shuffleCount != nil }
    var shuffleCount: Int { archive.shuffleCount ?? 0 }
    var shuffleDone: Bool { shuffleMode && archive.shuffleEnd == true }
    var hasSession: Bool { !assets.isEmpty }
    var hasPendingBin: Bool { !bin.isEmpty || archive.deferredBin?.isEmpty == false }
    var canUndo: Bool { !busy && !undoStack.isEmpty && kad_can_undo() != 0 }
    private var hasSavedQueue: Bool { !archive.items.isEmpty || archive.deferredBin?.isEmpty == false }

    init() {
        access = library.status
        do {
            if let data = defaults.data(forKey: Self.archiveKey) {
                archive = try JSONDecoder().decode(Archive.self, from: data)
            }
            if FileManager.default.fileExists(atPath: Self.historyURL.path) {
                let data = try Data(contentsOf: Self.historyURL)
                if let history = try? JSONDecoder().decode(History.self, from: data) {
                    seen = history.seen
                    replay = history.replay
                } else {
                    seen = try JSONDecoder().decode(Set<String>.self, from: data)
                }
            }
        } catch {
            self.error = "Не удалось восстановить историю разбора."
        }
    }

    func isBest(_ i: Int) -> Bool { recommended == i }

    func score(_ i: Int) -> Int {
        assets.indices.contains(i) ? Int(kad_score(UInt32(i))) : 0
    }

    func focus(_ i: Int) -> Int {
        assets.indices.contains(i) ? Int(kad_focus(UInt32(i))) : 0
    }

    func light(_ i: Int) -> Int {
        assets.indices.contains(i) ? Int(kad_light(UInt32(i))) : 0
    }

    func analyzed(_ i: Int) -> Bool {
        assets.indices.contains(i) && kad_analyzed(UInt32(i)) != 0
    }

    func refreshAccess() {
        // The authorized subset may have changed without a status change.
        if !busy { invalidateDeck() }
        access = library.status
        dayCandidates = nil
        exhausted = false
    }

    func isProtected(_ i: Int) -> Bool {
        !assets.indices.contains(i) || !library.canRemove(assets[i])
    }

    /// Check existing access only. Launching the app must never display a system prompt.
    func resume() async {
        refreshAccess()
        guard !busy, hasSavedQueue else { return }
        guard [.authorized, .limited].contains(access) else {
            // Keep the saved queue for when access is restored.
            clearMemory()
            error = "Чтобы продолжить разбор, разрешите доступ к «Фото» в настройках."
            return
        }
        await load { [self] in
            try await restore()
        }
    }

    func start(ids: [String]? = nil) async {
        await begin(ids.map(Source.selection) ?? .recent)
    }

    func startRandomDay() async {
        await begin(.random)
    }

    func continueDay() async {
        guard let day = reviewDay else { return }
        await begin(.next(day))
    }

    func startShuffle() async {
        guard !busy else { return }
        error = nil
        await load { [self] in
            let status = await library.requestAccess()
            if status != access { refreshAccess() }
            try Task.checkCancellation()
            guard [.authorized, .limited].contains(status) else {
                clearMemory()
                error = "Разрешите доступ к «Фото» в настройках iPhone."
                return
            }
            if hasSavedQueue && assets.isEmpty { try await restore() }
            if shuffleMode && assets.indices.contains(current) { return }
            try await advanceShuffle()
        }
    }

    func continueShuffle() async {
        guard shuffleMode, !shuffleDone, !busy, current >= assets.count else { return }
        await startShuffle()
    }

    func reshuffle() async {
        guard shuffleDone, !busy else { return }
        error = nil
        await load { [self] in
            invalidateDeck()
            try await advanceShuffle(restart: true)
        }
    }

    /// Only the visible review screen calls this. Keep an actual end screen
    /// for an empty library, an all-binned library, or one remaining photo.
    func loopShuffleIfPossible() async {
        guard shuffleDone, !busy, current >= assets.count,
              [.authorized, .limited].contains(library.status) else { return }
        let excluded = Set(archive.items.filter { $0.state == 2 }.map(\.id)).union(archive.deferredBin ?? [])
        let test = library.shuffledPhotos(excluding: excluded)
        guard let sample = try? await test.next(), sample.count > 1, !Task.isCancelled,
              !busy, shuffleDone, current >= assets.count else { return }
        // The spinner removes the initiating view. Its task cancellation
        // should not itself cancel the next page, which has its own cancel UI.
        invalidateDeck()
        await startLoading { [self] in
            try await advanceShuffle(restart: true)
        }.value
    }

    private func invalidateDeck() {
        upcoming?.cancel()
        upcoming = nil
        readyPage = nil
        deck = nil
    }

    // Do not feed any prefetched pixels to the global Rust engine until the
    // user has decided the entire visible page. Undo, the basket and swipes
    // stay available while the next local previews are being fetched.
    private func nextShufflePage(restart: Bool = false) -> Task<ShufflePage, Error> {
        if let upcoming { return upcoming }
        let source: ShuffleDeck
        if let deck {
            source = deck
        } else {
            var excluded = restart ? [] : (replay ?? seen)
            for entry in archive.items where entry.state == 2 || (!restart && (shuffleMode || entry.state == 1)) {
                excluded.insert(entry.id)
            }
            excluded.formUnion(archive.deferredBin ?? [])
            source = library.shuffledPhotos(excluding: excluded)
            deck = source
        }
        let task = Task { [weak self, library] in
            while true {
                let batch = try await source.next()
                try Task.checkCancellation()
                let allowed = library.assets(ids: batch.map(\.localIdentifier))
                if !batch.isEmpty && allowed.isEmpty { continue }
                let samples = try await Self.sample(allowed, library: library, localOnly: true)
                let result = ShufflePage(ids: allowed.map(\.localIdentifier), samples: samples)
                try Task.checkCancellation()
                self?.readyPage = result
                return result
            }
        }
        upcoming = task
        return task
    }

    private func advanceShuffle(restart: Bool = false) async throws {
        var installed = false
        defer { if !installed { invalidateDeck() } }
        let page: ShufflePage
        while true {
            let task = nextShufflePage(restart: restart)
            let next = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            upcoming = nil
            readyPage = nil
            try Task.checkCancellation()
            guard [.authorized, .limited].contains(library.status) else {
                clearMemory()
                error = "Доступ к медиатеке изменился."
                return
            }
            if next.ids.isEmpty || !library.assets(ids: next.ids).isEmpty {
                page = next
                break
            }
        }
        installed = publish(page, restart: restart)
    }

    private func publish(_ page: ShufflePage, restart: Bool) -> Bool {
        if page.ids.isEmpty && shuffleMode && !restart {
            // Preserve the live undo stack right up to the last photo.
            archive.shuffleEnd = true
            sync()
            return false
        }
        // Carry only the most recent swipe/series into the next page, so
        // undo still works on the very first card of a new page.
        let last = shuffleMode && !restart ? (undoStack.last?.reviewed ?? []) : []
        let bridge = Set(last)
        let saved = archive.items.filter { $0.state == 1 && !bridge.contains($0.id) }.map(\.id)
        if !saveKept(saved, replayFromStart: restart) { return false }
        let oldBin = archive.items.filter { $0.state == 2 && !bridge.contains($0.id) }
        let deferred = (archive.deferredBin ?? []).map { Entry(id: $0, state: 2) }
        let recent = archive.items.filter { bridge.contains($0.id) }
        let entries = oldBin + deferred + recent
        var ids = page.ids
        if restart, ids.count > 1, ids.first == lastCard { ids.swapAt(0, 1) }
        let allowed = library.assets(ids: entries.map(\.id) + ids)
        var samples = page.samples
        for id in last { samples[id] = shuffleSamples[id] }
        archive.shuffleCount = restart ? 0 : shuffleCount
        archive.shuffleEnd = page.ids.isEmpty
        exhausted = false
        install(allowed, restoring: entries, samples: samples, bridge: bridge)
        return true
    }

    private func restore() async throws {
        let day = archive.items.isEmpty ? nil : reviewDay
        var known: Set<String> = []
        let entries = (archive.items + (archive.deferredBin ?? []).map { Entry(id: $0, state: 2) })
            .filter { known.insert($0.id).inserted }
        let restored = matchingDay(library.assets(ids: entries.map(\.id)), day: day)
        var remaining = 0
        if let day, let interval = Calendar.current.dateInterval(of: .day, for: day) {
            let excluding = seen.union(known)
            let page = try await library.dayPage(interval, excluding: excluding)
            remaining = page.ids.count + page.remaining
        }
        if !assets.isEmpty, restored == assets {
            remainingToday = remaining
            return
        }
        try await prepare(restored, restoring: entries, day: day, remaining: remaining)
    }

    private func matchingDay(_ items: [PHAsset], day: Date?) -> [PHAsset] {
        guard let day else { return items }
        let calendar = Calendar.current
        return items.filter { asset in
            guard let date = asset.creationDate else { return false }
            return calendar.isDate(date, inSameDayAs: day)
        }
    }

    private func begin(_ source: Source) async {
        guard !busy else { return }
        error = nil
        if !assets.isEmpty {
            finish()
            guard assets.isEmpty else { return }
        }
        invalidateDeck()
        await load { [self] in
            let status = await library.requestAccess()
            if status != access { refreshAccess() }
            try Task.checkCancellation()
            guard [.authorized, .limited].contains(status) else {
                error = "Разрешите доступ к «Фото» в настройках iPhone."
                return
            }
            if hasSavedQueue {
                // A saved queue was hidden while access was revoked. Never replace
                // a pending deletion with a new selection.
                try await restore()
                if !archive.items.isEmpty { return }
            }
            archive.shuffleCount = nil
            archive.shuffleEnd = nil
            exhausted = false
            let batch: [PHAsset]
            switch source {
            case .random:
                try await pickDay()
                return
            case .next(let day):
                if try await !openDay(day, calendar: .current) {
                    error = "За этот день больше нет доступных кадров. Выберите другой день."
                }
                return
            case .selection(let ids):
                var unique: Set<String> = []
                let ordered = ids.filter { unique.insert($0).inserted }
                batch = library.assets(ids: ordered)
                guard !batch.isEmpty else {
                    error = "Выбранные файлы недоступны. Проверьте доступ к ним в настройках «Фото»."
                    return
                }
                if batch.count != ordered.count {
                    error = "Некоторые файлы недоступны. В разбор добавлены только разрешённые."
                }
            case .recent:
                batch = try await library.unseen(excluding: seen, limit: 80)
                guard !batch.isEmpty else {
                    exhausted = true
                    return
                }
            }
            try await prepare(batch, restoring: [])
        }
    }

    private func pickDay() async throws {
        let calendar = Calendar.current
        if dayCandidates == nil {
            dayCandidates = try await library.availableDays(excluding: seen, calendar: calendar)
        }
        var options = dayCandidates ?? []
        // The last viewed day is a fallback if every other day is exhausted.
        let previous = archive.lastDay.map { calendar.startOfDay(for: $0) }
        if let previous, let i = options.firstIndex(of: previous) {
            options.remove(at: i)
            options.shuffle()
            options.insert(previous, at: 0)
        } else {
            options.shuffle()
        }
        while let day = options.popLast() {
            try Task.checkCancellation()
            guard [.authorized, .limited].contains(library.status) else {
                refreshAccess()
                error = "Доступ к медиатеке изменился."
                return
            }
            if try await openDay(day, calendar: calendar) { return }
            dayCandidates?.removeAll { $0 == day }
        }
        exhausted = true
    }

    private func openDay(_ day: Date, calendar: Calendar) async throws -> Bool {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return false }
        let page = try await library.dayPage(interval, excluding: seen)
        try Task.checkCancellation()
        let batch = matchingDay(library.assets(ids: page.ids), day: day)
        guard !batch.isEmpty else { return false }
        try await prepare(batch, restoring: [], day: interval.start, remaining: page.remaining)
        return !assets.isEmpty
    }

    func cancel() { loading?.cancel() }

    private func load(_ operation: @escaping @MainActor () async throws -> Void) async {
        let task = startLoading(operation)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @discardableResult
    private func startLoading(_ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        busy = true
        progress = 0
        let task = Task {
            defer {
                self.busy = false
                self.loading = nil
                if self.shuffleMode, self.assets.indices.contains(self.current), !Task.isCancelled {
                    _ = self.nextShufflePage()
                }
            }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch is CancellationError {
                // The old archive stays intact until preparation succeeds.
            } catch {
                self.error = error.localizedDescription
            }
        }
        loading = task
        return task
    }

    private static func sample(_ batch: [PHAsset], library: PhotoLibrary, localOnly: Bool,
                               progress: (Double) -> Void = { _ in }) async throws -> [String: [UInt8]] {
        // Bound simultaneous iCloud requests, keep only the analysis pixels
        // and preserve the original order regardless of callback order.
        var samples: [String: [UInt8]] = [:]
        for start in stride(from: 0, to: batch.count, by: 4) {
            try Task.checkCancellation()
            let end = min(start + 4, batch.count)
            await withTaskGroup(of: (Int, [UInt8]?).self) { group in
                for i in start..<end where batch[i].mediaType == .image {
                    group.addTask { [library] in
                        (i, try? await library.rgba(batch[i], localOnly: localOnly))
                    }
                }
                for await (i, pixels) in group { samples[batch[i].localIdentifier] = pixels }
            }
            progress(Double(end) / Double(batch.count))
        }
        try Task.checkCancellation()
        return samples
    }

    private func prepare(_ batch: [PHAsset], restoring entries: [Entry],
                         day: Date? = nil, remaining: Int = 0) async throws {
        let decided = Set(entries.filter { $0.state != 0 }.map(\.id))
        let pending = shuffleMode ? batch.filter { !decided.contains($0.localIdentifier) } : batch
        let samples = try await Self.sample(pending, library: library, localOnly: shuffleMode) { self.progress = $0 }
        guard [.authorized, .limited].contains(library.status) else {
            clearMemory()
            error = "Доступ к медиатеке изменился."
            return
        }

        // A limited selection can change while a thumbnail is downloading.
        // Only pass assets that are still accessible to the review engine.
        let allowed = matchingDay(library.assets(ids: batch.map(\.localIdentifier)), day: day)
        install(allowed, restoring: entries, samples: samples, day: day, remaining: remaining)
    }

    // Build Rust state synchronously. An interrupted load must never leave
    // the UI referring to positions from a partially populated Rust array.
    private func install(_ allowed: [PHAsset], restoring entries: [Entry],
                         samples: [String: [UInt8]], day: Date? = nil, remaining: Int = 0,
                         bridge: Set<String> = []) {
        let prior = Dictionary(entries.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        if !entries.isEmpty {
            // A smaller selection in Settings or a changed capture date can
            // hide a prior choice. Retain the ID separately until it can be
            // shown in the bin again. Never include a hidden ID in a deletion.
            let visible = Set(allowed.map(\.localIdentifier))
            let missing = entries.filter { $0.state == 2 && !visible.contains($0.id) }.map(\.id)
            let waiting = library.status == .limited ? missing : library.assets(ids: missing).map(\.localIdentifier)
            if !waiting.isEmpty && archive.deferredBin != waiting {
                error = "Часть корзины недоступна. Эти файлы останутся в «Фото» до повторной проверки."
            }
            archive.deferredBin = waiting.isEmpty ? nil : waiting
        }
        var bursts: [String: UInt32] = [:]
        var dates: [Date: UInt32] = [:]
        let calendar = Calendar.current
        kad_reset()
        for (index, asset) in allowed.enumerated() {
            let sample = samples[asset.localIdentifier]
            let valid = sample?.count == 96 * 96 * 4
            if valid, let pixels = sample {
                pixels.withUnsafeBufferPointer { source in
                    kad_pixels().update(from: source.baseAddress!, count: source.count)
                }
            }
            var burst: UInt32 = 0
            if let id = asset.burstIdentifier {
                if bursts[id] == nil { bursts[id] = UInt32(bursts.count + 1) }
                burst = bursts[id] ?? 0
            }
            var dayCode: UInt32 = 0
            if bridge.contains(asset.localIdentifier) {
                // Keep the previous page's reversible group separate.
                dayCode = UInt32.max
            } else if let date = asset.creationDate {
                let start = calendar.startOfDay(for: date)
                if dates[start] == nil { dates[start] = UInt32(dates.count + 1) }
                dayCode = dates[start] ?? 0
            } else if shuffleMode && burst == 0 {
                // No capture day: do not infer a series from random photos.
                dayCode = UInt32.max - 1 - UInt32(index)
            }
            kad_add_day(valid ? 1 : 0, library.canRemove(asset) ? 0 : 1, burst, dayCode)
        }
        kad_prepare()
        var replayed: [String] = []
        for (i, asset) in allowed.enumerated() {
            if let state = prior[asset.localIdentifier], state == 1 || state == 2 {
                if kad_mark(UInt32(i), state) != 0, bridge.contains(asset.localIdentifier) {
                    replayed.append(asset.localIdentifier)
                }
            }
        }
        assets = allowed
        archive.day = allowed.isEmpty ? nil : day
        if let day = archive.day { archive.lastDay = day }
        remainingToday = allowed.isEmpty ? 0 : remaining
        shuffleSamples = shuffleMode ? samples : [:]
        undoStack = replayed.isEmpty ? [] : [Undo(steps: replayed.count, reviewed: replayed)]
        sync()
    }

    func mark(_ i: Int, keep: Bool) {
        guard !busy, assets.indices.contains(i) else { return }
        if !keep && isProtected(i) {
            error = "Нельзя удалить обложку серии или защищённый файл. Проверьте его в «Фото»."
            return
        }
        let pending = kad_state(UInt32(i)) == 0
        guard kad_mark(UInt32(i), keep ? 1 : 2) != 0 else { return }
        record(pending ? [i] : [])
    }

    func choose(_ i: Int) {
        guard !busy, series.contains(i), kad_choose(UInt32(i)) != 0 else { return }
        record(series)
    }

    private func record(_ reviewed: [Int]) {
        let ids = shuffleMode ? reviewed.map { assets[$0].localIdentifier } : []
        if shuffleMode && !ids.isEmpty {
            lastCard = assets[current].localIdentifier
            archive.shuffleCount = shuffleCount + ids.count
            archive.shuffleEnd = false
        }
        undoStack.append(Undo(pair: pair, reviewed: ids))
        sync()
        guard shuffleMode, !ids.isEmpty, current >= assets.count else { return }
        if let page = readyPage, [.authorized, .limited].contains(library.status),
           page.ids.isEmpty || !library.assets(ids: page.ids).isEmpty {
            // The common case is a synchronous card swap without showing
            // the loader between pages.
            readyPage = nil
            upcoming = nil
            if publish(page, restart: false) {
                _ = nextShufflePage()
            } else {
                invalidateDeck()
            }
        } else {
            startLoading { [self] in try await advanceShuffle() }
        }
    }

    func comparePair(keeping i: Int?) {
        guard !busy, pair.count == 2, !pair.contains(where: isProtected),
              i == nil || i == pair[0] || i == pair[1] else { return }
        let mask: UInt32 = i == nil ? 3 : (i == pair[0] ? 1 : 2)
        guard kad_pair(UInt32(pair[0]), UInt32(pair[1]), mask) != 0 else { return }
        undoStack.append(Undo(pair: pair))
        sync()
    }

    func undo() {
        guard canUndo else { return }
        let action = undoStack.removeLast()
        for _ in 0..<action.steps { kad_undo() }
        if shuffleMode && !action.reviewed.isEmpty {
            archive.shuffleCount = max(0, shuffleCount - action.reviewed.count)
            archive.shuffleEnd = false
        }
        sync(restoringPair: action.pair)
    }

    /// Called only from the user's final confirmation in the bin.
    func deleteBin() async {
        guard !busy, !bin.isEmpty else { return }
        busy = true
        deleting = true
        error = nil
        defer {
            deleting = false
            busy = false
        }
        let reviewed = bin.map { assets[$0] }
        do {
            try await library.delete(ids: reviewed.map(\.localIdentifier))
            kad_commit()
            undoStack.removeAll()
            archive.deleted += reviewed.count
            archive.deletedVideos += reviewed.filter { $0.mediaType == .video }.count
            sync()
        } catch is CancellationError {
            // The system dialog was dismissed. Keep the queue available for review.
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func sync(restoringPair: [Int] = []) {
        current = Int(kad_current())
        let states = assets.indices.map { kad_state(UInt32($0)) }
        bin = states.indices.filter { states[$0] == 2 }
        kept = states.filter { $0 == 1 }.count
        processed = states.filter { $0 != 0 }.count
        let group = kad_group(UInt32(current))
        let pending = states.indices.filter {
            group != 0 && states[$0] == 0 && kad_group(UInt32($0)) == group
        }
        series = pending.count < 2 ? [] : pending
        recommended = series.first { kad_best(UInt32($0)) != 0 } ?? series.max {
            kad_score(UInt32($0)) < kad_score(UInt32($1))
        }
        pair = []
        if dayMode, series.isEmpty, analyzed(current), !isProtected(current) {
            let candidates = states.indices.filter { states[$0] == 0 && $0 != current }
            let groups = Dictionary(grouping: candidates) { kad_group(UInt32($0)) }
            let singles = candidates.filter { i in
                let id = kad_group(UInt32(i))
                return (id == 0 || groups[id]?.count == 1) && analyzed(i) && !isProtected(i)
            }
            if restoringPair.count == 2 && restoringPair[0] == current && singles.contains(restoringPair[1]) {
                pair = restoringPair
            } else if let peer = singles.randomElement() {
                pair = [current, peer]
            }
        }
        archive.items = states.indices.compactMap { i in
            states[i] == 3 ? nil : Entry(id: assets[i].localIdentifier, state: states[i])
        }
        do {
            defaults.set(try JSONEncoder().encode(archive), forKey: Self.archiveKey)
        } catch {
            self.error = "Не удалось сохранить разбор."
        }
    }

    func finish() {
        guard !busy, !assets.isEmpty else { return }
        guard bin.isEmpty else {
            error = "Сначала проверьте корзину. Удалите или верните отмеченные файлы."
            return
        }
        let keptIDs = archive.items.filter { $0.state == 1 }.map(\.id)
        if !saveKept(keptIDs) { return }
        if let day = reviewDay, remainingToday == 0, processed == assets.count {
            dayCandidates?.removeAll { $0 == day }
        }
        archive.day = nil
        archive.shuffleCount = nil
        archive.shuffleEnd = nil
        clearMemory()
        sync()
    }

    func resetHistory() {
        guard !busy, saveHistory(History(seen: [])) else { return }
        invalidateDeck()
        dayCandidates = nil
        exhausted = false
    }

    // Only rewrite the potentially large history once per batch. Choices and
    // cumulative counts are persisted together in a separate, small archive.
    private func saveKept(_ ids: [String], replayFromStart: Bool = false) -> Bool {
        if ids.isEmpty && !replayFromStart { return true }
        let nextReplay = replayFromStart ? Set<String>() : replay?.union(ids)
        return saveHistory(History(seen: seen.union(ids), replay: nextReplay))
    }

    private func saveHistory(_ history: History) -> Bool {
        do {
            let url = Self.historyURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(history).write(to: url, options: .atomic)
            seen = history.seen
            replay = history.replay
            return true
        } catch {
            self.error = "Не удалось сохранить историю разбора."
            return false
        }
    }

    private func clearMemory() {
        invalidateDeck()
        shuffleSamples.removeAll()
        lastCard = nil
        kad_reset()
        assets = []
        current = 0
        bin = []
        kept = 0
        series = []
        pair = []
        processed = 0
        remainingToday = 0
        undoStack.removeAll()
        recommended = nil
    }
}
