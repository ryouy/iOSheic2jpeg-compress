import SwiftUI
import PhotoSlimCore

// MARK: - 統一モード(写真・動画で同じ操作)

enum UnifiedMode: String, CaseIterable, Identifiable {
    case targetSize, reduction, auto, convertOnly
    var id: String { rawValue }
    var title: String { loc("mode.\(rawValue)") }
    var symbol: String {
        switch self {
        case .targetSize: "scalemass"
        case .reduction: "arrow.down.right.and.arrow.up.left"
        case .auto: "wand.and.stars"
        case .convertOnly: "arrow.triangle.2.circlepath"
        }
    }
}

extension CompressionSettings {
    /// 写真・動画の処理モードを1つの選択で切り替える。
    var unifiedMode: UnifiedMode {
        get {
            switch photo.mode {
            case .targetSize: .targetSize
            case .reduction: .reduction
            case .autoQuality: .auto
            case .convertOnly: .convertOnly
            }
        }
        set {
            switch newValue {
            case .targetSize:
                photo.mode = .targetSize
                if case .targetSize = video.mode {} else { video.mode = .targetSize(bytes: 50_000_000) }
            case .reduction:
                photo.mode = .reduction
                video.mode = .reduction(percent: photo.reductionPercent)
            case .auto: photo.mode = .autoQuality; if video.mode != .auto, !video.isPreset { video.mode = .auto }
            case .convertOnly: photo.mode = .convertOnly; video.mode = .convertOnly
            }
        }
    }

    var reductionPercent: Double {
        get { photo.reductionPercent }
        set { photo.reductionPercent = newValue; if case .reduction = video.mode { video.mode = .reduction(percent: newValue) } }
    }
}

extension VideoSettings {
    var isPreset: Bool { if case .preset = mode { return true } else { return false } }
}

// MARK: - 容量入力

/// 数値入力+プリセットの容量選択。任意値は正の有限値として検証する。
struct SizePicker: View {
    let title: String
    let presets: [(label: String, bytes: Int64)]
    @Binding var bytes: Int64
    @State private var customText = ""
    @State private var isCustom = false
    let customUnitMB: Bool

    var body: some View {
        Picker(title, selection: Binding(get: { isCustom ? -1 : bytes }, set: { v in
            if v == -1 { isCustom = true } else { isCustom = false; bytes = v }
        })) {
            ForEach(presets, id: \.bytes) { Text($0.label).tag($0.bytes) }
            Text(loc("preset.custom")).tag(Int64(-1))
        }
        .onAppear { isCustom = !presets.contains { $0.bytes == bytes } }
        if isCustom {
            HStack {
                TextField(customUnitMB ? "MB" : "KB", text: $customText)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                    .onChange(of: customText) { _, t in
                        if let v = Double(t.replacingOccurrences(of: ",", with: ".")), InputValidation.positiveFinite(v) {
                            bytes = customUnitMB ? ByteUnit.bytes(megabytes: v) : ByteUnit.bytes(kilobytes: v)
                        }
                    }
                Text(customUnitMB ? "MB" : "KB").foregroundStyle(.secondary)
            }
            if customText.isEmpty == false, Double(customText.replacingOccurrences(of: ",", with: ".")).map({ !InputValidation.positiveFinite($0) }) ?? true {
                Text(loc("validation.positive")).font(.caption).foregroundStyle(.red)
            } else if bytes > 0, bytes < 20 * ByteUnit.kb {
                Text(loc("validation.tooSmall")).font(.caption).foregroundStyle(.orange)   // 品質制約で達成不能の可能性
            }
        }
    }
}

// MARK: - 基本(よく使う操作だけ)

struct BasicSettingsSection: View {
    @Binding var s: CompressionSettings
    var hasPhotos = true
    var hasVideos = true

    static let photoPresets: [(label: String, bytes: Int64)] = [("500 KB", 500_000), ("1 MB", 1_000_000), ("2 MB", 2_000_000), ("5 MB", 5_000_000), ("10 MB", 10_000_000)]
    static let videoPresets: [(label: String, bytes: Int64)] = [("10 MB", 10_000_000), ("25 MB", 25_000_000), ("50 MB", 50_000_000), ("100 MB", 100_000_000), ("500 MB", 500_000_000)]

