import Foundation
import CoreGraphics
@testable import PhotoSlimCore

/// 偽PhotoKit。保存・削除・iCloud・権限・失敗を制御できる。
final class FakeLibrary: PhotoLibraryProviding, @unchecked Sendable {
    struct Stored { var file: URL; var meta: OriginalAssetMetadata; var iCloudOnly = false; var exportDelay: UInt64 = 0 }
    private let lock = NSLock()
    var items: [String: Stored] = [:]
    var saved: [String: (URL, SaveRequest)] = [:]
    var deleted: [String] = []
    var auth: AuthorizationState = .authorized
    var failSave = false
    var deleteOutcome: DeletionOutcome = .deleted
    var dropFavorite = false
    var albumAddSucceeds = true
    var dropSavedMetadata = false      // 保存後にPHAsset側の日時が失われる状況
    var exportCalls = 0
    var onExport: ((String) -> Void)?
    private var counter = 0

    var authorization: AuthorizationState { auth }
    func requestAuthorization() async -> AuthorizationState { auth }
    func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
    func fetchIdentifiers(query: LibraryQuery) async -> [String] { items.keys.sorted() }
    func assets(for ids: [String]) async -> [MediaAsset] { [] }
    func albums() async -> [AlbumInfo] { [] }
    func thumbnail(for id: String, pixelSize: CGSize) async -> CGImage? { nil }

    func exportOriginal(id: String, to directory: URL, allowNetwork: Bool) async throws -> ExportedFile {
        lock.lock(); exportCalls += 1; let it = items[id]; lock.unlock()
        onExport?(id)
        guard let it else { throw PipelineError.fetch("missing") }
        if it.iCloudOnly && !allowNetwork { throw PipelineError.iCloudDownloadNotAllowed }
        if it.exportDelay > 0 { try await Task.sleep(nanoseconds: it.exportDelay) }
        try Task.checkCancellation()
        let dest = directory.appendingPathComponent("original." + it.file.pathExtension)
        try FileManager.default.copyItem(at: it.file, to: dest)
        return ExportedFile(url: dest, bytes: TestSupport.fileSize(dest), metadata: it.meta)
    }
    func currentModificationDate(id: String) async -> Date? { items[id]?.meta.modificationDate }

    func save(_ r: SaveRequest) async throws -> String {
        if failSave { throw PipelineError.save("fail") }
        lock.lock(); counter += 1; let id = "new-\(counter)"; lock.unlock()
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("fake-saved-\(id).\(r.fileURL.pathExtension)")
        try? FileManager.default.removeItem(at: keep)
        try FileManager.default.copyItem(at: r.fileURL, to: keep)
        lock.lock(); saved[id] = (keep, r); lock.unlock()
        return id
    }
    func addToAlbums(newID: String, albumIDs: [String]) async -> Bool { albumAddSucceeds }
    func savedAssetInfo(id: String) async -> SavedAssetInfo {
        guard let (_, r) = saved[id] else { return SavedAssetInfo(exists: false) }
        return SavedAssetInfo(exists: true, creationDate: dropSavedMetadata ? Date(timeIntervalSince1970: 0) : r.creationDate,
                              latitude: r.latitude, longitude: r.longitude, altitude: r.altitude, isFavorite: dropFavorite ? false : r.isFavorite)
    }
    func exportSaved(id: String, to directory: URL) async throws -> ExportedFile {
        guard let (f, r) = saved[id] else { throw PipelineError.fetch("x") }
        let dest = directory.appendingPathComponent("saved." + f.pathExtension)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: f, to: dest)
        return ExportedFile(url: dest, bytes: TestSupport.fileSize(dest), metadata: OriginalAssetMetadata(creationDate: r.creationDate))
    }
    func deleteAssets(ids: [String]) async -> DeletionOutcome {
        if deleteOutcome == .deleted { lock.lock(); deleted += ids; lock.unlock() }
        return deleteOutcome
    }
}

struct Fixture {
    let dir: URL
    let lib = FakeLibrary()
    var assets: [MediaAsset] = []
    let when = Date(timeIntervalSince1970: 1_650_000_000)

    init() { dir = TestSupport.tempDir() }

    mutating func addPhoto(_ id: String, w: Int = 2400, h: Int = 1600, gps: Bool = true, iCloud: Bool = false,
                           format: PhotoFormat = .jpeg, special: Set<SpecialKind> = [], albums: [String] = [],
                           offset: String? = nil, camera: Bool = false) throws {
        let f = dir.appendingPathComponent("\(id).jpg")
        try TestSupport.makeJPEG(at: f, width: w, height: h, gps: gps ? (35.6812, 139.7671) : nil,
                                 date: ImageMetadata.exifDateFormatter.string(from: when), offset: offset, camera: camera, altitude: gps ? 42 : nil)
        let meta = OriginalAssetMetadata(creationDate: when, latitude: gps ? 35.6812 : nil, longitude: gps ? 139.7671 : nil,
                                         altitude: gps ? 42 : nil, isFavorite: true, userAlbumIDs: albums, modificationDate: when)
        lib.items[id] = .init(file: f, meta: meta, iCloudOnly: iCloud)
        assets.append(MediaAsset(localIdentifier: id, kind: .photo, photoFormat: format, pixelWidth: w, pixelHeight: h,
                                 creationDate: when, hasLocation: gps, specialKinds: special, modificationDate: when))
    }

    mutating func addVideo(_ id: String, seconds: Double = 2) async throws {
        let f = dir.appendingPathComponent("\(id).mov")
        try await TestSupport.makeVideo(at: f, width: 480, height: 270, seconds: seconds)
        let meta = OriginalAssetMetadata(creationDate: when, latitude: 35.68, longitude: 139.76, modificationDate: when)
        lib.items[id] = .init(file: f, meta: meta)
        assets.append(MediaAsset(localIdentifier: id, kind: .video, container: "mov", pixelWidth: 480, pixelHeight: 270,
                                 duration: seconds, creationDate: when, hasLocation: true, modificationDate: when))
    }

    var governor: ProcessingGovernor = NoGovernor()
    var availableBytes: Int64?
    var outputs: OutputStore { OutputStore(root: dir.appendingPathComponent("outputs")) }

    func runner(store: JobStore = JobStore()) -> (JobRunner, JobStore) {
        let ws = TempWorkspace(root: dir.appendingPathComponent("ws"), availableBytesOverride: availableBytes)
        let deps = JobRunnerDependencies(library: lib, store: store, workspace: ws, outputs: outputs, governor: governor)
        return (JobRunner(deps), store)
    }

    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}
