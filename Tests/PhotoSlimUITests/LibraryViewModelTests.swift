import Testing
import Foundation
import CoreGraphics
@testable import PhotoSlimUI
@testable import PhotoSlimCore

/// ライブラリ画面ロジック用の軽量な偽ライブラリ(原本は一切扱わない)。
final class ListLibrary: PhotoLibraryProviding, @unchecked Sendable {
    var auth: AuthorizationState
    var ids: [String]
    var formats: [String: PhotoFormat] = [:]
    private(set) var assetCalls = 0
    private(set) var maxBatch = 0
    private(set) var exportCalls = 0
    init(auth: AuthorizationState = .authorized, count: Int) {
        self.auth = auth; ids = (0..<count).map { "id\($0)" }
        for (i, id) in ids.enumerated() { formats[id] = i % 3 == 0 ? .heic : .jpeg }
    }
    var authorization: AuthorizationState { auth }
    func requestAuthorization() async -> AuthorizationState { auth }
    func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
    func fetchIdentifiers(query: LibraryQuery) async -> [String] { auth.canRead ? ids : [] }
    func assets(for ids: [String]) async -> [MediaAsset] {
        assetCalls += 1; maxBatch = max(maxBatch, ids.count)
        return ids.map { MediaAsset(localIdentifier: $0, kind: .photo, photoFormat: formats[$0], pixelWidth: 4000, pixelHeight: 3000) }
    }
    func albums() async -> [AlbumInfo] { [] }
    func thumbnail(for id: String, pixelSize: CGSize) async -> CGImage? { nil }
    func exportOriginal(id: String, to directory: URL, allowNetwork: Bool) async throws -> ExportedFile { exportCalls += 1; throw PipelineError.fetch("n/a") }
    func currentModificationDate(id: String) async -> Date? { nil }
    func save(_ request: SaveRequest) async throws -> String { throw PipelineError.save("n/a") }
    func addToAlbums(newID: String, albumIDs: [String]) async -> Bool { true }
    func savedAssetInfo(id: String) async -> SavedAssetInfo { SavedAssetInfo(exists: false) }
    func exportSaved(id: String, to directory: URL) async throws -> ExportedFile { throw PipelineError.fetch("n/a") }
    func deleteAssets(ids: [String]) async -> DeletionOutcome { .failed("n/a") }
}

@MainActor
@Suite("ライブラリ画面ロジック(大量件数・限定アクセス)")
struct LibraryViewModelTests {
    func env(_ lib: ListLibrary) -> AppEnvironment {
        AppEnvironment(library: lib, store: JobStore(), workspace: TempWorkspace(root: FileManager.default.temporaryDirectory.appendingPathComponent("ui-\(UUID())")), sizeCache: SizeCache())
    }
    func waitIndexed(_ vm: LibraryViewModel) async {
        for _ in 0..<500 where vm.isIndexing { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    @Test func handlesMoreThanThousandItemsWithoutLoadingOriginals() async {   // T18(ロジック部分のみ)
        let lib = ListLibrary(count: 2_500)
        let vm = LibraryViewModel(env: env(lib))
        await vm.reload(); await waitIndexed(vm)
        #expect(vm.visibleIDs.count == 2_500 && vm.assets.count == 2_500)
        #expect(lib.maxBatch <= 400)                    // メタデータはチャンクで取得(一括取得しない)
        #expect(lib.exportCalls == 0)                   // 一覧表示で原本を取得しない
        #expect(vm.summary.unmeasured == 2_500)         // 容量は未計測として区別
        vm.filters.formats = [.heic]
        #expect(vm.visibleIDs.count == 834)             // フィルター後の件数
        vm.selectAllVisible()
        #expect(vm.selection.count == 834)              // 全選択は現在のフィルターに一致する項目のみ
        let t = await vm.targets(all: false)
        #expect(t.count == 834 && t.allSatisfy { $0.photoFormat == .heic })
    }

    @Test func defaultsToPhotosAndProcessesExactlySelection() async {
        let lib = ListLibrary(count: 30)
        let vm = LibraryViewModel(env: env(lib))
        #expect(vm.query.type == .photos)
        await vm.reload(); await waitIndexed(vm)
        vm.isSelecting = true
        vm.toggle("id3"); vm.toggle("id7"); vm.toggle("id9"); vm.toggle("id7")   // id7は解除
        await vm.reload(); await waitIndexed(vm)                                  // 再読込でも選択は保持
        let t = await vm.targets(all: false)
        #expect(Set(t.map(\.localIdentifier)) == ["id3", "id9"])
    }

    @Test func limitedAccessOnlyShowsPermittedItems() async {   // T12(ロジック部分のみ)
        let lib = ListLibrary(auth: .limited, count: 7)
        let vm = LibraryViewModel(env: env(lib))
        await vm.reload(); await waitIndexed(vm)
        #expect(vm.authorization == .limited)
        #expect(vm.visibleIDs.count == 7)
        // 許可が取り消されると一覧は空になり、選択も解除される
        vm.selectAllVisible(); #expect(vm.selection.count == 7)
        lib.auth = .denied
        await vm.reload()
        #expect(vm.visibleIDs.isEmpty && vm.selection.isEmpty && vm.authorization == .denied)
    }

    @Test func selectionDropsItemsRemovedExternally() async {
        let lib = ListLibrary(count: 10)
        let vm = LibraryViewModel(env: env(lib))
        await vm.reload(); await waitIndexed(vm)
        vm.selection = ["id1", "id2", "id3"]
        lib.ids.removeAll { $0 == "id2" }                // ライブラリ側で削除された
        await vm.reload()
        #expect(vm.selection == ["id1", "id3"])
    }

    @Test func unifiedModeKeepsPhotoAndVideoInSync() {
        var s = CompressionSettings.default
        for m in UnifiedMode.allCases {
            s.unifiedMode = m
            #expect(s.unifiedMode == m)
        }
        s.unifiedMode = .reduction; s.reductionPercent = 75
        #expect(s.photo.reductionPercent == 75 && s.video.mode == .reduction(percent: 75))
        s.unifiedMode = .convertOnly
        #expect(s.photo.mode == .convertOnly && s.video.mode == .convertOnly)
        s.unifiedMode = .auto
        #expect(s.photo.mode == .autoQuality && s.video.mode == .auto)
    }

    @Test func settingsSurviveJSONRoundTrip() throws {
        var s = CompressionSettings.default
        s.unifiedMode = .reduction; s.saveToLibrary = false; s.photo.allowDroppingHDRGainMap = false
        let back = try JSONDecoder().decode(CompressionSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }
}