    var body: some View {
        Section {
            Picker(loc("mode.title"), selection: $s.unifiedMode) {
                ForEach(UnifiedMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.menu)

            switch s.unifiedMode {
            case .targetSize:
                if hasPhotos { SizePicker(title: loc("photo.target"), presets: Self.photoPresets, bytes: $s.photo.targetBytes, customUnitMB: false) }
                if hasVideos, case .targetSize(let b) = s.video.mode {
                    SizePicker(title: loc("video.target"), presets: Self.videoPresets,
                               bytes: Binding(get: { b }, set: { s.video.mode = .targetSize(bytes: $0) }), customUnitMB: true)
                }
            case .reduction:
                Picker(loc("video.reduction"), selection: $s.reductionPercent) {
                    ForEach([25.0, 50.0, 75.0], id: \.self) { Text("\(Int($0)) %").tag($0) }
                }
            case .auto:
                Text(loc("mode.autoNote")).font(.footnote).foregroundStyle(.secondary)
            case .convertOnly:
                if hasPhotos {
                    Picker(loc("photo.format"), selection: Binding(get: { s.photo.outputFormat == .heic ? PhotoOutputFormat.heic : .jpeg },
                                                                   set: { s.photo.outputFormat = $0 })) {
                        Text("JPEG").tag(PhotoOutputFormat.jpeg); Text("HEIC").tag(PhotoOutputFormat.heic)
                    }
                }
                if hasVideos {
                    Picker(loc("video.container"), selection: $s.video.container) {
                        Text("MP4").tag(VideoContainer.mp4); Text("MOV").tag(VideoContainer.mov)
                    }
                }
                Text(loc("mode.convertNote")).font(.footnote).foregroundStyle(.secondary)
            }

            if hasPhotos {
                // HDR写真の扱い: 処理前に簡潔に表示し、設定から対象外にできる
                Toggle(isOn: $s.photo.allowDroppingHDRGainMap) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loc("hdr.toggle"))
                        Text(s.photo.allowDroppingHDRGainMap ? loc("hdr.noticeOn") : loc("hdr.noticeOff"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Toggle(isOn: $s.saveToLibrary) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(loc("save.toLibrary"), systemImage: "photo.badge.plus")
                    Text(s.saveToLibrary ? loc("save.noteLibrary") : loc("save.noteShareOnly")).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: { Text(loc("section.method")) } footer: { Text(loc("method.footer")) }
    }
}

// MARK: - 詳細(必要な場合のみ)

struct AdvancedSettingsSections: View {
    @Binding var s: CompressionSettings
    var hasPhotos = true
    var hasVideos = true

    var body: some View {
        if hasPhotos {
            Section {
                Picker(loc("photo.format"), selection: $s.photo.outputFormat) {
                    Text(loc("photo.format.keep")).tag(PhotoOutputFormat.keepOriginal)
                    Text("JPEG").tag(PhotoOutputFormat.jpeg)
                    Text("HEIC").tag(PhotoOutputFormat.heic)
                }
                Picker(loc("photo.resolution"), selection: $s.photo.resolution) {
                    Text(loc("res.original")).tag(PhotoResolutionPolicy.keepOriginal)
                    Text("2048 px").tag(PhotoResolutionPolicy.maxLongEdge(2048))
                    Text("1600 px").tag(PhotoResolutionPolicy.maxLongEdge(1600))
                }
            } header: { Text(loc("section.photo")) } footer: { Text(loc("photo.footer")) }
        }
        if hasVideos {
            Section {
                if s.unifiedMode == .auto {
                    Picker(loc("video.preset"), selection: Binding(get: { videoAuto }, set: { setVideoAuto($0) })) {
                        Text(loc("preset.auto")).tag(VideoAutoChoice.auto)
                        Text(loc("preset.high")).tag(VideoAutoChoice.high)
                        Text(loc("preset.standard")).tag(VideoAutoChoice.standard)
                        Text(loc("preset.light")).tag(VideoAutoChoice.light)
                    }
                }
                Picker(loc("video.container"), selection: $s.video.container) {
                    Text("MP4").tag(VideoContainer.mp4); Text("MOV").tag(VideoContainer.mov)
                }
                Picker(loc("video.codec"), selection: $s.video.codec) {
                    Text("H.264").tag(VideoCodec.h264); Text("HEVC").tag(VideoCodec.hevc)
                }
                Picker(loc("video.resolution"), selection: $s.video.resolutionCap) {
                    Text(loc("res.original")).tag(VideoResolutionCap.original)
                    Text("1080p").tag(VideoResolutionCap.p1080); Text("720p").tag(VideoResolutionCap.p720); Text("480p").tag(VideoResolutionCap.p480)
                }
                Picker(loc("video.fps"), selection: $s.video.frameRateCap) {
                    Text(loc("fps.original")).tag(VideoFrameRateCap.original)
                    Text(loc("fps.max30")).tag(VideoFrameRateCap.fps30); Text(loc("fps.max60")).tag(VideoFrameRateCap.fps60)
                }
                Toggle(loc("video.keepAudio"), isOn: $s.video.keepAudio)
                Toggle(loc("video.autoDownscale"), isOn: $s.video.allowAutoDownscale)
                Toggle(loc("video.allowFpsReduction"), isOn: $s.video.allowFrameRateReduction)
            } header: { Text(loc("section.video")) } footer: { Text(loc("video.footer")) }
        }
        Section {
            Toggle(loc("common.keepLocation"), isOn: $s.keepLocation)
            Toggle(loc("common.keepDate"), isOn: $s.keepCreationDate)
            Toggle(loc("common.icloud"), isOn: $s.allowICloudDownload)
            Toggle(loc("common.skipProcessed"), isOn: $s.skipAlreadyProcessed)
        } header: { Text(loc("section.common")) } footer: { Text(loc("common.footer")) }
    }

    private enum VideoAutoChoice: Hashable { case auto, high, standard, light }
    private var videoAuto: VideoAutoChoice {
        switch s.video.mode { case .preset(.high): .high; case .preset(.standard): .standard; case .preset(.light): .light; default: .auto }
    }
    private func setVideoAuto(_ c: VideoAutoChoice) {
        switch c {
        case .auto: s.video.mode = .auto
        case .high: s.video.mode = .preset(.high)
        case .standard: s.video.mode = .preset(.standard)
        case .light: s.video.mode = .preset(.light)
        }
    }
}

/// 処理設定シート(実行前に影響範囲を表示)。基本は少ない操作、詳細は折りたたみ。
struct CompressionSettingsSheet: View {
    let targets: [MediaAsset]
    @State var settings: CompressionSettings
    let onRun: (CompressionSettings) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showAdvanced = false

    init(targets: [MediaAsset], initial: CompressionSettings, onRun: @escaping (CompressionSettings) -> Void) {
        self.targets = targets; _settings = State(initialValue: initial); self.onRun = onRun
    }

    private var photos: [MediaAsset] { targets.filter { $0.kind == .photo } }
    private var videos: [MediaAsset] { targets.filter { $0.kind == .video } }
    private var excluded: [MediaAsset] { targets.filter { !$0.isProcessable } }

    var body: some View {
        NavigationStack {
            Form {
                summarySection
                BasicSettingsSection(s: $settings, hasPhotos: !photos.isEmpty, hasVideos: !videos.isEmpty)
                Section {
                    DisclosureGroup(loc("sheet.advanced"), isExpanded: $showAdvanced) {
                        AdvancedSettingsSections(s: $settings, hasPhotos: !photos.isEmpty, hasVideos: !videos.isEmpty)
                    }
                }
            }
            .navigationTitle(loc("sheet.title"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(loc("action.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(loc("sheet.run", targets.count - excluded.count)) { onRun(settings) }
                        .disabled(targets.count == excluded.count || !isValid)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 600)
        #endif
    }

    private var isValid: Bool {
        settings.photo.targetBytes > 0
        && { if case .targetSize(let b) = settings.video.mode { return b > 0 } else { return true } }()
    }

    /// 実行前: 対象件数・処理方法・画質低下・iCloud要否・除外・推定削減(計測可能な場合)
    private var summarySection: some View {
        Section {
            LabeledContent(loc("sheet.count")) { Text(loc("sheet.countValue", photos.count, videos.count)) }
            if !excluded.isEmpty {
                DisclosureGroup(loc("sheet.excluded", excluded.count)) {
                    ForEach(Array(Dictionary(grouping: excluded, by: { $0.exclusionReason ?? .unknown }).sorted { $0.key.rawValue < $1.key.rawValue }), id: \.key) { k, v in
                        Text("\(k.localizedReason) × \(v.count)").font(.footnote)
                    }
                }
            }
            if let est = estimatedPhotoSavings {
                LabeledContent(loc("sheet.estimate")) { Text("≈ " + bytesText(est)).foregroundStyle(.secondary) }
                Text(loc("sheet.estimateNote")).font(.caption).foregroundStyle(.secondary)
            }
            if settings.unifiedMode != .convertOnly { Label(loc("sheet.quality"), systemImage: "slider.horizontal.3").font(.footnote) }
            if settings.allowICloudDownload == false { Label(loc("sheet.icloudOff"), systemImage: "icloud.slash").font(.footnote) }
            else { Label(loc("sheet.icloudOn"), systemImage: "icloud.and.arrow.down").font(.footnote) }
            if settings.saveToLibrary { Label(loc("sheet.keepOriginals"), systemImage: "tray.full").font(.footnote) }
        } header: { Text(loc("sheet.summary")) }
    }

    /// 容量指定の写真のみ・容量既知の項目の上限見積り(推定)。実測値とは別物として表示する。
    private var estimatedPhotoSavings: Int64? {
        let known = photos.filter { $0.isProcessable && $0.byteSize != nil }
        guard !known.isEmpty else { return nil }
        switch settings.photo.mode {
        case .targetSize: return known.reduce(Int64(0)) { $0 + max(0, $1.byteSize! - settings.photo.targetBytes) }
        case .reduction: return known.reduce(Int64(0)) { $0 + Int64(Double($1.byteSize!) * settings.photo.reductionPercent / 100) }
        default: return nil
        }
    }
}
