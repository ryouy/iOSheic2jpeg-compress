import SwiftUI
import PhotoSlimCore
#if canImport(UIKit)
import UIKit
#endif

/// 実行中ジョブのUI側の窓口。進捗、キャンセル、再試行、原本削除を仲介する。
@MainActor
final class JobCoordinator: ObservableObject {
    @Published private(set) var job: CompressionJob?
    @Published private(set) var progress: JobProgress?
    @Published private(set) var isRunning = false
    @Published var isPresented = false
    @Published private(set) var isDeleting = false
    @Published private(set) var assetsByID: [String: MediaAsset] = [:]

    private let runner: JobRunner
    private let library: PhotoLibraryProviding
    private let store: JobStore
    private let outputs: OutputStore
    private let workspace: TempWorkspace
    @Published private(set) var isPreparingShare = false
    private var task: Task<Void, Never>?
    private var startedAt: Date?
    var keepScreenAwake = false

    init(runner: JobRunner, library: PhotoLibraryProviding, store: JobStore, outputs: OutputStore, workspace: TempWorkspace) {
        self.runner = runner; self.library = library; self.store = store; self.outputs = outputs; self.workspace = workspace
    }

    func start(assets: [MediaAsset], settings: CompressionSettings) {
        guard !isRunning else { return }
        // 選択IDと設定を開始時にスナップショット化(以後のライブラリ変更で対象は増えない)
        let snapshot = assets
        assetsByID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.localIdentifier, $0) })
        run(JobRunner.makeJob(assets: snapshot, settings: settings), assets: snapshot)
    }

    /// 失敗・未達・中断分のみ新規ジョブとして再試行。
    func retry(from old: CompressionJob, settings: CompressionSettings? = nil) {
        guard !isRunning else { return }
        let ids = old.results.filter { [.failed, .targetUnreachable, .cancelled, .pending].contains($0.state) && !$0.needsManualReview }
            .map(\.originalID)
        Task {
            let fresh = await library.assets(for: ids)   // 最新の変更日時で再取得
            guard !fresh.isEmpty else { return }
            assetsByID = Dictionary(uniqueKeysWithValues: fresh.map { ($0.localIdentifier, $0) })
            run(JobRunner.makeJob(assets: fresh, settings: settings ?? old.settings), assets: fresh)
        }
    }

    /// 中断ジョブの再開(完了分は再処理しない)。
    func resume(_ interrupted: CompressionJob) {
        guard !isRunning else { return }
        let ids = interrupted.results.filter { $0.state == .pending }.map(\.originalID)
        Task {
            let fresh = await library.assets(for: ids)
            assetsByID = Dictionary(uniqueKeysWithValues: fresh.map { ($0.localIdentifier, $0) })
            run(interrupted, assets: fresh)
        }
    }

    private func run(_ job: CompressionJob, assets: [MediaAsset]) {
        self.job = job; isRunning = true; isPresented = true; startedAt = Date()
        setIdleTimer(keepScreenAwake)
        task = Task { [runner] in
            let final = await runner.run(job: job, assets: assets) { [weak self] j, p in
                Task { @MainActor in self?.job = j; self?.progress = p }
            }
            self.job = final; self.isRunning = false; self.progress = nil
            self.setIdleTimer(false)
        }
    }

    func cancel() { task?.cancel() }

    /// 背景移行時: 安全に停止(残りはpendingのまま、後で再開可能)。
    func pauseForBackground() {
        guard isRunning else { return }
        Task { await runner.requestPause() }
    }

    /// 総所要時間は確かな推定があるときだけ(完了2件以上かつ経過10秒以上)。
    var estimatedRemaining: TimeInterval? {
        guard let p = progress, let s = startedAt, p.completed >= 2, p.total > p.completed else { return nil }
        let el = Date().timeIntervalSince(s)
        guard el >= 10 else { return nil }
        return el / Double(p.completed) * Double(p.total - p.completed)
    }

    func deleteOriginals() async {
        guard let job, !isDeleting else { return }
        isDeleting = true
        // 呼び出し元でユーザーが確認ダイアログで明示的に許可した場合のみここへ到達する
        let updated = await OriginalDeletionService(library: library, store: store).deleteOriginals(job: job, confirmed: true)
        self.job = updated
        isDeleting = false
    }

    func eligibleDeletionIDs(for job: CompressionJob) async -> [String] {
        await OriginalDeletionService(library: library, store: store).eligibleIDs(in: job)
    }

    /// 圧縮後ファイルを共有用に準備(ライブラリ保存済みは書き出し、共有のみは保持ファイル)。
    func shareableURLs(for job: CompressionJob) async -> [URL] {
        isPreparingShare = true; defer { isPreparingShare = false }
        var urls: [URL] = []
        let dir = workspace.root.appendingPathComponent("Share-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, r) in job.results.enumerated() where r.state.hasSavedCopy {
            if let f = r.outputFile, outputs.exists(f) { urls.append(outputs.url(for: f)) }
            else if let n = r.newID {
                let sub = dir.appendingPathComponent("\(i)", isDirectory: true)
                try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                if let e = try? await library.exportSaved(id: n, to: sub) { urls.append(e.url) }
            }
        }
        return urls
    }

    func shareAll(_ job: CompressionJob) {
        Task {
            let urls = await shareableURLs(for: job)
            presentShareSheet(urls) { [workspace] in
                // 共有完了後、書き出した一時コピーを削除(保持ファイルは残す)
                for u in urls where u.path.hasPrefix(workspace.root.path) { try? FileManager.default.removeItem(at: u) }
            }
        }
    }

    func present(_ job: CompressionJob) { self.job = job; isPresented = true }

    private func setIdleTimer(_ on: Bool) {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }
}
