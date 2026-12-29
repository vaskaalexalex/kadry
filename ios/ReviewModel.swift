import Combine
import Foundation
#if !MOCK_LIBRARY
import Photos
#endif

/// One model owns the main-thread Rust review engine for the app's lifetime.
@MainActor
final class ReviewModel: ObservableObject {
    let library = PhotoLibrary()
    @Published private(set) var assets: [PHAsset] = []
    @Published private(set) var current = 0
    @Published private(set) var bin: [Int] = []
    @Published private(set) var kept = 0
    @Published private(set) var series: [Int] = []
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
    private var undoDepth = 0
    private var recommended: Int?

    var deleted: Int { archive.deleted }
    var deletedVideos: Int { archive.deletedVideos }
    var seenCount: Int { seen.count }
    var canUndo: Bool { !busy && undoDepth > 0 && kad_can_undo() != 0 }

    init() {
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

    func isProtected(_ i: Int) -> Bool {
        !assets.indices.contains(i) || !library.canRemove(assets[i])
    }

    /// Check existing access only. Launching the app must never display a system prompt.
    func resume() async {
        guard !busy, !archive.items.isEmpty else { return }
        guard [.authorized, .limited].contains(library.status) else {
            // Keep the saved queue for when access is restored.
            clearMemory()
            error = "Чтобы продолжить разбор, разрешите доступ к «Фото» в настройках."
            return
        }
        let restored = library.assets(ids: archive.items.map(\.id))
        if !assets.isEmpty, restored == assets { return }
        await load { [self] in
            try await prepare(restored, restoring: archive.items)
        }
    }

    func start(ids: [String]? = nil) async {
        guard !busy else { return }
        error = nil
        if !assets.isEmpty {
            finish()
            guard assets.isEmpty else { return }
        }
        await load { [self] in
            let status = await library.requestAccess()
            try Task.checkCancellation()
            guard [.authorized, .limited].contains(status) else {
                error = "Разрешите доступ к «Фото» в настройках iPhone."
                return
            }
            if !archive.items.isEmpty {
                // A saved queue was hidden while access was revoked. Never replace
                // a pending deletion with a new selection.
                let restored = library.assets(ids: archive.items.map(\.id))
                try await prepare(restored, restoring: archive.items)
                if !restored.isEmpty { return }
            }
            exhausted = false
            let batch: [PHAsset]
            if let ids {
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
            } else {
                batch = try await library.unseen(excluding: seen, limit: 80)
                guard !batch.isEmpty else {
                    exhausted = true
                    return
                }
            }
            try await prepare(batch, restoring: [])
        }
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

    private func prepare(_ batch: [PHAsset], restoring entries: [Entry]) async throws {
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
        let allowed = library.assets(ids: batch.map(\.localIdentifier))
        let positions = Dictionary(uniqueKeysWithValues: batch.enumerated().map { ($1.localIdentifier, $0) })
        var bursts: [String: UInt32] = [:]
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
            kad_add(valid ? 1 : 0, library.canRemove(asset) ? 0 : 1, burst)
        }
        kad_prepare()
        for (i, asset) in allowed.enumerated() {
            if let state = prior[asset.localIdentifier], state == 1 || state == 2 {
                _ = kad_mark(UInt32(i), state)
            }
        }
        assets = allowed
        undoDepth = 0
        sync()
    }

    func mark(_ i: Int, keep: Bool) {
        guard !busy, assets.indices.contains(i) else { return }
        if !keep && isProtected(i) {
            error = "Нельзя удалить обложку серии или защищённый файл. Проверьте его в «Фото»."
            return
        }
        guard kad_mark(UInt32(i), keep ? 1 : 2) != 0 else { return }
        undoDepth += 1
        sync()
    }

    func choose(_ i: Int) {
        guard !busy, series.contains(i), kad_choose(UInt32(i)) != 0 else { return }
        undoDepth += 1
        sync()
    }

    func undo() {
        guard canUndo else { return }
        kad_undo()
        undoDepth -= 1
        sync()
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
            undoDepth = 0
            archive.deleted += reviewed.count
            archive.deletedVideos += reviewed.filter { $0.mediaType == .video }.count
            sync()
        } catch is CancellationError {
            // The system dialog was dismissed. Keep the queue available for review.
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func sync() {
        current = Int(kad_current())
        let states = assets.indices.map { kad_state(UInt32($0)) }
        bin = states.indices.filter { states[$0] == 2 }
        kept = states.filter { $0 == 1 }.count
        let group = kad_group(UInt32(current))
        let pending = states.indices.filter {
            group != 0 && states[$0] == 0 && kad_group(UInt32($0)) == group
        }
        series = pending.count < 2 ? [] : pending
        recommended = series.first { kad_best(UInt32($0)) != 0 } ?? series.max {
            kad_score(UInt32($0)) < kad_score(UInt32($1))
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
        guard saveHistory(seen.union(keptIDs)) else { return }
        clearMemory()
        sync()
    }

    func resetHistory() {
        guard !busy, saveHistory([]) else { return }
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
        undoDepth = 0
        recommended = nil
    }
}
