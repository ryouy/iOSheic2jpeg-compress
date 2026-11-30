import SwiftUI
import AVKit
import ImageIO
import PhotoSlimCore

/// 圧縮前後の実ファイルを取得して比較する。元はライブラリ(必要ならiCloud許可時のみ取得)、
/// 圧縮後は保存済みアセット または 共有用に保持した出力ファイル。
@MainActor
final class ComparisonLoader: ObservableObject {
    enum Phase { case loading, ready, failed(String) }
    @Published var phase: Phase = .loading
    @Published var report: ComparisonReport?
    @Published var originalURL: URL?
    @Published var processedURL: URL?
    @Published var originalImage: CGImage?
    @Published var processedImage: CGImage?

    private var tempDir: URL?

    func load(item: CompressionItemResult, settings: CompressionSettings, env: AppEnvironment) async {
        let dir = (try? env.workspace.jobDirectory(UUID())) ?? FileManager.default.temporaryDirectory
        tempDir = dir
        do {
            // 圧縮後
            let processed: URL
            if let f = item.outputFile, env.outputs.exists(f) { processed = env.outputs.url(for: f) }
            else if let n = item.newID { processed = try await env.library.exportSaved(id: n, to: dir).url }
            else { phase = .failed(loc("compare.noOutput")); return }
            // 元
            let origDir = dir.appendingPathComponent("o", isDirectory: true)
            try FileManager.default.createDirectory(at: origDir, withIntermediateDirectories: true)
            let original = try await env.library.exportOriginal(id: item.originalID, to: origDir, allowNetwork: settings.allowICloudDownload).url
            guard let oi = await MediaFileInfo.read(url: original, kind: item.kind),
                  let pi = await MediaFileInfo.read(url: processed, kind: item.kind) else { phase = .failed(loc("compare.readFailed")); return }
            originalURL = original; processedURL = processed
            report = ComparisonReport.make(original: oi, processed: pi, keepDate: settings.keepCreationDate, keepLocation: settings.keepLocation)
            if item.kind == .photo {
                originalImage = Self.decode(original); processedImage = Self.decode(processed)
            }
            phase = .ready
        } catch let e as PipelineError where e == .iCloudDownloadNotAllowed {
            phase = .failed(loc("compare.icloud"))
        } catch { phase = .failed(loc("compare.readFailed")) }
    }

    /// 比較用に向きを適用し、メモリのため最大辺4096pxに制限して復号。
    static func decode(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR,
        ] as CFDictionary)
    }

    func cleanup() {
        if let d = tempDir { try? FileManager.default.removeItem(at: d) }   // 元ファイルの一時コピーを削除
        tempDir = nil
    }
}

struct ComparisonView: View {
    let item: CompressionItemResult
    let settings: CompressionSettings
    @EnvironmentObject var env: AppEnvironment
    @StateObject private var loader = ComparisonLoader()
    @State private var showProcessed = true

    var body: some View {
        Group {
            switch loader.phase {
            case .loading: ProgressView(loc("compare.loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let m):
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(m).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                List {
                    Section {
                        Picker(loc("compare.toggle"), selection: $showProcessed) {
                            Text(loc("compare.original")).tag(false); Text(loc("compare.processed")).tag(true)
                        }.pickerStyle(.segmented)
                        if item.kind == .photo {
                            ZoomablePhoto(image: showProcessed ? loader.processedImage : loader.originalImage)
                        } else if let o = loader.originalURL, let p = loader.processedURL {
                            ComparePlayer(original: o, processed: p, showProcessed: showProcessed)
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    if let r = loader.report { Section(loc("compare.details")) { ComparisonTable(report: r, item: item) } }
                }
            }
        }
        .navigationTitle(loc("compare.title"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let p = loader.processedURL { ShareLink(item: p) { Label(loc("action.share"), systemImage: "square.and.arrow.up") } }
            }
        }
        .task { await loader.load(item: item, settings: settings, env: env) }
        .onDisappear { loader.cleanup() }
    }
}

// MARK: - 写真: 切替+拡大(拡大位置は元/圧縮後で共有され、同じ箇所を見比べられる)

struct ZoomablePhoto: View {
    let image: CGImage?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Color.gray.opacity(0.12)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .scaleEffect(scale).offset(offset)
                        .gesture(MagnifyGesture()
                            .onChanged { scale = min(max(baseScale * $0.magnification, 1), 10) }
                            .onEnded { _ in baseScale = scale; if scale == 1 { offset = .zero; baseOffset = .zero } })
                        .simultaneousGesture(DragGesture()
                            .onChanged { if scale > 1 { offset = CGSize(width: baseOffset.width + $0.translation.width, height: baseOffset.height + $0.translation.height) } }
                            .onEnded { _ in baseOffset = offset })
                        .onTapGesture(count: 2) { reset() }
                }
            }
            .frame(height: 360).clipped()
            .accessibilityLabel(loc("detail.preview"))
            HStack {
                Button { zoom(by: 0.5) } label: { Image(systemName: "minus.magnifyingglass") }.accessibilityLabel(loc("compare.zoomOut"))
                Text("\(Int(scale * 100))%").font(.caption).monospacedDigit().frame(width: 56)
                Button { zoom(by: 2) } label: { Image(systemName: "plus.magnifyingglass") }.accessibilityLabel(loc("compare.zoomIn"))
                Button(loc("compare.reset")) { reset() }.font(.caption)
            }.buttonStyle(.bordered).padding(.bottom, 6)
        }
    }
    private func zoom(by f: CGFloat) { scale = min(max(scale * f, 1), 10); baseScale = scale; if scale == 1 { offset = .zero; baseOffset = .zero } }
    private func reset() { scale = 1; baseScale = 1; offset = .zero; baseOffset = .zero }
}

