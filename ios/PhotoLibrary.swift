import AVFoundation
import Photos
import UIKit

@MainActor
final class PhotoLibrary {
    private let manager = PHImageManager.default()
    private var deleting = false

    var status: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func requestAccess() async -> PHAuthorizationStatus {
        guard status == .notDetermined else { return status }
        return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    private var hasAccess: Bool {
        [.authorized, .limited].contains(status)
    }

    private nonisolated static func fetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = true
        options.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue
        )
        return options
    }

    func shuffledPhotos(excluding seen: Set<String>) -> ShuffleDeck {
        let options = Self.fetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let photos = PHAsset.fetchAssets(with: options)
        return ShuffleDeck(count: photos.count, excluding: seen, assetAt: { photos.object(at: $0) }) { id in
            let result = PHAsset.fetchAssets(withBurstIdentifier: id, options: options)
            return (0..<result.count).map { result.object(at: $0) }
        }
    }

    // Enumerate a single snapshot lazily. Deleting a page must not change
    // which unreviewed item starts the next page.
    func unseen(excluding seen: Set<String>, limit: Int) async throws -> [PHAsset] {
        guard hasAccess, limit > 0 else { return [] }
        let options = Self.fetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: options)
        var page: [PHAsset] = []
        for i in 0..<result.count {
            if i.isMultiple(of: 128) {
                await Task.yield()
                try Task.checkCancellation()
            }
            let asset = result.object(at: i)
            if !seen.contains(asset.localIdentifier) { page.append(asset) }
            if page.count == limit { break }
        }
        return page
    }

    func assets(ids: [String]) -> [PHAsset] {
        guard hasAccess, !ids.isEmpty else { return [] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: Self.fetchOptions())
        var index: [String: PHAsset] = [:]
        for i in 0..<result.count {
            let asset = result.object(at: i)
            if !asset.isHidden { index[asset.localIdentifier] = asset }
        }
        return ids.compactMap { index[$0] }
    }

    // Both queries run on Swift's concurrent executor. Only calendar dates and
    // a bounded page of identifiers cross back to the main actor.
    nonisolated func availableDays(excluding seen: Set<String>, calendar: Calendar) async throws -> [Date] {
        try Task.checkCancellation()
        let options = Self.fetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: options)
        return try DaySelection.dates(count: result.count, excluding: seen, calendar: calendar) {
            result.object(at: $0)
        }
    }

    nonisolated func dayPage(_ interval: DateInterval, excluding seen: Set<String>) async throws -> DaySelection.Page {
        try Task.checkCancellation()
        let options = Self.fetchOptions()
        let dateFilter = NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                     interval.start as NSDate, interval.end as NSDate)
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [options.predicate, dateFilter].compactMap { $0 })
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let result = PHAsset.fetchAssets(with: options)
        return try DaySelection.page(count: result.count, excluding: seen) { result.object(at: $0) }
    }

    func image(_ asset: PHAsset, maxPixel: Int = 1600, localOnly: Bool = false) async throws -> UIImage {
        let options = PHImageRequestOptions()
        options.deliveryMode = localOnly ? .fastFormat : .highQualityFormat
        options.resizeMode = localOnly ? .fast : .exact
        options.isNetworkAccessAllowed = !localOnly
        let edge = CGFloat(max(1, maxPixel))
        return try await load(acceptPreview: localOnly) { callback in
            manager.requestImage(
                for: asset, targetSize: CGSize(width: edge, height: edge),
                contentMode: .aspectFit, options: options, resultHandler: callback
            )
        }
    }

    func playerItem(_ asset: PHAsset) async throws -> AVPlayerItem {
        guard asset.mediaType == .video else { throw LibraryError.unavailable }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        return try await load { callback in
            manager.requestPlayerItem(forVideo: asset, options: options, resultHandler: callback)
        }
    }

    // PhotoKit may omit a callback on cancellation or deliver a degraded preview
    // before a final image. The stream serializes completion, timeout and cancel.
    private func load<T>(
        acceptPreview: Bool = false,
        _ start: (@escaping @Sendable (T?, [AnyHashable: Any]?) -> Void) -> PHImageRequestID
    ) async throws -> T {
        guard hasAccess else { throw LibraryError.access }
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<T, Error>.makeStream()
        let id = start { value, info in
            if (info?[PHImageCancelledKey] as? Bool) == true {
                continuation.finish(throwing: CancellationError())
            } else if info?[PHImageErrorKey] != nil {
                continuation.finish(throwing: LibraryError.unavailable)
            } else if acceptPreview || (info?[PHImageResultIsDegradedKey] as? Bool) != true {
                if let value {
                    continuation.yield(value)
                    continuation.finish()
                } else {
                    continuation.finish(throwing: LibraryError.unavailable)
                }
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(acceptPreview ? 2 : 45))
            continuation.finish(throwing: LibraryError.timeout)
        }
        defer { timeout.cancel() }
        do {
            for try await value in stream {
                try Task.checkCancellation()
                return value
            }
            throw CancellationError()
        } catch {
            manager.cancelImageRequest(id)
            throw error
        }
    }

    // Match the web canvas's 96 × 96 sRGB pixel grid. UIImage.draw applies EXIF
    // orientation and the bitmap context fixes byte order independently of UIKit.
    func rgba(_ asset: PHAsset, localOnly: Bool = false) async throws -> [UInt8] {
        let source = try await image(asset, maxPixel: 192, localOnly: localOnly)
        let edge = 96
        var pixels = [UInt8](repeating: 0, count: edge * edge * 4)
        try pixels.withUnsafeMutableBytes { raw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: raw.baseAddress, width: edge, height: edge, bitsPerComponent: 8,
                    bytesPerRow: edge * 4, space: space,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { throw LibraryError.unavailable }
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: CGFloat(edge))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            source.draw(in: CGRect(x: 0, y: 0, width: edge, height: edge))
        }
        return pixels
    }

    func canRemove(_ asset: PHAsset) -> Bool {
        // Never risk a whole burst being removed via its representative.
        !asset.representsBurst && !asset.isHidden && asset.canPerform(.delete)
    }

    // Only the explicit confirmation action should call this method. Re-resolve
    // all identifiers with current permissions and submit one atomic change.
    func delete(ids: [String]) async throws {
        guard hasAccess else { throw LibraryError.access }
        guard !deleting, !ids.isEmpty, Set(ids).count == ids.count else {
            throw LibraryError.selection
        }
        let reviewed = assets(ids: ids)
        guard reviewed.count == ids.count, reviewed.allSatisfy({ canRemove($0) }) else {
            throw LibraryError.selection
        }
        try Task.checkCancellation()
        deleting = true
        defer { deleting = false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(reviewed as NSArray)
            }
        } catch {
            let failure = error as NSError
            if (failure.domain == PHPhotosErrorDomain && failure.code == PHPhotosError.Code.userCancelled.rawValue)
                || (failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError) {
                throw CancellationError()
            }
            throw LibraryError.deletion
        }
    }
}

private enum LibraryError: LocalizedError {
    case access, unavailable, timeout, selection, deletion

    var errorDescription: String? {
        switch self {
        case .access: return "Разрешите доступ к медиатеке в настройках iPhone."
        case .unavailable: return "Не удалось загрузить файл из «Фото». Проверьте доступ и подключение к iCloud."
        case .timeout: return "Загрузка из «Фото» заняла слишком много времени. Повторите попытку."
        case .selection: return "Проверьте корзину. Уберите недоступные файлы и обложки серий."
        case .deletion: return "Не удалось удалить файлы из «Фото». Проверьте доступ к медиатеке."
        }
    }
}
