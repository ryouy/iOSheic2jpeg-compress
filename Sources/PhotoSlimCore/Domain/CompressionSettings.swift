import Foundation

// MARK: - 写真

/// 写真の処理モード(動画と共通の4種)。
/// - targetSize: 指定容量以下 / reduction: 指定割合を削減 / autoQuality: 画質優先の自動圧縮 / convertOnly: 形式変換のみ
/// 出力形式(`PhotoOutputFormat`)が元と異なる場合は、どのモードでも形式変換を伴う。
public enum PhotoProcessingMode: String, Codable, Sendable, CaseIterable {
    case targetSize, reduction, autoQuality, convertOnly

    /// 旧名称との互換(形式変換の有無は出力形式設定で決まる)
    public static var compressOnly: PhotoProcessingMode { .targetSize }
    public static var convertAndCompress: PhotoProcessingMode { .targetSize }

    /// 容量探索(品質×解像度)を行うモードか
    public var searchesForSize: Bool { self == .targetSize || self == .reduction }
}

public enum PhotoOutputFormat: String, Codable, Sendable, CaseIterable {
    case keepOriginal, jpeg, heic
}

public enum PhotoResolutionPolicy: Codable, Sendable, Hashable {
    case keepOriginal
    case maxLongEdge(Int)
}

public struct PhotoSettings: Codable, Sendable, Hashable {
    public var mode: PhotoProcessingMode
    public var outputFormat: PhotoOutputFormat
    public var targetBytes: Int64              // 1ファイル当たりの上限(targetSize)
    public var reductionPercent: Double        // reductionモードの削減率(%)
    public var autoQualityJPEG: Double         // autoQuality: JPEG品質
    public var autoQualityHEIC: Double         // autoQuality: HEIC品質
    public var resolution: PhotoResolutionPolicy
    public var convertQuality: Double          // 形式変換のみの品質(0.95)
    public var maxQuality: Double              // 探索範囲上限 0.95
    public var minQuality: Double              // 探索範囲下限 0.35
    public var maxIterationsPerResolution: Int // 10
    public var downscaleStep: Double           // 0.85
    public var maxDownscaleSteps: Int          // 8
    public var minLongEdge: Int                // 640
    /// HDR写真(ゲインマップ付き)を処理対象とし、SDRで出力する(HDR情報は失われる)。既定ON。
    /// OFFの場合、ゲインマップ付き写真は処理対象外になる。
    public var allowDroppingHDRGainMap: Bool

    public init(mode: PhotoProcessingMode = .targetSize,
                outputFormat: PhotoOutputFormat = .jpeg,
                targetBytes: Int64 = 1 * ByteUnit.mb,
                reductionPercent: Double = 50, autoQualityJPEG: Double = 0.80, autoQualityHEIC: Double = 0.65,
                resolution: PhotoResolutionPolicy = .keepOriginal,
                convertQuality: Double = 0.95, maxQuality: Double = 0.95, minQuality: Double = 0.35,
                maxIterationsPerResolution: Int = 10, downscaleStep: Double = 0.85,
                maxDownscaleSteps: Int = 8, minLongEdge: Int = 640,
                allowDroppingHDRGainMap: Bool = true) {
        self.mode = mode; self.outputFormat = outputFormat; self.targetBytes = targetBytes
        self.reductionPercent = reductionPercent; self.autoQualityJPEG = autoQualityJPEG; self.autoQualityHEIC = autoQualityHEIC
        self.resolution = resolution; self.convertQuality = convertQuality
        self.maxQuality = maxQuality; self.minQuality = minQuality
        self.maxIterationsPerResolution = maxIterationsPerResolution
        self.downscaleStep = downscaleStep; self.maxDownscaleSteps = maxDownscaleSteps
        self.minLongEdge = minLongEdge; self.allowDroppingHDRGainMap = allowDroppingHDRGainMap
    }

    public static let `default` = PhotoSettings()
}

// MARK: - 動画

