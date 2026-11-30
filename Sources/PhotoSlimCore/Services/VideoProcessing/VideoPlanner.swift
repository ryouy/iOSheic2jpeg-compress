import Foundation

public struct VideoSourceInfo: Sendable, Equatable {
    public var displayWidth: Int         // 向き適用後
    public var displayHeight: Int
    public var duration: TimeInterval
    public var frameRate: Double
    public var hasAudio: Bool
    public var bytes: Int64
    public var estimatedVideoBitrate: Int?   // 原本の映像ビットレート(bps)。不明ならnil

    public init(displayWidth: Int, displayHeight: Int, duration: TimeInterval, frameRate: Double,
                hasAudio: Bool, bytes: Int64, estimatedVideoBitrate: Int? = nil) {
        self.displayWidth = displayWidth; self.displayHeight = displayHeight; self.duration = duration
        self.frameRate = frameRate; self.hasAudio = hasAudio; self.bytes = bytes
        self.estimatedVideoBitrate = estimatedVideoBitrate
    }
    public var shortSide: Int { min(displayWidth, displayHeight) }
}

public struct VideoEncodeParams: Sendable, Equatable {
    public var videoBitrate: Int      // bps
    public var audioBitrate: Int      // bps (0 = 音声なし)
    public var outputWidth: Int       // 向き適用後の表示サイズ(偶数)
    public var outputHeight: Int
    public var frameRate: Double
    public var codec: VideoCodec
}

public enum VideoPlan: Sendable, Equatable {
    case params(VideoEncodeParams)
    /// 品質下限のため達成不能(圧縮前/再試行時に検出)。
    case unreachable(reason: String)
}

/// ビットレート計算・再試行方針(仕様6.3, 6.4)。品質下限表は実機テストで調整する前提の暫定値。
public enum VideoPlanner {
    public static let containerOverhead = 0.95
    public static let defaultAudioBitrate = 128_000
    public static let minAudioBitrate = 96_000

    // MARK: 目標容量

    /// 目標バイト数。プリセットは固定容量を保証しないためnil。
    public static func targetBytes(mode: VideoCompressionMode, source: VideoSourceInfo) -> Int64? {
        switch mode {
        case .targetSize(let b): return b
        case .reduction(let p):
            guard p > 0, p < 100 else { return nil }
            return Int64((Double(source.bytes) * (1 - p / 100)).rounded(.down))
        case .preset, .auto, .convertOnly: return nil
        }
    }

    // MARK: ビットレート

    /// 初期映像ビットレート = floor(B×8×0.95 / T − A)
    public static func initialVideoBitrate(targetBytes B: Int64, duration T: TimeInterval, audioBitrate A: Int) -> Int {
        guard T > 0 else { return 0 }
        return Int((Double(B) * 8 * containerOverhead / T - Double(A)).rounded(.down))
    }

    /// 品質下限(bits/pixel/frame)。コーデック別。実機で調整する。
    static func floorBitsPerPixel(_ c: VideoCodec) -> Double { c == .hevc ? 0.015 : 0.025 }

    public static func qualityFloorBitrate(codec: VideoCodec, width: Int, height: Int, fps: Double) -> Int {
        Int(floorBitsPerPixel(codec) * Double(width * height) * fps)
    }

    /// 解像度の段(短辺)。入力より高い段は飛ばす。
    public static let ladder = [2160, 1080, 720, 480]

