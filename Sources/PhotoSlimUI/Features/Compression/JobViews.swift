import SwiftUI
import PhotoSlimCore

/// ジョブの進捗/結果を1つのシートで切り替える。
struct JobSheet: View {
    @EnvironmentObject var env: AppEnvironment
    @ObservedObject var coordinator: JobCoordinator

    var body: some View {
        NavigationStack {
            Group {
                if let job = coordinator.job {
                    if coordinator.isRunning { ProgressContent(job: job, coordinator: coordinator) }
                    else { ResultContent(job: job, coordinator: coordinator) }
                } else { ProgressView() }
            }
            .navigationTitle(coordinator.isRunning ? loc("progress.title") : loc("result.title"))
            .toolbar {
                if !coordinator.isRunning {
                    ToolbarItem(placement: .confirmationAction) { Button(loc("action.close")) { coordinator.isPresented = false } }
                }
            }
        }
        .interactiveDismissDisabled(coordinator.isRunning)
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }
}

private struct ProgressContent: View {
    let job: CompressionJob
    @ObservedObject var coordinator: JobCoordinator

    var body: some View {
        let p = coordinator.progress
        let total = job.results.count
        let done = p?.completed ?? job.results.filter { $0.state.isTerminal }.count
        VStack(spacing: 16) {
            Spacer()
            Text(loc("progress.count", done, total)).font(.system(size: 44, weight: .semibold, design: .rounded)).monospacedDigit()
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .accessibilityValue(loc("progress.count", done, total))
                .padding(.horizontal, 32)
            // 段階表示は高さ固定の1行(切り替わっても画面がずれない)
            Group {
                if let w = p?.waitingReason { Label(loc("wait.\(w)"), systemImage: "thermometer.medium").foregroundStyle(.orange) }
                else if let idx = p?.currentIndex, idx < job.results.count { Text(stageName(job.results[idx].state)) }
                else { Text(" ") }
            }
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).frame(height: 20)
            Text(loc("progress.counts", p?.succeeded ?? 0, p?.skipped ?? 0, p?.unreached ?? 0, p?.failed ?? 0))
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            if let r = coordinator.estimatedRemaining {
                Text(loc("progress.remaining", Int(r.rounded(.up)))).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Button(loc("action.cancelJob"), role: .destructive) { coordinator.cancel() }
            Text(loc("progress.foregroundNote")).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 24).padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity)
    }

    private func stageName(_ s: ItemState) -> String {
        switch s {
        case .fetching: loc("stage.fetching")
        case .encoding: loc("stage.encoding")
        case .validating: loc("stage.validating")
        case .saving: loc("stage.saving")
        default: s.localizedName
        }
    }
}

struct ResultContent: View {
    let job: CompressionJob
    @ObservedObject var coordinator: JobCoordinator
    @State private var eligible: [String] = []
    @State private var confirmDelete = false

    var body: some View {
        let t = job.totals
        List {
            if job.status == .interrupted {
                Section { Label(loc("result.interrupted"), systemImage: "pause.circle").foregroundStyle(.orange)
                    Button(loc("action.resume")) { coordinator.resume(job) } }
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(t.succeeded > 0 ? loc("result.headline", t.succeeded) : loc("result.headlineNone")).font(.title3.weight(.semibold))
                    if t.succeeded > 0 {
                        Text("\(bytesText(t.originalBytes)) → \(bytesText(t.outputBytes))").monospacedDigit()
                        Text(loc("result.saved", bytesText(t.potentialSavings))).foregroundStyle(.green).bold()
                    }
                    if t.skipped + t.unreached + t.failed > 0 {
                        Text(loc("result.others", t.skipped, t.unreached, t.failed)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                // 原本が残る限り端末容量は減っていない
                if t.succeeded > 0 { Text(allDeleted ? loc("result.deletedNote") : loc("result.originalsKeptNote")) }
            }
            if !job.results.isEmpty {
                Section {
                    ForEach(job.results) { r in ResultRow(r: r, asset: coordinator.assetsByID[r.originalID], settings: job.settings) }
                }
            }
            Section {
                if job.results.contains(where: { [.failed, .targetUnreachable].contains($0.state) && !$0.needsManualReview }) {
                    Button(loc("action.retry")) { coordinator.retry(from: job) }
                }
                if job.results.contains(where: { $0.state.hasSavedCopy }) {
                    Button { coordinator.shareAll(job) } label: { Label(loc("action.shareAll"), systemImage: "square.and.arrow.up") }
                        .disabled(coordinator.isPreparingShare)
                }
                if job.settings.saveToLibrary {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Text(loc("action.deleteOriginals", eligible.count))
                    }
                    .disabled(eligible.isEmpty || coordinator.isDeleting)
                }
            } footer: { if !job.settings.saveToLibrary { Text(loc("result.shareOnlyNote")) } }
        }
        .task(id: job.results.map(\.deletion.rawValue).joined()) { eligible = await coordinator.eligibleDeletionIDs(for: job) }
        .alert(loc("delete.confirmTitle", eligible.count), isPresented: $confirmDelete) {
            Button(loc("action.deleteOriginalsShort"), role: .destructive) { Task { await coordinator.deleteOriginals() } }
            Button(loc("action.cancel"), role: .cancel) {}
        } message: { Text(loc("delete.confirmMessage")) }
    }

    private var allDeleted: Bool {
        let saved = job.results.filter { $0.state.hasSavedCopy }
        return !saved.isEmpty && saved.allSatisfy { $0.deletion == .deleted }
    }
}

struct ResultRow: View {
    let r: CompressionItemResult
    let asset: MediaAsset?
    var settings: CompressionSettings = .default

    var body: some View {
        if r.state.hasSavedCopy {
            NavigationLink { ComparisonView(item: r, settings: settings) } label: { content }
        } else { content }
    }

    private var content: some View {
        HStack(spacing: 10) {
            ThumbnailView(id: r.originalID, side: 44).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                if r.originalBytes != nil || r.outputBytes != nil {
                    Text("\(bytesText(r.originalBytes)) → \(bytesText(r.outputBytes))").monospacedDigit()
                } else { Text(r.kind == .video ? loc("type.videos") : loc("type.photos")) }
                if r.state != .succeeded {
                    Text(r.errorCode.map { $0.localizedName } ?? r.state.localizedName).font(.caption).foregroundStyle(.secondary)
                }
                if r.needsManualReview { Text(loc("result.manualReview")).font(.caption).foregroundStyle(.orange) }
                else if r.state == .targetUnreachable { Text(loc("result.unreachedHint")).font(.caption).foregroundStyle(.secondary) }
                if r.preservation?.hdrDropped == true { Label(loc("hdr.dropped"), systemImage: "sun.max").font(.caption2).foregroundStyle(.orange) }
                if r.deletion == .deleted || r.deletion == .failed || r.deletion == .denied {
                    Text(r.deletion.localizedName).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
    private var icon: String {
        switch r.state {
        case .succeeded: "checkmark.circle.fill"
        case .savedUnverified: "questionmark.circle.fill"
        case .skipped: "minus.circle"
        case .targetUnreachable: "exclamationmark.triangle.fill"
        case .failed: "xmark.circle.fill"
        case .cancelled: "stop.circle"
        default: "circle"
        }
    }
    private var color: Color {
        switch r.state {
        case .succeeded: .green
        case .savedUnverified, .targetUnreachable: .orange
        case .failed: .red
        default: .secondary
        }
    }
}