public enum VideoCompressionMode: Codable, Sendable, Hashable {
    case targetSize(bytes: Int64)
    case reduction(percent: Double)          // 25 / 50 / 75 / 任意
    case auto                                // 画質優先の自動圧縮(解像度・FPSは原本維持)
    case preset(VideoQualityPreset)          // 詳細: 最大解像度を伴う画質プリセット
    case convertOnly                         // 形式(コンテナ)変換のみ。可能ならパススルー
}

public enum VideoQualityPreset: String, Codable, Sendable, CaseIterable {
    case high, standard, light
    public var maxShortSidePixels: Int { // 高画質2160p / 標準1080p / 軽量720p (長辺基準の「p」=短辺)
        switch self { case .high: 2160; case .standard: 1080; case .light: 720 }
    }
}

public enum VideoContainer: String, Codable, Sendable, CaseIterable { case mp4, mov }
public enum VideoCodec: String, Codable, Sendable, CaseIterable { case h264, hevc }

public enum VideoResolutionCap: Int, Codable, Sendable, CaseIterable {
    case original = 0, p1080 = 1080, p720 = 720, p480 = 480
}

public enum VideoFrameRateCap: Int, Codable, Sendable, CaseIterable {
    case original = 0, fps30 = 30, fps60 = 60
}

public struct VideoSettings: Codable, Sendable, Hashable {
    public var mode: VideoCompressionMode
    public var container: VideoContainer
    public var codec: VideoCodec
    public var resolutionCap: VideoResolutionCap
    public var frameRateCap: VideoFrameRateCap
    public var keepAudio: Bool
    /// 目標到達のため、ユーザー固定でない場合に解像度を段階的に下げる。
    public var allowAutoDownscale: Bool
    /// 目標到達のため元FPS>30のとき30fpsへ下げることを許容。
    public var allowFrameRateReduction: Bool
    public var maxAttempts: Int   // 初回含め4

    public init(mode: VideoCompressionMode = .reduction(percent: 50), container: VideoContainer = .mp4,
                codec: VideoCodec = .h264, resolutionCap: VideoResolutionCap = .original,
                frameRateCap: VideoFrameRateCap = .original, keepAudio: Bool = true,
                allowAutoDownscale: Bool = true, allowFrameRateReduction: Bool = false,
                maxAttempts: Int = 4) {
        self.mode = mode; self.container = container; self.codec = codec
        self.resolutionCap = resolutionCap; self.frameRateCap = frameRateCap
        self.keepAudio = keepAudio; self.allowAutoDownscale = allowAutoDownscale
        self.allowFrameRateReduction = allowFrameRateReduction; self.maxAttempts = maxAttempts
    }

    public static let `default` = VideoSettings()
}

// MARK: - 共通

public struct CompressionSettings: Codable, Sendable, Hashable {
    public var photo: PhotoSettings
    public var video: VideoSettings
    public var keepLocation: Bool
    public var keepCreationDate: Bool
    public var allowICloudDownload: Bool
    /// 元の項目は残す(既定)。削除は結果画面での明示操作のみ。
    public var keepOriginals: Bool
    /// 写真ライブラリへ保存する。OFFなら圧縮して共有するだけ(ライブラリは変更せず、原本削除も不可)。
    public var saveToLibrary: Bool
    /// 以前の処理で保存済みの項目(および保存コピー自体)を重複処理しない。
    public var skipAlreadyProcessed: Bool

    public init(photo: PhotoSettings = .default, video: VideoSettings = .default,
                keepLocation: Bool = true, keepCreationDate: Bool = true,
                allowICloudDownload: Bool = false, keepOriginals: Bool = true,
                saveToLibrary: Bool = true, skipAlreadyProcessed: Bool = true) {
        self.photo = photo; self.video = video; self.keepLocation = keepLocation
        self.keepCreationDate = keepCreationDate; self.allowICloudDownload = allowICloudDownload
        self.keepOriginals = keepOriginals; self.saveToLibrary = saveToLibrary
        self.skipAlreadyProcessed = skipAlreadyProcessed
    }

    public static let `default` = CompressionSettings()
}
