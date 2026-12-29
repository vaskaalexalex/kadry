import Foundation
enum PHAuthorizationStatus: Equatable {case limited, authorized, denied}
enum Media: Equatable {case image, video}
final class PHAsset: Equatable {
    let localIdentifier: String
    let burstIdentifier: String?
    let mediaType: Media
    let locked: Bool
    let creationDate: Date?
    let isHidden: Bool
    let brightness: UInt8
    init(_ id: String, _ burst: String? = nil, _ media: Media = .image, locked: Bool = false,
         date: Date? = nil, hidden: Bool = false, brightness: UInt8 = 128) {
        localIdentifier = id
        burstIdentifier = burst
        mediaType = media
        self.locked = locked
        creationDate = date
        isHidden = hidden
        self.brightness = brightness
    }
    static func == (lhs: PHAsset, rhs: PHAsset) -> Bool {lhs === rhs}
}
@MainActor final class Defaults {
    static let store = Defaults()
    var archive: Data?
    func data(forKey: String) -> Data? { archive }
    func set(_ value: Data, forKey: String) { archive = value }
}
@MainActor final class PhotoLibrary {
    var status = PHAuthorizationStatus.authorized
    var permitted: Set<String>?
    var analyzedIDs: [String] = []
    var catalogScans = 0
    var unreadable: Set<String> = []
    enum Mode {case cancelled, rejected, success}
    var mode: Mode = .success
    var items = [PHAsset("a","burst",locked:true), PHAsset("b","burst"), PHAsset("c","burst"), PHAsset("d", nil, .video), PHAsset("e")]
    var deletedIDs: [String] = []
    var wait = 5
    func requestAccess() async -> PHAuthorizationStatus {status}
    func canRemove(_ a: PHAsset) -> Bool {!a.locked}
    var visible: [PHAsset] {
        items.filter {
            !$0.isHidden && (status == .authorized || (status == .limited && (permitted?.contains($0.localIdentifier) ?? true)))
        }
    }
    func assets(ids: [String]) -> [PHAsset] {
        let allowed = visible
        return ids.compactMap { id in allowed.first { $0.localIdentifier == id }}
    }
    func unseen(excluding seen:Set<String>,limit:Int) async throws -> [PHAsset] {
        Array(visible.filter { !seen.contains($0.localIdentifier) }.prefix(limit))
    }
    func shuffledPhotos(excluding seen: Set<String>) -> ShuffleDeck {
        catalogScans += 1
        let photos = visible.filter { $0.mediaType == .image }.sorted {
            ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast)
        }
        return ShuffleDeck(count: photos.count, excluding: seen, assetAt: { photos[$0] }) { id in
            photos.filter { $0.burstIdentifier == id }
        }
    }
    func availableDays(excluding seen: Set<String>, calendar: Calendar) async throws -> [Date] {
        catalogScans += 1
        let dated = visible.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        return try DaySelection.dates(count: dated.count, excluding: seen, calendar: calendar) { dated[$0] }
    }
    func dayPage(_ interval: DateInterval, excluding seen: Set<String>) async throws -> DaySelection.Page {
        let dated = visible.filter {
            guard let date = $0.creationDate else { return false }
            return date >= interval.start && date < interval.end
        }.sorted { $0.creationDate! < $1.creationDate! }
        return try DaySelection.page(count: dated.count, excluding: seen) { dated[$0] }
    }
    func rgba(_ a: PHAsset, localOnly: Bool = false) async throws -> [UInt8] {
        analyzedIDs.append(a.localIdentifier)
        try await Task.sleep(for:.milliseconds(wait))
        if unreadable.contains(a.localIdentifier) { throw CocoaError(.fileReadUnknown) }
        return Array(repeating:a.brightness,count:96*96*4)
    }
    func delete(ids: [String]) async throws {
        switch mode {
            case .cancelled: throw CancellationError()
            case .rejected: throw CocoaError(.fileNoSuchFile)
            case .success:
                deletedIDs = ids
                items.removeAll{ids.contains($0.localIdentifier)}
        }
    }
}
@main struct ReviewCheck {
    @MainActor static func main() async throws {
        var m = ReviewModel()
        m.library.status = .denied
        await m.start()
        precondition(m.assets.isEmpty && m.error != nil)
        m.library.status = .limited
        await m.start()
        precondition(m.assets.count==5 && m.error==nil && m.current==0 && m.progress==1)
        precondition(m.isProtected(0) && !m.isProtected(1))
        m.mark(0, keep:false)
        precondition(m.bin==[] && m.error != nil)
        m.error = nil
        precondition(m.series == [0,1,2], "series")
        precondition(m.isBest(0) && !m.isBest(1))
        m.choose(1)
        precondition(m.canUndo && m.bin==[2] && m.kept==2 && m.current==3)
        m.undo()
        precondition(!m.canUndo && m.bin==[] && m.kept==0 && m.current==0)
        m.mark(0,keep:true)
        precondition(m.series==[1,2] && m.isBest(1))
        m.choose(1)
        m.mark(3,keep:false)
        precondition(m.current==4 && m.bin==[2,3])
        m.finish()
        precondition(!m.assets.isEmpty)
        m = ReviewModel()
        await m.resume()
        precondition(!m.canUndo && m.kept==2 && m.bin==[2,3] && m.current==4)
        m.library.mode = .cancelled
        await m.deleteBin()
        precondition(!m.busy && !m.deleting && m.deleted==0 && m.error==nil && m.bin==[2,3])
        m.library.mode = .rejected
        await m.deleteBin()
        precondition(m.deleted==0 && m.error != nil && m.bin==[2,3])
        m.library.mode = .success
        await m.deleteBin()
        precondition(m.deleted==2 && m.deletedVideos==1 && m.bin.isEmpty && m.error==nil && !m.canUndo && m.library.deletedIDs==["c","d"])
        await m.deleteBin()
        precondition(m.deleted==2)
        m.finish()
        precondition(m.seenCount==2 && m.assets.isEmpty)
        m = ReviewModel()
        m.library.items.removeAll{["c","d"].contains($0.localIdentifier)}
        precondition(m.seenCount==2 && m.deleted==2 && m.deletedVideos==1)
        await m.start()
        precondition(m.assets.map(\.localIdentifier)==["e"])
        m.mark(0,keep:true)
        await m.start()
        precondition(m.exhausted && m.seenCount==3 && m.assets.isEmpty)
        m.resetHistory()
        precondition(!m.exhausted && m.seenCount==0 && m.deleted==2)
        await m.start(ids:["e","e","b","a"])
        precondition(m.assets.map(\.localIdentifier)==["e","b","a"])
        m.mark(0,keep:false)
        m.library.items.removeAll{$0.localIdentifier=="e"}
        await m.resume()
        precondition(m.assets.map(\.localIdentifier)==["b","a"] && m.bin.isEmpty)
        m.finish()
        m.library.wait = 10_000
        let loadingTask = Task { await m.start() }
        try await Task.sleep(for:.milliseconds(40))
        m.cancel()
        await loadingTask.value
        precondition(m.assets.isEmpty && !m.busy)
        try testCalendar()
        await testDays()
        await testPairs()
        await testRestoration()
        await testShuffle()
        await testShuffleGroups()
        await testShuffleCancellation()
        print("Review model integration scenarios passed with Swift, Rust and mock library")
    }

