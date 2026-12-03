import SwiftUI
import AVKit
#if canImport(UIKit)
import UIKit
#endif
import PhotoSlimCore

/// 純正の写真アプリ風ビューア: 左右スワイプで前後の項目へ。タップで操作部を隠す。
/// 下部ツールバーは「情報」と「圧縮」。
struct AssetPager: View {
    @State var current: String
    @ObservedObject var vm: LibraryViewModel
    let onCompress: (String) -> Void
    @State private var showInfo = false
    @State private var chromeHidden = false

    init(startID: String, vm: LibraryViewModel, onCompress: @escaping (String) -> Void) {
        _current = State(initialValue: startID); self.vm = vm; self.onCompress = onCompress
    }

    var body: some View {
        let a = vm.asset(current)
        pages
            .background(viewerBackground.ignoresSafeArea())
            .navigationTitle(a?.creationDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .viewerChromeHidden(chromeHidden)
            .tabBarHidden(true)
            .toolbar {
                ToolbarItemGroup(placement: .bottomBarCompat) {
                    Button { showInfo = true } label: { Label(loc("detail.infoButton"), systemImage: "info.circle") }
                    Spacer()
                    Button { onCompress(current) } label: { Label(loc("action.compress"), systemImage: "arrow.down.right.and.arrow.up.left") }
                        .disabled(a?.isProcessable == false)
                }
            }
            .sheet(isPresented: $showInfo) { InfoSheet(id: current, vm: vm) }
    }

    private var viewerBackground: Color {
        #if os(iOS)
        chromeHidden ? .black : Color(UIColor.systemBackground)
        #else
        .black
        #endif
    }

    @ViewBuilder private var pages: some View {
        #if os(iOS)
        TabView(selection: $current) {
            ForEach(vm.visibleIDs, id: \.self) { id in
                AssetPage(id: id, vm: vm, active: id == current)
                    .onTapGesture { withAnimation { chromeHidden.toggle() } }
                    .tag(id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        #else
        AssetPage(id: current, vm: vm, active: true)
        #endif
    }
}

/// 1項目分の表示(写真 or 動画)。
private struct AssetPage: View {
    let id: String
    @ObservedObject var vm: LibraryViewModel
    let active: Bool
    @EnvironmentObject var env: AppEnvironment
    @State private var image: CGImage?
    @State private var player: AVPlayer?
    @State private var loaded = false

    var body: some View {
        ZStack {
            if let player { VideoPlayer(player: player) }
            else if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else if loaded { Text(loc("detail.unavailable")).foregroundStyle(.secondary).multilineTextAlignment(.center).padding() }
            else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .task(id: id) {
            if vm.asset(id)?.kind == .video, let av = await env.library.previewVideo(id: id) {
                player = AVPlayer(playerItem: AVPlayerItem(asset: av))
            } else {
                image = await env.library.thumbnail(for: id, pixelSize: CGSize(width: 2000, height: 2000))
            }
            loaded = true
        }
        .onChange(of: active) { _, on in if !on { player?.pause() } }
        .onDisappear { player?.pause() }
    }
}

private struct InfoSheet: View {
    let id: String
    @ObservedObject var vm: LibraryViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let a = vm.asset(id)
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
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(loc("action.done")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ k: String, _ v: String) -> some View {
        LabeledContent(k) { Text(v).foregroundStyle(.secondary) }
    }
}
