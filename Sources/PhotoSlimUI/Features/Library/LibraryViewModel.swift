import SwiftUI
import PhotoSlimCore

enum FormatFilter: String, CaseIterable, Identifiable { case heic, jpeg, png; var id: String { rawValue } }

struct LibraryFilters: Equatable {
    var formats: Set<FormatFilter> = []
    var minSizeMB: Double?
    var unprocessedOnly = false
    var isActive: Bool { !formats.isEmpty || minSizeMB != nil || unprocessedOnly }
}

@MainActor
final class LibraryViewModel: ObservableObject {
    @Published var authorization: AuthorizationState
    @Published private(set) var allIDs: [String] = []
    @Published private(set) var visibleIDs: [String] = []
    @Published private(set) var assets: [String: MediaAsset] = [:]
    @Published private(set) var albums: [AlbumInfo] = []
    // 既定は写真(純正の写真アプリに合わせる)
    @Published var query = LibraryQuery(type: .photos) { didSet { if oldValue != query { Task { await reload() } } } }
    @Published var filters = LibraryFilters() { didSet { if oldValue != filters { applyFilters() } } }
    @Published var isSelecting = false
    @Published var selection: Set<String> = []
    @Published private(set) var isIndexing = false
    @Published private(set) var indexedCount = 0
    @Published private(set) var isMeasuring = false
    @Published private(set) var measureProgress = 0

    private let env: AppEnvironment
    private var indexTask: Task<Void, Never>?
    private var measureTask: Task<Void, Never>?
    private var processedIDs: Set<String> = []
    private var started = false

    init(env: AppEnvironment) {
        self.env = env
        authorization = env.library.authorization
    }

    // MARK: ライフサイクル

    func start() async {
        guard !started else { return }
        started = true
        if authorization == .notDetermined { authorization = await env.library.requestAuthorization() }
        await reload()
        for await _ in env.library.changes() {       // 外部変更・権限変更に追従
            authorization = env.library.authorization
            await reload()
        }
    }

    func requestAccess() async {
        authorization = await env.library.requestAuthorization()
        await reload()
    }

    func reload() async {
        authorization = env.library.authorization
        guard authorization.canRead else {
            // 権限喪失: 一覧・選択・計測を全て破棄(アクセスできない項目を処理対象に残さない)
            indexTask?.cancel(); measureTask?.cancel()
            allIDs = []; visibleIDs = []; assets = [:]; selection = []; albums = []
            isIndexing = false; isMeasuring = false
            return
        }
        albums = await env.library.albums()
        allIDs = await env.library.fetchIdentifiers(query: query)
        processedIDs = Set(await env.store.allJobs().flatMap { $0.results.filter { $0.state == .succeeded }.map(\.originalID) })
        // 選択は現在存在する項目のみ保持
        let live = Set(allIDs)
        selection = selection.intersection(live)
        applyFilters()
        startIndexing()
    }

    // MARK: メタデータ索引(原本はダウンロードしない)

    private func startIndexing() {
        indexTask?.cancel()
        let ids = allIDs
        isIndexing = true; indexedCount = 0
        indexTask = Task { [weak self] in
            guard let self else { return }
            var i = 0
            let chunk = 400
            while i < ids.count, !Task.isCancelled {
                let part = Array(ids[i..<min(i + chunk, ids.count)])
                let fetched = await env.library.assets(for: part)
                if Task.isCancelled { return }
                for a in fetched { self.assets[a.localIdentifier] = a }
                i += chunk; self.indexedCount = min(i, ids.count)
                self.applyFilters()
                await Task.yield()
            }
            self.isIndexing = false
        }
    }

    func asset(_ id: String) -> MediaAsset? { assets[id] }

    // MARK: フィルター・並び替え

