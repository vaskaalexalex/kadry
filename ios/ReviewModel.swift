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

    private struct Archive: Codable {
        var items: [Entry] = []
        var deleted = 0
        var deletedVideos = 0
        // Optional additions keep previously saved v1.0 sessions decodable.
        var day: Date?
        var lastDay: Date?
        var deferredBin: [String]?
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
    private var loading: Task<Void, Never>?
    private var undoPairs: [[Int]] = []
    private var recommended: Int?
    private var dayCandidates: [Date]?

    var deleted: Int { archive.deleted }
    var deletedVideos: Int { archive.deletedVideos }
    var reviewDay: Date? { archive.day }
    var dayMode: Bool { reviewDay != nil }
    var limitedAccess: Bool { access == .limited }
    var seenCount: Int { seen.count }
    var canUndo: Bool { !busy && !undoPairs.isEmpty && kad_can_undo() != 0 }
    private var hasSavedQueue: Bool { !archive.items.isEmpty || archive.deferredBin?.isEmpty == false }

    init() {
        access = library.status
        do {
            if let data = defaults.data(forKey: Self.archiveKey) {
                archive = try JSONDecoder().decode(Archive.self, from: data)
            }
            if FileManager.default.fileExists(atPath: Self.historyURL.path) {
                seen = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: Self.historyURL))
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
        busy = true
        progress = 0
        defer {
            busy = false
            loading = nil
        }
        let task = Task {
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
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func prepare(_ batch: [PHAsset], restoring entries: [Entry],
                         day: Date? = nil, remaining: Int = 0) async throws {
        // Bound simultaneous iCloud requests, keep only the analysis pixels
        // and preserve the original order regardless of callback order.
        var samples = [[UInt8]?](repeating: nil, count: batch.count)
        for start in stride(from: 0, to: batch.count, by: 4) {
            try Task.checkCancellation()
            let end = min(start + 4, batch.count)
            await withTaskGroup(of: (Int, [UInt8]?).self) { group in
                for i in start..<end where batch[i].mediaType == .image {
                    group.addTask { [library] in
                        (i, try? await library.rgba(batch[i]))
                    }
                }
                for await (i, pixels) in group { samples[i] = pixels }
            }
            progress = Double(end) / Double(batch.count)
        }
        try Task.checkCancellation()
        guard [.authorized, .limited].contains(library.status) else {
            clearMemory()
            error = "Доступ к медиатеке изменился."
            return
        }

        // Build Rust state synchronously. An interrupted load must never leave
        // the UI referring to positions from a partially populated Rust array.
        let prior = Dictionary(entries.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        // A limited selection can change while a thumbnail is downloading.
        // Only pass assets that are still accessible to the review engine.
        let allowed = matchingDay(library.assets(ids: batch.map(\.localIdentifier)), day: day)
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
        let positions = Dictionary(uniqueKeysWithValues: batch.enumerated().map { ($1.localIdentifier, $0) })
        var bursts: [String: UInt32] = [:]
        var dates: [Date: UInt32] = [:]
        let calendar = Calendar.current
        kad_reset()
        for asset in allowed {
            let sample = positions[asset.localIdentifier].flatMap { samples[$0] }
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
            if let date = asset.creationDate {
                let start = calendar.startOfDay(for: date)
                if dates[start] == nil { dates[start] = UInt32(dates.count + 1) }
                dayCode = dates[start] ?? 0
            }
            kad_add_day(valid ? 1 : 0, library.canRemove(asset) ? 0 : 1, burst, dayCode)
        }
        kad_prepare()
        for (i, asset) in allowed.enumerated() {
            if let state = prior[asset.localIdentifier], state == 1 || state == 2 {
                _ = kad_mark(UInt32(i), state)
            }
        }
        assets = allowed
        archive.day = allowed.isEmpty ? nil : day
        if let day = archive.day { archive.lastDay = day }
        remainingToday = allowed.isEmpty ? 0 : remaining
        undoPairs.removeAll()
        sync()
    }

    func mark(_ i: Int, keep: Bool) {
        guard !busy, assets.indices.contains(i) else { return }
        if !keep && isProtected(i) {
            error = "Нельзя удалить обложку серии или защищённый файл. Проверьте его в «Фото»."
            return
        }
        guard kad_mark(UInt32(i), keep ? 1 : 2) != 0 else { return }
        undoPairs.append(pair)
        sync()
    }

    func choose(_ i: Int) {
        guard !busy, series.contains(i), kad_choose(UInt32(i)) != 0 else { return }
        undoPairs.append(pair)
        sync()
    }

    func comparePair(keeping i: Int?) {
        guard !busy, pair.count == 2, !pair.contains(where: isProtected),
              i == nil || i == pair[0] || i == pair[1] else { return }
        let mask: UInt32 = i == nil ? 3 : (i == pair[0] ? 1 : 2)
        guard kad_pair(UInt32(pair[0]), UInt32(pair[1]), mask) != 0 else { return }
        undoPairs.append(pair)
        sync()
    }

    func undo() {
        guard canUndo else { return }
        kad_undo()
        sync(restoringPair: undoPairs.removeLast())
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
            undoPairs.removeAll()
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
        if !keptIDs.isEmpty, !saveHistory(seen.union(keptIDs)) { return }
        if let day = reviewDay, remainingToday == 0, processed == assets.count {
            dayCandidates?.removeAll { $0 == day }
        }
        archive.day = nil
        clearMemory()
        sync()
    }

    func resetHistory() {
        guard !busy, saveHistory([]) else { return }
        dayCandidates = nil
        exhausted = false
    }

    // Only rewrite the potentially large history once per batch. Choices and
    // cumulative counts are persisted together in a separate, small archive.
    private func saveHistory(_ ids: Set<String>) -> Bool {
        do {
            let url = Self.historyURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(ids).write(to: url, options: .atomic)
            seen = ids
            return true
        } catch {
            self.error = "Не удалось сохранить историю разбора."
            return false
        }
    }

    private func clearMemory() {
        kad_reset()
        assets = []
        current = 0
        bin = []
        kept = 0
        series = []
        pair = []
        processed = 0
        remainingToday = 0
        undoPairs.removeAll()
        recommended = nil
    }
}
