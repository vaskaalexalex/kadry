import Foundation
enum Access: Equatable {case limited, authorized, denied}
enum Media: Equatable {case image, video}
final class PHAsset: Equatable {
    let localIdentifier: String
    let burstIdentifier: String?
    let mediaType: Media
    let locked: Bool
    init(_ id: String, _ burst: String? = nil, _ media: Media = .image, locked: Bool = false) {
        localIdentifier = id
        burstIdentifier = burst
        mediaType = media
        self.locked = locked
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
    var status = Access.authorized
    enum Mode {case cancelled, rejected, success}
    var mode: Mode = .success
    var items = [PHAsset("a","burst",locked:true), PHAsset("b","burst"), PHAsset("c","burst"), PHAsset("d", nil, .video), PHAsset("e")]
    var deletedIDs: [String] = []
    var wait = 5
    func requestAccess() async -> Access {status}
    func canRemove(_ a: PHAsset) -> Bool {!a.locked}
    func assets(ids: [String]) -> [PHAsset] {ids.compactMap { id in items.first { $0.localIdentifier == id }}}
    func unseen(excluding seen:Set<String>,limit:Int) async throws -> [PHAsset] {
        Array(items.filter { !seen.contains($0.localIdentifier) }.prefix(limit))
    }
    func rgba(_ a: PHAsset) async throws -> [UInt8] {
        try await Task.sleep(for:.milliseconds(wait))
        return Array(repeating:UInt8(128),count:96*96*4)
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
        print("Review model integration scenarios passed with Swift, Rust and mock library")
    }
}