    static func testCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let day = calendar.date(from: DateComponents(year: 2024, month: 3, day: 10))!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
        let input = [
            PHAsset("hidden", date: tomorrow.addingTimeInterval(86400), hidden: true),
            PHAsset("next", date: tomorrow), PHAsset("late", date: tomorrow.addingTimeInterval(-1)),
            PHAsset("early", date: day), PHAsset("seen", date: day.addingTimeInterval(-1)),
            PHAsset("undated")
        ]
        let days = try DaySelection.dates(count: input.count, excluding: ["seen"], calendar: calendar) { input[$0] }
        precondition(days == [tomorrow, day], "A short DST day must still have a single entry")
        let large = try DaySelection.dates(count: 100_000, excluding: [], calendar: calendar) {
            PHAsset(String($0), date: $0 == 0 ? tomorrow : day)
        }
        precondition(large == [tomorrow, day], "Candidates are days, not weighted by item count")
        let burst = try DaySelection.page(count: 100, excluding: []) { PHAsset(String($0), "giant") }
        precondition(burst.ids.count == 80 && burst.remaining == 20)
    }

    @MainActor static func testDays() async {
        // v1.0 stored only IDs, decisions, and counters. No new required keys.
        Defaults.store.archive = Data(#"{"deleted":17,"deletedVideos":3,"items":[{"id":"a","state":1},{"id":"e","state":2}]}"#.utf8)
        var m = ReviewModel()
        await m.resume()
        precondition(m.deleted == 17 && m.deletedVideos == 3 && m.kept == 1 && m.bin == [1] && !m.dayMode)
        await m.startRandomDay()
        precondition(m.bin == [1] && !m.dayMode && m.error != nil)
        m.mark(1, keep: true)
        m.finish()
        m.resetHistory()

        let calendar = Calendar.current
        let day = calendar.startOfDay(for: Date())
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
        let videos = (0..<79).map { PHAsset("v\($0)", nil, .video, date: day.addingTimeInterval(Double($0))) }
        let burst = (0..<6).map { PHAsset("b\($0)", "one", date: day.addingTimeInterval(Double(80 + $0))) }
        let items = videos + burst + [PHAsset("tomorrow", date: tomorrow), PHAsset("hidden", date: day, hidden: true), PHAsset("nil")]
        m.library.items = items
        m.library.analyzedIDs = []
        m.library.status = .limited
        m.library.permitted = Set((videos + burst).map(\.localIdentifier))
        await m.startRandomDay()
        precondition(m.limitedAccess && m.reviewDay == day && m.assets == videos && m.remainingToday == 6)
        precondition(m.library.analyzedIDs.isEmpty, "Do not analyze anything outside the current page")
        for i in m.assets.indices { m.mark(i, keep: true) }
        precondition(m.processed == 79)
        await m.continueDay()
        precondition(m.reviewDay == day && m.assets == burst && m.remainingToday == 0 && m.seenCount == 79)
        precondition(m.series.count == 6 && m.pair.isEmpty)
        m.mark(0, keep: false)
        await m.continueDay()
        await m.startRandomDay()
        precondition(m.assets == burst && m.bin == [0] && m.reviewDay == day)
        m = ReviewModel()
        m.library.items = items
        m.library.status = .limited
        m.library.permitted = Set((videos + burst).map(\.localIdentifier))
        await m.resume()
        precondition(m.reviewDay == day && m.bin == [0] && m.seenCount == 79 && m.processed == 1)
        precondition(Set(m.library.analyzedIDs) == Set(burst.map(\.localIdentifier)))
        for i in m.assets.indices { m.mark(i, keep: true) }
        await m.startRandomDay()
        precondition(m.exhausted && m.assets.isEmpty && m.seenCount == 85)
        m.library.status = .authorized
        m.refreshAccess()
        precondition(!m.exhausted && !m.limitedAccess)
        await m.startRandomDay()
        precondition(m.reviewDay == tomorrow && m.assets.map(\.localIdentifier) == ["tomorrow"])
        m.finish()
        m.resetHistory()
        await m.startRandomDay()
        precondition(m.reviewDay == day)
        let scans = m.library.catalogScans
        await m.startRandomDay()
        precondition(m.reviewDay == tomorrow && m.library.catalogScans == scans)
        m.finish()
        precondition(m.deleted == 17 && m.deletedVideos == 3)
    }

    @MainActor static func testPairs() async {
        let day = Calendar.current.startOfDay(for: Date())
        let m = ReviewModel()
        m.library.items = [
            PHAsset("dark", date: day, brightness: 25),
            PHAsset("light", date: day.addingTimeInterval(1), brightness: 200),
            PHAsset("locked", locked: true, date: day.addingTimeInterval(2), brightness: 150),
            PHAsset("video", nil, .video, date: day.addingTimeInterval(3)),
            PHAsset("unreadable", date: day.addingTimeInterval(4)),
            PHAsset("burst-A", "series", date: day.addingTimeInterval(5)),
            PHAsset("burst-B", "series", date: day.addingTimeInterval(6))
        ]
        m.library.unreadable = ["unreadable"]
        await m.startRandomDay()
        precondition(m.pair == [0,1] && m.processed == 0 && m.bin.isEmpty)
        precondition(m.analyzed(0) && !m.analyzed(3) && !m.analyzed(4))
        precondition((0...100).contains(m.score(0)) && m.light(0) != m.light(1) && m.focus(0) == 0)
        m.comparePair(keeping: 3)
        precondition(m.processed == 0)
        m.comparePair(keeping: 1)
        precondition(m.kept == 1 && m.bin == [0] && m.processed == 2 && m.current == 2 && m.pair.isEmpty)
        m.undo()
        precondition(m.pair == [0,1] && m.processed == 0 && !m.canUndo)
        m.comparePair(keeping: 0)
        precondition(m.bin == [1] && m.kept == 1)
        m.undo()
        m.comparePair(keeping: nil)
        precondition(m.kept == 2 && m.bin.isEmpty)
        m.finish()
        await m.start(ids: ["dark", "light"])
        precondition(!m.dayMode && m.pair.isEmpty)
    }

    @MainActor static func testRestoration() async {
        let day = Calendar.current.startOfDay(for: Date())
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let photos = (0..<5).map { i in
            PHAsset("pick\(i)", date: day.addingTimeInterval(Double(i)), brightness: UInt8(40 * i))
        }
        var m = ReviewModel()
        m.finish()
        m.resetHistory()
        m.library.items = photos
        await m.resume()
        await m.startRandomDay()
        for _ in 0..<12 {
            let original = m.pair
            precondition(original.count == 2 && original[0] == 0)
            m.comparePair(keeping: original[1])
            precondition(m.bin == [0] && m.processed == 2)
            m.undo()
            precondition(m.pair == original && m.processed == 0)
        }
        m.mark(0, keep: false)
        m.library.status = .limited
        m.library.permitted = Set(photos.dropFirst().map(\.localIdentifier))
        await m.resume()
        precondition(m.bin.isEmpty && m.assets.count == 4 && m.error != nil)
        await m.deleteBin()
        precondition(m.library.deletedIDs.isEmpty)
        m = ReviewModel()
        m.library.items = photos
        await m.resume()
        precondition(m.bin.count == 1 && m.assets[m.bin[0]].localIdentifier == "pick0")
        m.library.analyzedIDs = []
        m.library.items[1] = PHAsset("pick1", date: next)
        await m.resume()
        precondition(!m.library.analyzedIDs.contains("pick1"))
        precondition(m.assets.count == 4 && m.reviewDay == day && m.bin.count == 1)
        m.mark(m.bin[0], keep: true)
        m.finish()
        precondition(m.deleted == 17 && m.deletedVideos == 3)
    }

    @MainActor static func waitForPage(_ m: ReviewModel) async {
        while m.busy { await Task.yield() }
    }

    @MainActor static func testShuffle() async {
        let photos = (0..<177).map { PHAsset("random\($0)") }
        let items = photos + [PHAsset("movie", nil, .video), PHAsset("private", hidden: true)]
        var m = ReviewModel()
        m.resetHistory()
        m.library.items = items
        m.library.wait = 0
        m.library.status = .denied
        await m.startShuffle()
        precondition(!m.hasSession && m.error != nil && m.library.analyzedIDs.isEmpty)
        m.library.status = .authorized
        await m.start(ids: ["movie", "random0", "random1", "random2"])
        m.mark(0, keep: true)
        m.mark(1, keep: false)
        m.mark(2, keep: true)
        m.library.analyzedIDs = []
        await m.startShuffle()
        let basket = { (model: ReviewModel) in Set(model.bin.map { model.assets[$0].localIdentifier }) }
        var expectedBin: Set<String> = ["random0"]
        precondition(m.shuffleMode && !m.dayMode && m.hasSession && m.hasPendingBin)
        precondition(basket(m) == expectedBin && m.seenCount == 2 && m.library.analyzedIDs.count <= 32)
        var visited: Set<String> = []
        var checkedUndo = false
        var last = ""
        while !m.shuffleDone {
            precondition(!m.busy && m.assets.indices.contains(m.current))
            let id = m.assets[m.current].localIdentifier
            precondition(visited.insert(id).inserted, "Repeated photo before end of cycle")
            precondition(m.pair.isEmpty && m.series.isEmpty)
            let keep = visited.count % 3 == 0
            if !keep { expectedBin.insert(id) }
            let changedPage = m.current == m.assets.count - 1
            m.mark(m.current, keep: keep)
            await waitForPage(m)
            precondition(m.shuffleCount == visited.count && basket(m) == expectedBin)
            if changedPage && !checkedUndo {
                m.undo()
                precondition(m.assets[m.current].localIdentifier == id && m.shuffleCount == visited.count - 1)
                m.mark(m.current, keep: keep)
                await waitForPage(m)
                checkedUndo = true
            }
            if visited.count == 43 {
                let expectedNext = m.assets[m.current].localIdentifier
                m = ReviewModel()
                m.library.items = items
                m.library.wait = 0
                await m.resume()
                precondition(m.assets[m.current].localIdentifier == expectedNext)
                precondition(basket(m) == expectedBin && m.shuffleCount == 43 && m.shuffleMode)
                precondition(Set(m.library.analyzedIDs).isDisjoint(with: expectedBin))
            }
            last = id
        }
        precondition(checkedUndo && visited == Set(photos.dropFirst(2).map(\.localIdentifier)))
        precondition(m.library.catalogScans == 1, "Use a single snapshot across pages")
        precondition(m.canUndo && m.library.deletedIDs.isEmpty && m.deleted == 17)
        await m.loopShuffleIfPossible()
        precondition(!m.shuffleDone && m.shuffleMode && m.assets[m.current].localIdentifier != last)
        precondition(basket(m) == expectedBin && m.seenCount == items.count - expectedBin.count - 1)
        var replayed: Set<String> = []
        while !m.shuffleDone {
            let id = m.assets[m.current].localIdentifier
            precondition(!expectedBin.contains(id) && replayed.insert(id).inserted)
            m.mark(m.current, keep: true)
            await waitForPage(m)
        }
        precondition(replayed == Set(photos.map(\.localIdentifier)).subtracting(expectedBin))
        m.library.mode = .cancelled
        await m.deleteBin()
        precondition(basket(m) == expectedBin && m.deleted == 17)
        m.library.mode = .success
        await m.deleteBin()
        precondition(m.deleted == 17 + expectedBin.count && m.deletedVideos == 3 && !m.canUndo)
        precondition(Set(m.library.deletedIDs) == expectedBin)
        m.finish()
        precondition(!m.hasSession && !m.shuffleMode)
        await m.start()
        precondition(m.exhausted, "Cycling photos must not clear the recent video history")
    }

    @MainActor static func testShuffleGroups() async {
        let day = Calendar.current.startOfDay(for: Date())
        let m = ReviewModel()
        m.resetHistory()
        let burst = (0..<5).map { PHAsset("burst\($0)", "one", locked: $0 == 0, date: day) }
        let nearby = (0..<3).map { PHAsset("scene\($0)", date: day.addingTimeInterval(Double($0))) }
        m.library.items = burst + nearby + [PHAsset("hidden", hidden: true), PHAsset("denied", date: day)]
        m.library.status = .limited
        m.library.permitted = Set((burst + nearby).map(\.localIdentifier))
        await m.startShuffle()
        precondition(m.limitedAccess && m.assets.count == 8 && m.pair.isEmpty)
        for _ in 0..<2 {
            let system = m.assets[m.current].burstIdentifier != nil
            let group = m.series
            precondition(group.count == (system ? 5 : 3))
            precondition(group.filter { m.isBest($0) }.count == 1)
            let choice = group.first { !m.isProtected($0) }!
            m.choose(choice)
            await waitForPage(m)
            m.undo()
            precondition(m.series == group && !m.shuffleDone)
            m.choose(choice)
            await waitForPage(m)
        }
        precondition(m.shuffleDone && m.bin.count == 5 && m.shuffleCount == 8)
        precondition(!m.bin.contains(where: m.isProtected))
        m.library.permitted = Set(m.bin.map { m.assets[$0].localIdentifier })
        await m.resume()
        await m.loopShuffleIfPossible()
        precondition(m.shuffleDone && m.bin.count == 5, "Do not loop a binned-only library")
        let restored = m.bin[0]
        m.mark(restored, keep: true)
        await m.loopShuffleIfPossible()
        precondition(m.shuffleDone && m.bin.count == 4, "Do not loop one remaining photo")
        await m.reshuffle()
        precondition(m.assets.indices.contains(m.current) && !m.shuffleDone && m.bin.count == 4)
        for i in m.bin { m.mark(i, keep: true) }
        m.finish()
    }

    @MainActor static func testShuffleCancellation() async {
        let m = ReviewModel()
        m.resetHistory()
        let photos = (0..<42).map { PHAsset("cloud\($0)") }
        m.library.items = photos
        await m.start(ids: ["cloud0"])
        m.mark(0, keep: false)
        m.library.wait = 10_000
        let task = Task { await m.startShuffle() }
        try? await Task.sleep(for: .milliseconds(50))
        m.cancel()
        await task.value
        precondition(!m.shuffleMode && !m.busy && m.bin == [0] && m.assets == [photos[0]])
        m.library.wait = 0
        await m.startShuffle()
        m.library.status = .limited
        m.library.permitted = Set(photos.dropFirst().map(\.localIdentifier))
        await m.resume()
        precondition(m.bin.isEmpty && m.hasPendingBin)
        m.library.status = .authorized
        await m.resume()
        precondition(m.bin.count == 1 && m.assets[m.bin[0]].localIdentifier == "cloud0")
    }
}