    func applyFilters() {
        var ids = allIDs
        if filters.isActive {
            ids = ids.filter { id in
                guard let a = assets[id] else { return false }   // 未確認項目はフィルター中は含めない(確認済みのみ)
                if !filters.formats.isEmpty {
                    let ok = filters.formats.contains { f in
                        a.kind == .photo && ((f == .heic && a.photoFormat == .heic) || (f == .jpeg && a.photoFormat == .jpeg) || (f == .png && a.photoFormat == .png))
                    }
                    if !ok { return false }
                }
                if let mb = filters.minSizeMB {
                    guard let s = a.byteSize, Double(s) >= mb * Double(ByteUnit.mb) else { return false }
                }
                if filters.unprocessedOnly && processedIDs.contains(id) { return false }
                return true
            }
        }
        if query.sort == .size {
            // 容量順: 計測済みを大きい順、未計測は末尾に区別して並べる
            let known = ids.filter { assets[$0]?.byteSize != nil }.sorted { (assets[$0]!.byteSize!) > (assets[$1]!.byteSize!) }
            let unknown = ids.filter { assets[$0]?.byteSize == nil }
            ids = known + unknown
        }
        visibleIDs = ids
    }

    var filterSummary: String? {
        guard filters.isActive else { return nil }
        var parts: [String] = []
        if filters.formats.contains(.heic) { parts.append("HEIC") }
        if filters.formats.contains(.jpeg) { parts.append("JPEG") }
        if filters.formats.contains(.png) { parts.append("PNG") }
        if let mb = filters.minSizeMB { parts.append(loc("filter.minSize", mb)) }
        if filters.unprocessedOnly { parts.append(loc("filter.unprocessed")) }
        return parts.joined(separator: " · ")
    }

    // MARK: 集計(確認済み/未計測を区別)

    struct Summary { var total: Int; var measured: Int; var measuredBytes: Int64; var unmeasured: Int }
    var summary: Summary {
        var m = 0, bytes: Int64 = 0
        for id in visibleIDs { if let b = assets[id]?.byteSize { m += 1; bytes += b } }
        return Summary(total: visibleIDs.count, measured: m, measuredBytes: bytes, unmeasured: visibleIDs.count - m)
    }

    // MARK: 選択

    func toggle(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }
    /// 現在のフィルターに一致する項目のみ
    func selectAllVisible() { selection = Set(visibleIDs) }
    func clearSelection() { selection = [] }
    func endSelecting() { isSelecting = false; selection = [] }

    /// 処理対象(選択中 / 選択なし=表示中すべて)。メタデータ未確認は取得して確定させる。
    func targets(all: Bool) async -> [MediaAsset] {
        await targets(ids: all ? visibleIDs : visibleIDs.filter { selection.contains($0) })
    }

    /// 指定IDを表示順で返す(メタデータ未確認は取得して確定させる)。
    func targets(ids requested: [String]) async -> [MediaAsset] {
        let order = Dictionary(uniqueKeysWithValues: visibleIDs.enumerated().map { ($1, $0) })
        let ids = requested.sorted { (order[$0] ?? .max) < (order[$1] ?? .max) }
        let missing = ids.filter { assets[$0] == nil }
        if !missing.isEmpty { for a in await env.library.assets(for: missing) { assets[a.localIdentifier] = a } }
        return ids.compactMap { assets[$0] }
    }

    // MARK: 容量計測(ユーザー指示。端末内にある原本のみ。iCloudは取得しない)

    func measure(ids: [String]) {
        guard !isMeasuring else { return }
        isMeasuring = true; measureProgress = 0
        measureTask = Task { [weak self] in
            guard let self else { return }
            let dir = (try? env.workspace.jobDirectory(UUID())) ?? FileManager.default.temporaryDirectory
            for id in ids {
                if Task.isCancelled { break }
                if assets[id]?.byteSize == nil,
                   let f = try? await env.library.exportOriginal(id: id, to: dir, allowNetwork: false) {
                    assets[id]?.byteSize = f.bytes
                    try? FileManager.default.removeItem(at: f.url)
                }
                measureProgress += 1
            }
            try? FileManager.default.removeItem(at: dir)
            await env.sizeCache.flush()
            isMeasuring = false
            applyFilters()
        }
    }
    func cancelMeasure() { measureTask?.cancel() }
}
