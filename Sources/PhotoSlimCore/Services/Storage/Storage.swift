import Foundation

/// ジョブ専用の一時領域と空き容量の管理。
public struct TempWorkspace: Sendable {
    public let root: URL
    /// テスト用: 空き容量を固定値で返す(空き容量不足の検知を検証するため)
    public var availableBytesOverride: Int64?
    public init(root: URL? = nil, availableBytesOverride: Int64? = nil) {
        self.availableBytesOverride = availableBytesOverride
        self.root = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSlimJobs", isDirectory: true)
    }

    public func jobDirectory(_ id: UUID) throws -> URL {
        let d = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    public func itemDirectory(job: UUID, index: Int) throws -> URL {
        let d = try jobDirectory(job).appendingPathComponent("\(index)", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    public func removeJob(_ id: UUID) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    /// 起動時: 実行中でないジョブの未使用一時ファイルを削除。
    public func removeAll(except keep: Set<UUID> = []) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for u in items where UUID(uuidString: u.lastPathComponent).map({ !keep.contains($0) }) ?? true {
            try? FileManager.default.removeItem(at: u)
        }
    }

    public func availableBytes() -> Int64 {
        if let o = availableBytesOverride { return o }
        let probe = FileManager.default.temporaryDirectory
        if let v = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let c = v.volumeAvailableCapacityForImportantUsage { return c }
        return .max
    }

    /// 処理に必要な一時容量の見積り(原本+出力+余裕)。サイズ不明時は控えめな既定値。
    public static func requiredBytes(originalBytes: Int64?, kind: MediaKind) -> Int64 {
        let margin: Int64 = 20 * ByteUnit.mb
        guard let o = originalBytes else { return kind == .video ? 500 * ByteUnit.mb : 50 * ByteUnit.mb }
        return o * (kind == .video ? 2 : 3) + margin
    }
}

/// 計測済み容量のキャッシュ(原本取得後の実測値のみ)。識別子+変更日時が一致する間だけ有効。
public actor SizeCache {
    struct Entry: Codable { var bytes: Int64; var modified: Date? }
    private var entries: [String: Entry] = [:]
    private let url: URL?
    private var dirty = false

    public init(url: URL? = nil) {
        self.url = url
        if let url, let d = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([String: Entry].self, from: d) {
            entries = e
        }
    }

    public func bytes(id: String, modified: Date?) -> Int64? {
        guard let e = entries[id], e.modified == modified else { return nil }
        return e.bytes
    }
    public func set(id: String, bytes: Int64, modified: Date?) {
        entries[id] = Entry(bytes: bytes, modified: modified); dirty = true
    }
    public func snapshot(ids: [String]) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for id in ids { if let e = entries[id] { out[id] = e.bytes } }
        return out
    }
    public func flush() {
        guard dirty, let url, let d = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic); dirty = false
    }
    public func clear() { entries = [:]; dirty = true; flush() }
}

/// ジョブの永続化(履歴兼用)。画像・位置座標そのものは保存しない(モデルが保持しない)。
public actor JobStore {
    private let directory: URL?
    private var jobs: [UUID: CompressionJob] = [:]

    public init(directory: URL? = nil) {
        self.directory = directory
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        for u in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where u.pathExtension == "json" {
            if let d = try? Data(contentsOf: u), let j = try? dec.decode(CompressionJob.self, from: d) { jobs[j.id] = j }
        }
    }

    public func save(_ job: CompressionJob) {
        jobs[job.id] = job
        guard let directory else { return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(job) {
            try? d.write(to: directory.appendingPathComponent("\(job.id.uuidString).json"), options: .atomic)
        }
    }

    public func job(_ id: UUID) -> CompressionJob? { jobs[id] }

    public func allJobs() -> [CompressionJob] { jobs.values.sorted { $0.createdAt > $1.createdAt } }

    public func delete(_ id: UUID) {
        jobs[id] = nil
        if let directory { try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(id.uuidString).json")) }
    }

    public func deleteAll() { for id in Array(jobs.keys) { delete(id) } }

    /// 重複処理防止: 同じ原本(同じ変更日時)から作られた保存コピーのID。
    public func savedCopy(of originalID: String, modified: Date?) -> String? {
        for j in jobs.values { for r in j.results where r.originalID == originalID && r.state.hasSavedCopy {
            if let n = r.newID, r.originalModificationDate == modified { return n }
        } }
        return nil
    }
    /// このIDが過去の処理で保存された「出力コピー」自体か。
    public func isOutputAsset(_ id: String) -> Bool {
        jobs.values.contains { $0.results.contains { $0.newID == id } }
    }

    /// 再起動時: running のまま残ったジョブを interrupted にし、中間状態の項目を整理する。
    /// - 完了済み項目はそのまま保持。
    /// - fetching/encoding/validating は未保存なので pending に戻す(再開可能)。
    /// - saving は保存結果が不明: 自動再試行せず手動確認(重複保存・誤削除を避ける)。
    @discardableResult
    public func recoverInterrupted() -> [CompressionJob] {
        var recovered: [CompressionJob] = []
        for var j in jobs.values where j.status == .running {
            j.status = .interrupted
            for i in j.results.indices {
                switch j.results[i].state {
                case .fetching, .encoding, .validating: j.results[i].state = .pending
                case .saving:
                    j.results[i].state = .failed
                    j.results[i].errorCode = .saveFailed
                    j.results[i].needsManualReview = true
                default: break
                }
            }
            save(j); recovered.append(j)
        }
        return recovered
    }
}

/// 「共有のみ」モードで出力を保持する場所。ライブラリには保存しない。
public struct OutputStore: Sendable {
    public let root: URL
    public init(root: URL? = nil) {
        self.root = root ?? ((try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
                             ?? FileManager.default.temporaryDirectory).appendingPathComponent("PhotoSlimOutputs", isDirectory: true)
    }

    /// 出力を移動し、root からの相対パスを返す。
    public func keep(_ file: URL, job: UUID, index: Int, ext: String) throws -> String {
        let rel = "\(job.uuidString)/\(index).\(ext)"
        let dest = root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: file, to: dest)
        return rel
    }
    public func url(for relative: String) -> URL { root.appendingPathComponent(relative) }
    public func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: url(for: relative).path) }
    public func removeJob(_ id: UUID) { try? FileManager.default.removeItem(at: root.appendingPathComponent(id.uuidString)) }
    public func removeAll() { try? FileManager.default.removeItem(at: root) }
}
