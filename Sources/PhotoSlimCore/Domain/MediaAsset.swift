import Foundation

public enum MediaKind: String, Codable, Sendable, CaseIterable {
    case photo, video
}

/// 静止画の形式。拡張子ではなくUTType/実データから判定した結果を保持する。
public enum PhotoFormat: String, Codable, Sendable {
    case heic, jpeg, png, raw, gif, other
}

/// 特殊素材フラグ。既定で処理対象外とし、理由を表示する(F11は将来)。
public enum SpecialKind: String, Codable, Sendable, CaseIterable {
    case livePhoto, raw, animated, depthOrHDR, hdrPhoto, edited
    case hdrVideo, cinematic, slowMotion, spatial, multiTrack
    case png            // 透明部分を含むPNG(JPEG/HEICへ変換すると透明が失われるため対象外)
    case unknown        // 判定不能 → 安全側(処理・原本削除しない)

    public var reasonKey: String { "special.\(rawValue)" }
}

public struct MediaAsset: Identifiable, Hashable, Codable, Sendable {
    public var id: String { localIdentifier }
    public let localIdentifier: String
    public let kind: MediaKind
    public var uti: String?                 // 例: public.heic
    public var photoFormat: PhotoFormat?
    public var container: String?           // 動画: mov / mp4
    public var codec: String?               // 動画: avc1 / hvc1 …(コンテナとは別属性)
    public var byteSize: Int64?             // 未計測は nil(「—」表示)
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var duration: TimeInterval?
    public var frameRate: Double?
    public var creationDate: Date?
    public var hasLocation: Bool
    public var isFavorite: Bool
    public var specialKinds: Set<SpecialKind>
    public var modificationDate: Date?
    public var isLocallyAvailable: Bool?    // false = iCloudのみ。nilは不明

    public init(localIdentifier: String, kind: MediaKind, uti: String? = nil,
                photoFormat: PhotoFormat? = nil, container: String? = nil, codec: String? = nil,
                byteSize: Int64? = nil, pixelWidth: Int = 0, pixelHeight: Int = 0,
                duration: TimeInterval? = nil, frameRate: Double? = nil,
                creationDate: Date? = nil, hasLocation: Bool = false, isFavorite: Bool = false,
                specialKinds: Set<SpecialKind> = [], modificationDate: Date? = nil,
                isLocallyAvailable: Bool? = nil) {
        self.localIdentifier = localIdentifier; self.kind = kind; self.uti = uti
        self.photoFormat = photoFormat; self.container = container; self.codec = codec
        self.byteSize = byteSize; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.duration = duration; self.frameRate = frameRate; self.creationDate = creationDate
        self.hasLocation = hasLocation; self.isFavorite = isFavorite
        self.specialKinds = specialKinds; self.modificationDate = modificationDate
        self.isLocallyAvailable = isLocallyAvailable
    }

    /// 初期版で処理可能か。特殊素材は除外。
    public var isProcessable: Bool { specialKinds.isEmpty && exclusionReason == nil }

    public var exclusionReason: SpecialKind? {
        if let k = specialKinds.sorted(by: { $0.rawValue < $1.rawValue }).first { return k }
        if kind == .photo, let f = photoFormat, f != .heic, f != .jpeg, f != .png { return .unknown }
        return nil
    }
}
