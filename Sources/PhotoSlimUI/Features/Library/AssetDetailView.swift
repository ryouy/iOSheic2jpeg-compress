import SwiftUI
import PhotoSlimCore

struct AssetDetailView: View {
    let id: String
    @ObservedObject var vm: LibraryViewModel
    @EnvironmentObject var env: AppEnvironment
    @State private var image: CGImage?

    var body: some View {
        let a = vm.asset(id)
        List {
            Section {
                ZStack {
                    Color.gray.opacity(0.12)
                    if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
                    else { ProgressView() }
                }
                .frame(height: 320).listRowInsets(EdgeInsets())
                .accessibilityLabel(loc("detail.preview"))
            }
            if let a {
                Section(loc("detail.info")) {
                    row(loc("detail.kind"), a.kind == .video ? loc("type.videos") : loc("type.photos"))
                    row(loc("detail.format"), a.kind == .video ? (a.container ?? "—").uppercased() : (a.photoFormat?.rawValue.uppercased() ?? "—"))
                    if a.kind == .video { row(loc("detail.codec"), a.codec ?? loc("detail.afterFetch")) }
                    row(loc("detail.size"), bytesText(a.byteSize))
                    row(loc("detail.dimensions"), "\(a.pixelWidth) × \(a.pixelHeight)")
                    if let d = a.duration { row(loc("detail.duration"), durationText(d)) }
                    if a.kind == .video { row(loc("detail.fps"), a.frameRate.map { String(format: "%.0f fps", $0) } ?? loc("detail.afterFetch")) }
                    row(loc("detail.date"), a.creationDate.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "—")
                    row(loc("detail.location"), a.hasLocation ? loc("detail.yes") : loc("detail.no"))   // 地図は初期版で不要
                }
                if let r = a.exclusionReason {
                    Section {
                        Label(r.localizedReason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } header: { Text(loc("detail.excluded")) }
                }
                Section {
                    Button(loc("detail.measure")) { vm.measure(ids: [id]) }.disabled(a.byteSize != nil || vm.isMeasuring)
                } footer: { Text(loc("detail.measureNote")) }
            }
        }
        .navigationTitle(loc("detail.title"))
        .task { image = await env.library.thumbnail(for: id, pixelSize: CGSize(width: 1200, height: 1200)) }
    }

    private func row(_ k: String, _ v: String) -> some View {
        LabeledContent(k) { Text(v).foregroundStyle(.secondary) }
    }
}
