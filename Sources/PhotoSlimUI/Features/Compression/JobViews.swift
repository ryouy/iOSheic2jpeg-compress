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
        List {
            Section {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .accessibilityValue(loc("progress.count", done, total))
                HStack {
                    Text(loc("progress.count", done, total)).font(.title3.weight(.semibold)).monospacedDigit()
                    Spacer()
                    if let r = coordinator.estimatedRemaining { Text(loc("progress.remaining", Int(r.rounded(.up)))).font(.footnote).foregroundStyle(.secondary) }
                }
                if let w = p?.waitingReason {
                    Label(loc("wait.\(w)"), systemImage: "thermometer.medium").font(.footnote).foregroundStyle(.orange)
                }
                if let idx = p?.currentIndex, idx < job.results.count {
                    let r = job.results[idx]
                    LabeledContent(loc("progress.current")) { Text("\(idx + 1)/\(total)") }
                    LabeledContent(loc("progress.stage")) { Text(stageName(r.state)).foregroundStyle(.secondary) }
                    if r.attempts > 1 { Text(loc("progress.attempt", r.attempts)).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section {
                counter(loc("count.succeeded"), p?.succeeded ?? 0)
                counter(loc("count.skipped"), p?.skipped ?? 0)
                counter(loc("count.unreached"), p?.unreached ?? 0)
                counter(loc("count.failed"), p?.failed ?? 0)
            }
            Section {
                Button(loc("action.cancelJob"), role: .destructive) { coordinator.cancel() }
            } footer: { Text(loc("progress.foregroundNote")) }
        }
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
    private func counter(_ t: String, _ n: Int) -> some View { LabeledContent(t) { Text("\(n)").monospacedDigit() } }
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
            Section(loc("result.summary")) {
                row(loc("count.succeeded"), t.succeeded); row(loc("count.unreached"), t.unreached)
                row(loc("count.failed"), t.failed); row(loc("count.skipped"), t.skipped); row(loc("count.cancelled"), t.cancelled)
            }
            Section {
                LabeledContent(loc("result.original")) { Text(bytesText(t.originalBytes)) }
                LabeledContent(loc("result.output")) { Text(bytesText(t.outputBytes)) }
                LabeledContent(loc("result.potential")) { Text(bytesText(t.potentialSavings)).bold() }
            } header: { Text(loc("result.measured")) } footer: {
                // 原本が残る限り端末容量は減っていない
                Text(allDeleted ? loc("result.deletedNote") : loc("result.originalsKeptNote"))
            }
            if !job.results.isEmpty {
                Section(loc("result.items")) {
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
            } footer: { Text(job.settings.saveToLibrary ? loc("result.deleteNote") : loc("result.shareOnlyNote")) }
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
    private func row(_ k: String, _ n: Int) -> some View { LabeledContent(k) { Text("\(n)").monospacedDigit() } }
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
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
                Text(r.kind == .video ? loc("type.videos") : loc("type.photos"))
                Spacer()
                Text(r.state.localizedName).font(.footnote).foregroundStyle(color)
            }
            if let e = r.errorCode, r.state != .succeeded { Text(e.localizedName).font(.caption).foregroundStyle(.secondary) }
            if r.needsManualReview { Text(loc("result.manualReview")).font(.caption).foregroundStyle(.orange) }
            if r.state == .targetUnreachable { Text(loc("result.unreachedHint")).font(.caption).foregroundStyle(.secondary) }
            if r.originalBytes != nil || r.outputBytes != nil {
                Text("\(bytesText(r.originalBytes)) → \(bytesText(r.outputBytes))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if let d = r.appliedDescription { Text(d).font(.caption2).foregroundStyle(.secondary) }
            if r.preservation?.hdrDropped == true { Label(loc("hdr.dropped"), systemImage: "sun.max").font(.caption2).foregroundStyle(.orange) }
            if r.outputFile != nil { Label(loc("result.shareOnlyItem"), systemImage: "square.and.arrow.up").font(.caption2).foregroundStyle(.secondary) }
            if r.deletion != .notRequested { Text(loc("result.original") + ": " + r.deletion.localizedName).font(.caption2).foregroundStyle(.secondary) }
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
