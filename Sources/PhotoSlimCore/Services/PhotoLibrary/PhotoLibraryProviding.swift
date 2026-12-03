import Foundation
import CoreGraphics
import CoreLocation
import AVFoundation

public enum AuthorizationState: String, Sendable {
    case notDetermined, denied, restricted, limited, authorized
    /// 何らかの形で読み取り可能(limitedは許可済み素材のみ)
    public var canRead: Bool { self == .authorized || self == .limited }
}

public enum LibrarySort: String, Sendable, CaseIterable { case newest, oldest, size }

public enum LibraryTypeFilter: String, Sendable, CaseIterable { case all, photos, videos }

public struct LibraryQuery: Sendable, Equatable {
    public var type: LibraryTypeFilter = .all
    public var albumID: String?
    public var sort: LibrarySort = .newest
    public init(type: LibraryTypeFilter = .all, albumID: String? = nil, sort: LibrarySort = .newest) {
        self.type = type; self.albumID = albumID; self.sort = sort
    }
}

public struct AlbumInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let count: Int
    public init(id: String, title: String, count: Int) { self.id = id; self.title = title; self.count = count }
}

/// PHAssetから取得した、保持・再現対象のメタデータ(座標等は永続化しない)。
public struct OriginalAssetMetadata: Sendable {
    public var creationDate: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public var isFavorite: Bool
    public var userAlbumIDs: [String]
    public var modificationDate: Date?
    public init(creationDate: Date? = nil, latitude: Double? = nil, longitude: Double? = nil, altitude: Double? = nil,
                isFavorite: Bool = false, userAlbumIDs: [String] = [], modificationDate: Date? = nil) {
        self.creationDate = creationDate; self.latitude = latitude; self.longitude = longitude
        self.altitude = altitude; self.isFavorite = isFavorite; self.userAlbumIDs = userAlbumIDs
        self.modificationDate = modificationDate
    }
    public var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

public struct ExportedFile: Sendable {
    public let url: URL
    public let bytes: Int64      // 取得後の実測バイト数
    public let metadata: OriginalAssetMetadata
    public init(url: URL, bytes: Int64, metadata: OriginalAssetMetadata) {
        self.url = url; self.bytes = bytes; self.metadata = metadata
    }
}

public struct SaveRequest: Sendable {
    public var fileURL: URL
    public var kind: MediaKind
    public var creationDate: Date?       // nilなら設定しない(システムが保存日時を付与)
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public var isFavorite: Bool
    public init(fileURL: URL, kind: MediaKind, creationDate: Date? = nil, latitude: Double? = nil,
                longitude: Double? = nil, altitude: Double? = nil, isFavorite: Bool = false) {
        self.fileURL = fileURL; self.kind = kind; self.creationDate = creationDate
        self.latitude = latitude; self.longitude = longitude; self.altitude = altitude; self.isFavorite = isFavorite
    }
}

public struct SavedAssetInfo: Sendable {
    public var exists: Bool
    public var creationDate: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public var isFavorite: Bool
    public init(exists: Bool, creationDate: Date? = nil, latitude: Double? = nil, longitude: Double? = nil,
                altitude: Double? = nil, isFavorite: Bool = false) {
        self.exists = exists; self.creationDate = creationDate; self.latitude = latitude; self.longitude = longitude
        self.altitude = altitude; self.isFavorite = isFavorite
    }
}

public enum DeletionOutcome: Sendable, Equatable {
    case deleted
    case denied      // ユーザーが写真アプリの確認で拒否
    case failed(String)
}

/// PhotoKitの抽象。テストでは偽実装を差し込む。
public protocol PhotoLibraryProviding: Sendable {
    var authorization: AuthorizationState { get }
    func requestAuthorization() async -> AuthorizationState
    /// ライブラリ/権限の外部変更通知
    func changes() -> AsyncStream<Void>

    func fetchIdentifiers(query: LibraryQuery) async -> [String]
    /// 原本をダウンロードせずに取得できる情報のみ(サイズはキャッシュがあれば)
    func assets(for ids: [String]) async -> [MediaAsset]
    func albums() async -> [AlbumInfo]
    /// ネットワーク不使用のサムネイル。キャッシュなし/iCloudのみならnil
    func thumbnail(for id: String, pixelSize: CGSize) async -> CGImage?

    /// 原本をジョブ専用ディレクトリへファイルとして取得。公開API(PHAssetResourceManager)のみ。
    func exportOriginal(id: String, to directory: URL, allowNetwork: Bool) async throws -> ExportedFile
    func currentModificationDate(id: String) async -> Date?
    func save(_ request: SaveRequest) async throws -> String
    func addToAlbums(newID: String, albumIDs: [String]) async -> Bool
    func savedAssetInfo(id: String) async -> SavedAssetInfo
    /// 保存済みアセットの実ファイルを一時領域へ書き出して再検証に使う
    func exportSaved(id: String, to directory: URL) async throws -> ExportedFile
    func deleteAssets(ids: [String]) async -> DeletionOutcome
    /// 動画の再生用アセット(ネットワーク不使用。iCloudのみ等で取得できなければnil)
    func previewVideo(id: String) async -> AVAsset?
}

public extension PhotoLibraryProviding {
    func previewVideo(id: String) async -> AVAsset? { nil }
}
