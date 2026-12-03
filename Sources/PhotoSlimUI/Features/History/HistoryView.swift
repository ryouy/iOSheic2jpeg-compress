import SwiftUI
import PhotoSlimCore

struct HistoryView: View {
    @EnvironmentObject var env: AppEnvironment
    @ObservedObject var coordinator: JobCoordinator
    @State private var jobs: [CompressionJob] = []
    @State private var selected: CompressionJob?
    var isSheet = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if jobs.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(loc("history.empty")).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(jobs) { job in
                            Button { selected = job } label: { HistoryRow(job: job) }
                                .buttonStyle(.plain)
                        }
                        .onDelete { idx in
                            let ids = idx.map { jobs[$0].id }
                            Task { for id in ids { await env.store.delete(id); env.outputs.removeJob(id) }; await reload() }
                        }
                    }
                }
            }
            .navigationTitle(loc("tab.history"))
            .toolbar { if isSheet { ToolbarItem(placement: .confirmationAction) { Button(loc("action.done")) { dismiss() } } } }
            .navigationDestination(item: $selected) { job in HistoryDetail(job: job, coordinator: coordinator) }
        }
        .task { await reload() }
        .onChange(of: coordinator.isRunning) { _, running in if !running { Task { await reload() } } }
    }

    private func reload() async { jobs = await env.store.allJobs() }
}

private struct HistoryRow: View {
    let job: CompressionJob
    var body: some View {
        let t = job.totals
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(job.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.subheadline.weight(.semibold))
                Spacer()
                Text(loc("jobstatus.\(job.status.rawValue)")).font(.caption).foregroundStyle(job.status == .interrupted ? .orange : .secondary)
            }
            Text(loc("history.counts", job.results.count, t.succeeded, t.failed + t.unreached)).font(.caption).foregroundStyle(.secondary)
            Text(loc("history.savings", bytesText(t.potentialSavings))).font(.caption).foregroundStyle(.secondary)
            Text(deletionSummary).font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
    private var deletionSummary: String {
        let deleted = job.results.filter { $0.deletion == .deleted }.count
        return deleted == 0 ? loc("history.originalsKept") : loc("history.originalsDeleted", deleted)
    }
}

private struct HistoryDetail: View {
    let job: CompressionJob
    @ObservedObject var coordinator: JobCoordinator
    @EnvironmentObject var env: AppEnvironment
    @State private var current: CompressionJob?

    var body: some View {
        let j = current ?? job
        List {
            Section(loc("history.conditions")) {
                Text(conditions(j.settings)).font(.footnote)
            }
            ResultContentList(job: j, coordinator: coordinator)
        }
        .navigationTitle(j.createdAt.formatted(date: .abbreviated, time: .shortened))
        .task { current = await env.store.job(job.id) }
        .onChange(of: coordinator.job?.results.map(\.deletion.rawValue)) { _, _ in
            Task { current = await env.store.job(job.id) }
        }
    }

    private func conditions(_ s: CompressionSettings) -> String {
        var lines: [String] = []
        lines.append(loc("history.photoCond", loc("mode.\(s.photo.mode == .autoQuality ? "auto" : s.photo.mode.rawValue)"),
                         s.photo.mode == .reduction ? "\(Int(s.photo.reductionPercent))%" : bytesText(s.photo.targetBytes)))
        switch s.video.mode {
        case .targetSize(let b): lines.append(loc("history.videoCondSize", bytesText(b), s.video.codec.rawValue))
        case .reduction(let p): lines.append(loc("history.videoCondReduction", Int(p), s.video.codec.rawValue))
        case .preset(let p): lines.append(loc("history.videoCondPreset", p.rawValue, s.video.codec.rawValue))
        case .auto: lines.append(loc("history.videoCondAuto", s.video.codec.rawValue))
        case .convertOnly: lines.append(loc("history.videoCondConvert", s.video.container.rawValue))
        }
        lines.append(loc("history.metaCond", s.keepLocation ? loc("detail.yes") : loc("detail.no"), s.keepCreationDate ? loc("detail.yes") : loc("detail.no")))
        return lines.joined(separator: "\n")
    }
}

/// 履歴詳細: 結果画面の本体を再利用(再試行・原本削除は現在のジョブとして実行)。
private struct ResultContentList: View {
    let job: CompressionJob
    @ObservedObject var coordinator: JobCoordinator
    @State private var eligible: [String] = []
    @State private var confirm = false

    var body: some View {
        Section(loc("result.items")) {
            ForEach(job.results) { ResultRow(r: $0, asset: nil, settings: job.settings) }
        }
        Section {
            if job.results.contains(where: { [.failed, .targetUnreachable].contains($0.state) && !$0.needsManualReview }) {
                Button(loc("action.retry")) { coordinator.retry(from: job) }.disabled(coordinator.isRunning)
            }
            if job.status == .interrupted { Button(loc("action.resume")) { coordinator.resume(job) }.disabled(coordinator.isRunning) }
            if job.results.contains(where: { $0.state.hasSavedCopy }) {
                Button { coordinator.shareAll(job) } label: { Label(loc("action.shareAll"), systemImage: "square.and.arrow.up") }
            }
            if job.settings.saveToLibrary {
                Button(role: .destructive) { confirm = true } label: { Text(loc("action.deleteOriginals", eligible.count)) }
                    .disabled(eligible.isEmpty || coordinator.isDeleting)
            }
        } footer: { Text(loc("result.deleteNote")) }
        .task { eligible = await coordinator.eligibleDeletionIDs(for: job) }
        .alert(loc("delete.confirmTitle", eligible.count), isPresented: $confirm) {
            Button(loc("action.deleteOriginalsShort"), role: .destructive) {
                coordinator.present(job)       // 結果シート経由で削除を実行(状態はストアへ永続化)
                Task { await coordinator.deleteOriginals() }
            }
            Button(loc("action.cancel"), role: .cancel) {}
        } message: { Text(loc("delete.confirmMessage")) }
    }
}
