#if canImport(Photos)
import Foundation
import Photos
import CoreLocation
import AVFoundation
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// PhotoKit(公開APIのみ)による実装。非公開KVC(fileSize等)は使用しない。
public final class PhotoKitLibrary: NSObject, PhotoLibraryProviding, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let cachingManager = PHCachingImageManager()
    private let sizeCache: SizeCache
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]

    public init(sizeCache: SizeCache = SizeCache()) {
        self.sizeCache = sizeCache
        super.init()
        cachingManager.allowsCachingHighQualityImages = false
        PHPhotoLibrary.shared().register(self)
    }

    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

    // MARK: 権限

    public var authorization: AuthorizationState { Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }

    static func map(_ s: PHAuthorizationStatus) -> AuthorizationState {
        switch s {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .authorized
        case .limited: .limited
        @unknown default: .denied
        }
    }

    public func requestAuthorization() async -> AuthorizationState {
        Self.map(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    // MARK: 変更通知

    public func changes() -> AsyncStream<Void> {
        AsyncStream { cont in
            let id = UUID()
            lock.lock(); continuations[id] = cont; lock.unlock()
            cont.onTermination = { [weak self] _ in
                self?.lock.lock(); self?.continuations[id] = nil; self?.lock.unlock()
            }
        }
    }

    public func photoLibraryDidChange(_ changeInstance: PHChange) {
        lock.lock(); let all = Array(continuations.values); lock.unlock()
        for c in all { c.yield() }
    }

    // MARK: 一覧

    private func fetchOptions(_ q: LibraryQuery) -> PHFetchOptions {
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: q.sort == .oldest)]
        switch q.type {
        case .all: o.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                             PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        case .photos: o.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        case .videos: o.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        }
        return o
    }

    public func fetchIdentifiers(query: LibraryQuery) async -> [String] {
        guard authorization.canRead else { return [] }
        let result: PHFetchResult<PHAsset>
        if let aid = query.albumID,
           let coll = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [aid], options: nil).firstObject {
            result = PHAsset.fetchAssets(in: coll, options: fetchOptions(query))
        } else {
            result = PHAsset.fetchAssets(with: fetchOptions(query))
        }
        var ids: [String] = []; ids.reserveCapacity(result.count)
        result.enumerateObjects { a, _, _ in ids.append(a.localIdentifier) }
        return ids
    }

    public func albums() async -> [AlbumInfo] {
        guard authorization.canRead else { return [] }
        var out: [AlbumInfo] = []
        let r = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        r.enumerateObjects { c, _, _ in
            out.append(AlbumInfo(id: c.localIdentifier, title: c.localizedTitle ?? "",
                                 count: PHAsset.fetchAssets(in: c, options: nil).count))
        }
        return out
    }

    // MARK: アセット情報(ダウンロードなし)

    public func assets(for ids: [String]) async -> [MediaAsset] {
        guard !ids.isEmpty else { return [] }
        let r = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var byID: [String: PHAsset] = [:]
        r.enumerateObjects { a, _, _ in byID[a.localIdentifier] = a }
        let cached = await sizeCache.snapshot(ids: ids)
        return ids.compactMap { id in byID[id].map { Self.mediaAsset(from: $0, cachedBytes: cached[id]) } }
    }

    static func mediaAsset(from a: PHAsset, cachedBytes: Int64?) -> MediaAsset {
        let resources = PHAssetResource.assetResources(for: a)
        let kind: MediaKind = a.mediaType == .video ? .video : .photo
        var special: Set<SpecialKind> = []

        // 原本リソース(編集前)。編集済みは fullSize* / adjustmentData の存在で判定。
        let original = resources.first { $0.type == (kind == .video ? .video : .photo) }
        let edited = resources.contains { $0.type == .fullSizePhoto || $0.type == .fullSizeVideo || $0.type == .adjustmentData }
        if edited { special.insert(.edited) }

        let uti = original?.uniformTypeIdentifier
        let type = uti.flatMap { UTType($0) }
        var format: PhotoFormat?
        var container: String?
        if kind == .photo {
            if type == nil { special.insert(.unknown) }
            else if type!.conforms(to: .heic) || type!.conforms(to: .heif) { format = .heic }
            else if type!.conforms(to: .jpeg) { format = .jpeg }
            else if type!.conforms(to: .png) { format = .png }
            else if type!.conforms(to: .rawImage) { format = .raw; special.insert(.raw) }
            else if type!.conforms(to: .gif) { format = .gif; special.insert(.animated) }
            else { format = .other; special.insert(.unknown) }
            if a.mediaSubtypes.contains(.photoLive) || resources.contains(where: { $0.type == .pairedVideo }) { special.insert(.livePhoto) }
            if a.mediaSubtypes.contains(.photoDepthEffect) { special.insert(.depthOrHDR) }   // ポートレート深度。HDR(ゲインマップ)は設定で扱う
            if resources.contains(where: { $0.type == .alternatePhoto && (UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) ?? false) }) {
                special.insert(.raw)
            }
        } else {
            if let t = type { container = t.conforms(to: .mpeg4Movie) ? "mp4" : (t.conforms(to: .quickTimeMovie) ? "mov" : t.preferredFilenameExtension) }
            else { special.insert(.unknown) }
            if a.mediaSubtypes.contains(.videoCinematic) { special.insert(.cinematic) }
            if a.mediaSubtypes.contains(.videoHighFrameRate) { special.insert(.slowMotion) }
        }

        // 位置の有無/ローカル有無(通信なし)。ローカル有無は公開APIでは確定しづらいためリソースの取得を試さず不明(nil)とする。
        return MediaAsset(
            localIdentifier: a.localIdentifier, kind: kind, uti: uti, photoFormat: format, container: container,
            byteSize: cachedBytes ?? original.flatMap(Self.resourceFileSize), pixelWidth: a.pixelWidth, pixelHeight: a.pixelHeight,
            duration: kind == .video ? a.duration : nil, frameRate: nil,
            creationDate: a.creationDate, hasLocation: a.location != nil, isFavorite: a.isFavorite,
            specialKinds: special, modificationDate: a.modificationDate, isLocallyAvailable: nil)
    }

    /// 原本リソースのファイルサイズ(ダウンロードなし)。公開APIには無いため、広く使われている
    /// KVCキー "fileSize" を存在確認のうえで読む。取得できなければnil(従来どおり手動計測)。
    static func resourceFileSize(_ r: PHAssetResource) -> Int64? {
        guard r.responds(to: NSSelectorFromString("fileSize")) else { return nil }
        guard let n = r.value(forKey: "fileSize") as? NSNumber else { return nil }
        let v = n.int64Value
        return v > 0 ? v : nil
    }

    // MARK: サムネイル

    public func thumbnail(for id: String, pixelSize: CGSize) async -> CGImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat       // 単一コールバック
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = false          // 一覧表示で原本/iCloudを取得しない
        opts.isSynchronous = false
        return await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
            var resumed = false
            cachingManager.requestImage(for: asset, targetSize: pixelSize, contentMode: .aspectFill, options: opts) { image, info in
                if resumed { return }
                resumed = true
                #if canImport(UIKit)
                cont.resume(returning: image?.cgImage)
                #else
                cont.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #endif
            }
        }
    }

    public func previewVideo(id: String) async -> AVAsset? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let opts = PHVideoRequestOptions()
        opts.isNetworkAccessAllowed = false
        opts.deliveryMode = .automatic
        return await withCheckedContinuation { (cont: CheckedContinuation<AVAsset?, Never>) in
            var resumed = false
            PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { av, _, _ in
                if resumed { return }
                resumed = true
                cont.resume(returning: av)
            }
        }
    }

    // MARK: 原本取得

    public func currentModificationDate(id: String) async -> Date? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject?.modificationDate
    }

    private func metadata(of a: PHAsset) -> OriginalAssetMetadata {
        var albums: [String] = []
        let colls = PHAssetCollection.fetchAssetCollectionsContaining(a, with: .album, options: nil)
        colls.enumerateObjects { c, _, _ in
            if c.assetCollectionSubtype == .albumRegular, c.canPerform(.addContent) { albums.append(c.localIdentifier) }
        }
        let loc = a.location
        return OriginalAssetMetadata(
            creationDate: a.creationDate, latitude: loc?.coordinate.latitude, longitude: loc?.coordinate.longitude,
            altitude: loc.flatMap { $0.verticalAccuracy >= 0 ? $0.altitude : nil },
            isFavorite: a.isFavorite, userAlbumIDs: albums, modificationDate: a.modificationDate)
    }

    private func primaryResource(for a: PHAsset) -> PHAssetResource? {
        let rs = PHAssetResource.assetResources(for: a)
        let want: PHAssetResourceType = a.mediaType == .video ? .video : .photo
        return rs.first { $0.type == want } ?? rs.first { $0.type == (a.mediaType == .video ? .fullSizeVideo : .fullSizePhoto) }
    }

    public func exportOriginal(id: String, to directory: URL, allowNetwork: Bool) async throws -> ExportedFile {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            throw PipelineError.fetch("asset missing")
        }
        guard let res = primaryResource(for: asset) else { throw PipelineError.fetch("no resource") }
        let ext = UTType(res.uniformTypeIdentifier)?.preferredFilenameExtension ?? "dat"
        let dest = directory.appendingPathComponent("original").appendingPathExtension(ext)
        let bytes = try await write(resource: res, to: dest, allowNetwork: allowNetwork)
        await sizeCache.set(id: id, bytes: bytes, modified: asset.modificationDate)
        return ExportedFile(url: dest, bytes: bytes, metadata: metadata(of: asset))
    }

    public func exportSaved(id: String, to directory: URL) async throws -> ExportedFile {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              let res = primaryResource(for: asset) else { throw PipelineError.fetch("saved asset missing") }
        let ext = UTType(res.uniformTypeIdentifier)?.preferredFilenameExtension ?? "dat"
        let dest = directory.appendingPathComponent("saved").appendingPathExtension(ext)
        let bytes = try await write(resource: res, to: dest, allowNetwork: false)
        return ExportedFile(url: dest, bytes: bytes, metadata: metadata(of: asset))
    }

    /// PHAssetResourceManagerでファイルへ書き出す。キャンセル可能。
    private func write(resource: PHAssetResource, to dest: URL, allowNetwork: Bool) async throws -> Int64 {
        try? FileManager.default.removeItem(at: dest)
        guard FileManager.default.createFile(atPath: dest.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: dest) else { throw PipelineError.fetch("cannot create temp file") }
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = allowNetwork
        let manager = PHAssetResourceManager.default()
        final class State: @unchecked Sendable { var id: PHAssetResourceDataRequestID?; var failed: Error? }
        let state = State()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    state.id = manager.requestData(for: resource, options: opts, dataReceivedHandler: { data in
                        do { try handle.write(contentsOf: data) } catch { state.failed = error }
                    }, completionHandler: { error in
                        if let error { cont.resume(throwing: error) }
                        else if let f = state.failed { cont.resume(throwing: f) }
                        else { cont.resume() }
                    })
                }
            } onCancel: {
                if let id = state.id { manager.cancelDataRequest(id) }
            }
            try handle.close()
        } catch {
            try? handle.close(); try? FileManager.default.removeItem(at: dest)
            if Task.isCancelled { throw PipelineError.cancelled }
            throw Self.classify(error)
        }
        if Task.isCancelled { try? FileManager.default.removeItem(at: dest); throw PipelineError.cancelled }
        let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { try? FileManager.default.removeItem(at: dest); throw PipelineError.fetch("empty") }
        return size
    }

    static func classify(_ error: Error) -> PipelineError {
        let ns = error as NSError
        if ns.domain == PHPhotosErrorDomain {
            switch ns.code {
            case PHPhotosError.networkAccessRequired.rawValue: return .iCloudDownloadNotAllowed
            case PHPhotosError.networkError.rawValue: return .network
            case PHPhotosError.userCancelled.rawValue: return .cancelled
            case PHPhotosError.accessRestricted.rawValue, PHPhotosError.accessUserDenied.rawValue: return .permission
            default: break
            }
        }
        if ns.domain == NSURLErrorDomain { return .network }
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError {
            return .insufficientStorage(required: 0, available: 0)
        }
        return .fetch(ns.domain + ":\(ns.code)")
    }

    // MARK: 保存

    public func save(_ r: SaveRequest) async throws -> String {
        guard authorization.canRead else { throw PipelineError.permission }
        var placeholderID: String?
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                let o = PHAssetResourceCreationOptions()
                o.shouldMoveFile = false
                req.addResource(with: r.kind == .video ? .video : .photo, fileURL: r.fileURL, options: o)
                if let d = r.creationDate { req.creationDate = d }
                if let lat = r.latitude, let lon = r.longitude {
                    req.location = CLLocation(
                        coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                        altitude: r.altitude ?? 0, horizontalAccuracy: 1, verticalAccuracy: r.altitude == nil ? -1 : 1,
                        timestamp: r.creationDate ?? Date())
                }
                req.isFavorite = r.isFavorite
                placeholderID = req.placeholderForCreatedAsset?.localIdentifier
            }
        } catch {
            throw PipelineError.save((error as NSError).domain + ":\((error as NSError).code)")
        }
        guard let id = placeholderID else { throw PipelineError.save("no placeholder") }
        return id
    }

    public func addToAlbums(newID: String, albumIDs: [String]) async -> Bool {
        guard !albumIDs.isEmpty,
              let new = PHAsset.fetchAssets(withLocalIdentifiers: [newID], options: nil).firstObject else { return albumIDs.isEmpty }
        let colls = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: albumIDs, options: nil)
        var ok = true
        colls.enumerateObjects { c, _, _ in
            guard c.canPerform(.addContent) else { ok = false; return }
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                colls.enumerateObjects { c, _, _ in
                    PHAssetCollectionChangeRequest(for: c)?.addAssets([new] as NSArray)
                }
            }
        } catch { return false }
        return ok
    }

    public func savedAssetInfo(id: String) async -> SavedAssetInfo {
        guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            return SavedAssetInfo(exists: false)
        }
        let loc = a.location
        return SavedAssetInfo(exists: true, creationDate: a.creationDate,
                              latitude: loc?.coordinate.latitude, longitude: loc?.coordinate.longitude,
                              altitude: loc.flatMap { $0.verticalAccuracy >= 0 ? $0.altitude : nil }, isFavorite: a.isFavorite)
    }

    // MARK: 削除(写真アプリの確認ダイアログを尊重)

    public func deleteAssets(ids: [String]) async -> DeletionOutcome {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { return .failed("not found") }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
            return .deleted
        } catch {
            let ns = error as NSError
            if ns.domain == PHPhotosErrorDomain, ns.code == PHPhotosError.userCancelled.rawValue { return .denied }
            return .failed(ns.domain + ":\(ns.code)")
        }
    }
}
#endif