    /// 短辺上限を適用した偶数寸法。アップスケールしない。
    public static func outputSize(source: VideoSourceInfo, shortSideLimit: Int?) -> (Int, Int) {
        var w = Double(source.displayWidth), h = Double(source.displayHeight)
        if let lim = shortSideLimit, lim < source.shortSide {
            let s = Double(lim) / Double(source.shortSide)
            w *= s; h *= s
        }
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded(.down)) * 2) }
        return (even(w), even(h))
    }

    static func userShortSideCap(_ s: VideoSettings) -> Int? {
        var caps: [Int] = []
        if s.resolutionCap != .original { caps.append(s.resolutionCap.rawValue) }
        if case .preset(let p) = s.mode { caps.append(p.maxShortSidePixels) }
        return caps.min()
    }

    static func ladderSteps(below current: Int, source: VideoSourceInfo) -> [Int] {
        ladder.filter { $0 < current && $0 < source.shortSide }
    }

    public static func effectiveFPS(source: VideoSourceInfo, settings: VideoSettings, reduced: Bool) -> Double {
        var fps = source.frameRate > 0 ? source.frameRate : 30
        if settings.frameRateCap != .original { fps = min(fps, Double(settings.frameRateCap.rawValue)) }
        if reduced { fps = min(fps, 30) }
        return fps
    }

    public static func audioBitrate(source: VideoSourceInfo, settings: VideoSettings, low: Bool = false) -> Int {
        guard source.hasAudio, settings.keepAudio else { return 0 }
        return low ? minAudioBitrate : defaultAudioBitrate
    }

    // MARK: 計画

    /// 試行状態(解像度段・FPS低減)を持ちながら次の試行パラメータを決める。
    public struct Planner: Sendable {
        public let source: VideoSourceInfo
        public let settings: VideoSettings
        public private(set) var shortSideLimit: Int?
        public private(set) var fpsReduced = false
        public private(set) var lowAudio = false
        public let target: Int64?

        public init(source: VideoSourceInfo, settings: VideoSettings) {
            self.source = source; self.settings = settings
            self.shortSideLimit = VideoPlanner.userShortSideCap(settings)
            self.target = VideoPlanner.targetBytes(mode: settings.mode, source: source)
        }

        func params(videoBitrate: Int) -> VideoEncodeParams {
            let (w, h) = VideoPlanner.outputSize(source: source, shortSideLimit: shortSideLimit)
            return VideoEncodeParams(
                videoBitrate: videoBitrate,
                audioBitrate: VideoPlanner.audioBitrate(source: source, settings: settings, low: lowAudio),
                outputWidth: w, outputHeight: h,
                frameRate: VideoPlanner.effectiveFPS(source: source, settings: settings, reduced: fpsReduced),
                codec: settings.codec)
        }

        func floorBitrate() -> Int {
            let p = params(videoBitrate: 0)
            return VideoPlanner.qualityFloorBitrate(codec: settings.codec, width: p.outputWidth,
                                                    height: p.outputHeight, fps: p.frameRate)
        }

        /// 初回パラメータ。目標が品質下限を下回る場合、許される範囲で解像度/FPSを下げて判定する。
        public mutating func initial() -> VideoPlan {
            guard let target else { return .params(presetParams()) }
            guard target > 0, source.duration > 0 else { return .unreachable(reason: "invalidTarget") }
            while true {
                let a = VideoPlanner.audioBitrate(source: source, settings: settings, low: lowAudio)
                let vb = VideoPlanner.initialVideoBitrate(targetBytes: target, duration: source.duration, audioBitrate: a)
                if vb >= floorBitrate() { return .params(params(videoBitrate: vb)) }
                if !degrade() { return .unreachable(reason: "belowQualityFloor") }
            }
        }

        /// 実測が目標を超えたときの再計算(原本から再エンコードする前提)。
        public mutating func next(previous: VideoEncodeParams, measuredBytes: Int64) -> VideoPlan {
            guard let target else { return .unreachable(reason: "noTarget") }
            let audioBytes = Double(previous.audioBitrate) * source.duration / 8
            let measuredVideo = max(1, Double(measuredBytes) - audioBytes)
            let targetVideo = max(1, Double(target) - audioBytes)
            var vb = Int((Double(previous.videoBitrate) * targetVideo / measuredVideo * VideoPlanner.containerOverhead).rounded(.down))
            vb = min(vb, previous.videoBitrate - 1)   // 必ず前回より下げる
            while vb < floorBitrate() {
                if !degrade() { return .unreachable(reason: "belowQualityFloor") }
                // 解像度/FPS変更後は予算から再計算
                let a = VideoPlanner.audioBitrate(source: source, settings: settings, low: lowAudio)
                vb = VideoPlanner.initialVideoBitrate(targetBytes: target, duration: source.duration, audioBitrate: a)
                vb = Int(Double(vb) * 0.97)
            }
            return .params(params(videoBitrate: vb))
        }

        /// 品質を保てないとき許可された手段で1段階劣化させる。不可ならfalse。
        mutating func degrade() -> Bool {
            if source.hasAudio, settings.keepAudio, !lowAudio { lowAudio = true; return true }   // 128→96kbps
            if settings.allowAutoDownscale {
                let current = VideoPlanner.outputSize(source: source, shortSideLimit: shortSideLimit)
                let curShort = min(current.0, current.1)
                if let step = VideoPlanner.ladderSteps(below: curShort, source: source).first {
                    shortSideLimit = step; return true
                }
            }
            if settings.allowFrameRateReduction, !fpsReduced,
               VideoPlanner.effectiveFPS(source: source, settings: settings, reduced: false) > 30 {
                fpsReduced = true; return true
            }
            return false
        }

        func presetParams() -> VideoEncodeParams {
            let (w, h) = VideoPlanner.outputSize(source: source, shortSideLimit: shortSideLimit)
            let fps = VideoPlanner.effectiveFPS(source: source, settings: settings, reduced: false)
            var bpp: Double
            switch settings.mode {
            case .auto: bpp = 0.09                 // 画質優先: 高めのビットレートで原本の解像度・FPSを維持
            case .convertOnly: bpp = 0.12          // コーデック変更を伴う変換のみ(ほぼ劣化なしを狙う)
            case .preset(.high): bpp = 0.10
            case .preset(.standard): bpp = 0.07
            default: bpp = 0.05
            }
            if settings.codec == .hevc { bpp *= 0.6 }
            var vb = Int(bpp * Double(w * h) * fps)
            if let src = source.estimatedVideoBitrate { vb = min(vb, Int(Double(src) * 0.9)) }   // 原本より重くしない
            vb = max(vb, VideoPlanner.qualityFloorBitrate(codec: settings.codec, width: w, height: h, fps: fps))
            return VideoEncodeParams(
                videoBitrate: vb, audioBitrate: VideoPlanner.audioBitrate(source: source, settings: settings),
                outputWidth: w, outputHeight: h, frameRate: fps, codec: settings.codec)
        }
    }
}