// MARK: - 動画: 元/圧縮後を切り替えて再生(再生位置を引き継ぐ)

struct ComparePlayer: View {
    let original: URL
    let processed: URL
    let showProcessed: Bool
    @State private var players: (AVPlayer, AVPlayer)?

    var body: some View {
        Group {
            if let players {
                VideoPlayer(player: showProcessed ? players.1 : players.0).frame(height: 300)
            } else { Color.gray.opacity(0.12).frame(height: 300) }
        }
        .onAppear { if players == nil { players = (AVPlayer(url: original), AVPlayer(url: processed)) } }
        .onChange(of: showProcessed) { _, now in
            guard let (o, p) = players else { return }
            let (from, to) = now ? (o, p) : (p, o)
            let t = from.currentTime(); from.pause()
            to.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        .onDisappear { players?.0.pause(); players?.1.pause() }
    }
}

// MARK: - 比較表

struct ComparisonTable: View {
    let report: ComparisonReport
    let item: CompressionItemResult

    var body: some View {
        let o = report.original, p = report.processed
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow { Text(""); header(loc("compare.original")); header(loc("compare.processed")) }
            row(loc("detail.format"), o.formatName, p.formatName)
            row(loc("detail.size"), bytesText(o.bytes), bytesText(p.bytes))
            row(loc("detail.dimensions"), o.pixelsText, p.pixelsText)
            if o.kind == .video {
                row(loc("detail.duration"), o.duration.map(durationText) ?? "—", p.duration.map(durationText) ?? "—")
                row(loc("detail.fps"), o.frameRate.map { String(format: "%.0f", $0) } ?? "—", p.frameRate.map { String(format: "%.0f", $0) } ?? "—")
                row(loc("detail.codec"), o.codec ?? "—", p.codec ?? "—")
                row(loc("compare.audio"), yesNo(o.hasAudio), yesNo(p.hasAudio))
            }
            Divider()
            GridRow {
                Text(loc("compare.reduction")).font(.subheadline)
                Text(report.reductionPercent.map { String(format: "%.0f%%", $0) } ?? "—").gridCellColumns(2)
                    .foregroundStyle((report.reductionPercent ?? 0) >= 0 ? Color.primary : Color.red).bold()
            }
            status(loc("compare.date"), report.date)
            status(loc("compare.location"), report.location)
            if let rep = item.preservation, o.kind == .photo {
                status(loc("compare.timezone"), rep.timeZone)
                status(loc("compare.altitude"), rep.altitude)
                status(loc("compare.camera"), rep.cameraInfo)
            }
            if let rep = item.preservation, item.newID != nil {
                status(loc("compare.assetDate"), rep.assetDate)
                status(loc("compare.assetLocation"), rep.assetLocation)
                status(loc("compare.favorite"), rep.favorite)
                status(loc("compare.albums"), rep.albums)
            }
            GridRow {
                Text(loc("compare.hdr")).font(.subheadline)
                Label(hdrText, systemImage: report.hdr == .droppedToSDR ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.footnote).foregroundStyle(report.hdr == .droppedToSDR ? .orange : .secondary).gridCellColumns(2)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var hdrText: String {
        switch report.hdr { case .none: loc("hdr.none"); case .droppedToSDR: loc("hdr.dropped"); case .kept: loc("hdr.kept") }
    }
    private func yesNo(_ b: Bool?) -> String { b == nil ? "—" : (b! ? loc("detail.yes") : loc("detail.no")) }
    private func header(_ t: String) -> some View { Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
    private func row(_ k: String, _ a: String, _ b: String) -> some View {
        GridRow {
            Text(k).font(.subheadline)
            Text(a).font(.footnote).monospacedDigit()
            Text(b).font(.footnote).monospacedDigit().foregroundStyle(a == b ? Color.secondary : Color.primary)
        }
    }
    private func status(_ k: String, _ p: Preservation) -> some View {
        GridRow {
            Text(k).font(.subheadline)
            Label(loc("pres.\(p.rawValue)"), systemImage: icon(p)).font(.footnote).foregroundStyle(color(p)).gridCellColumns(2)
        }
    }
    private func icon(_ p: Preservation) -> String {
        switch p { case .kept: "checkmark.circle"; case .notPresent: "minus.circle"; case .removedByUser: "xmark.circle"; case .lost: "exclamationmark.triangle"; case .unverified: "questionmark.circle" }
    }
    private func color(_ p: Preservation) -> Color {
        switch p { case .kept: .green; case .lost: .red; case .unverified: .orange; default: .secondary }
    }
}
