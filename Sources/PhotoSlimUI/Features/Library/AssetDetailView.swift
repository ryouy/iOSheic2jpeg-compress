import SwiftUI
import AVKit
import PhotoSlimCore

/// 純正の写真アプリ風: 写真/動画を大きく表示し、詳細は「情報」シートに分ける。
struct AssetDetailView: View {
    let id: String
    @ObservedObject var vm: LibraryViewModel
    @EnvironmentObject var env: AppEnvironment
    @State private var image: CGImage?
    @State private var player: AVPlayer?
    @State private var loaded = false
    @State private var showInfo = false

    var body: some View {
        let a = vm.asset(id)
        ZStack {
            Color.black.ignoresSafeArea()
            if let player { VideoPlayer(player: player) }
            else if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else if loaded { Text(loc("detail.unavailable")).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center).padding() }
            else { ProgressView().tint(.white) }
        }
        .accessibilityLabel(loc("detail.preview"))
        .navigationTitle(a?.creationDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? loc("detail.title"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showInfo = true } label: { Label(loc("detail.infoButton"), systemImage: "info.circle") }
            }
        }
        .sheet(isPresented: $showInfo) { infoSheet(a) }
        .task(id: id) {
            if a?.kind == .video, let av = await env.library.previewVideo(id: id) { player = AVPlayer(playerItem: AVPlayerItem(asset: av)) }
            else { image = await env.library.thumbnail(for: id, pixelSize: CGSize(width: 2000, height: 2000)) }
            loaded = true
        }
        .onDisappear { player?.pause() }
    }

    private func infoSheet(_ a: MediaAsset?) -> some View {
        NavigationStack {
            List {
                if let a {
                    Section {
                        row(loc("detail.format"), a.kind == .video ? (a.container ?? "—").uppercased() : (a.photoFormat?.rawValue.uppercased() ?? "—"))
                        if a.kind == .video { row(loc("detail.codec"), a.codec ?? loc("detail.afterFetch")) }
                        row(loc("detail.size"), bytesText(a.byteSize))
                        row(loc("detail.dimensions"), "\(a.pixelWidth) × \(a.pixelHeight)")
                        if let d = a.duration { row(loc("detail.duration"), durationText(d)) }
                        row(loc("detail.date"), a.creationDate.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "—")
                        row(loc("detail.location"), a.hasLocation ? loc("detail.yes") : loc("detail.no"))
                    }
                    if let r = a.exclusionReason {
                        Section { Label(r.localizedReason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                    if a.byteSize == nil {
                        Section { Button(loc("detail.measure")) { vm.measure(ids: [id]) }.disabled(vm.isMeasuring) } footer: { Text(loc("detail.measureNote")) }
                    }
                }
            }
            .navigationTitle(loc("detail.info"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(loc("action.done")) { showInfo = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ k: String, _ v: String) -> some View {
        LabeledContent(k) { Text(v).foregroundStyle(.secondary) }
    }
}
