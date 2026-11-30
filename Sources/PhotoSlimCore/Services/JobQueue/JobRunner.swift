import Foundation
import UniformTypeIdentifiers

public struct JobProgress: Sendable {
    public var completed: Int
    public var total: Int
    public var currentIndex: Int?
    public var currentAssetID: String?
    public var stage: ItemState?
    public var succeeded = 0, failed = 0, skipped = 0, unreached = 0
    /// 温度・メモリのため待機中の理由キー(例: thermal.serious)
    public var waitingReason: String?
}

public struct JobRunnerDependencies: Sendable {
    public var library: PhotoLibraryProviding
    public var imageCompressor: ImageCompressing
    public var videoService: VideoCompressionService
    public var store: JobStore
    public var workspace: TempWorkspace
    /// 「共有のみ」で保持する出力の置き場(Caches配下。ライブラリは変更しない)
    public var outputs: OutputStore
    public var governor: ProcessingGovernor
    public init(library: PhotoLibraryProviding, imageCompressor: ImageCompressing = ImageIOCompressor(),
                videoService: VideoCompressionService = VideoCompressionService(),
                store: JobStore = JobStore(), workspace: TempWorkspace = TempWorkspace(),
                outputs: OutputStore = OutputStore(), governor: ProcessingGovernor = NoGovernor()) {
        self.library = library; self.imageCompressor = imageCompressor; self.videoService = videoService
        self.store = store; self.workspace = workspace; self.outputs = outputs; self.governor = governor
    }
}

/// 項目ごとに 取得→圧縮→検証→保存→保存後検証 を直列実行し、毎段階で永続化する。
/// 並列処理は行わない(速度より安定性・安全性を優先)。同時に実行できるジョブは1つ。
public actor JobRunner {
    private let d: JobRunnerDependencies
    private var pauseRequested = false
    private var active = false

    public init(_ dependencies: JobRunnerDependencies) { self.d = dependencies }

    /// 背景移行などで安全に停止する。残りは pending のまま再開可能(cancelledにはしない)。
    public func requestPause() { pauseRequested = true }

    public typealias Update = @Sendable (CompressionJob, JobProgress) -> Void

    /// 同一項目はジョブ内で1回だけ(重複IDは除去)。
    public static func makeJob(assets: [MediaAsset], settings: CompressionSettings) -> CompressionJob {
        var seen = Set<String>()
        let unique = assets.filter { seen.insert($0.localIdentifier).inserted }
        return CompressionJob(targetIDs: unique.map(\.localIdentifier), settings: settings,
                              results: unique.map { CompressionItemResult(originalID: $0.localIdentifier, kind: $0.kind,
                                                                          originalModificationDate: $0.modificationDate) })
    }

    /// ジョブを実行(再開も同じ入口)。呼び出し側Taskのキャンセルで中断する。
    /// すでに別のジョブが実行中なら何もせず入力をそのまま返す(重複処理防止)。
    public func run(job input: CompressionJob, assets: [MediaAsset], onUpdate: @escaping Update) async -> CompressionJob {
        guard !active else { return input }
        active = true; defer { active = false }
        var job = input
        job.status = .running
        pauseRequested = false
        let byID = Dictionary(uniqueKeysWithValues: assets.map { ($0.localIdentifier, $0) })
        await d.store.save(job)
        report(job, nil, nil, nil, onUpdate)

        var stopped = false
        for idx in job.results.indices where job.results[idx].state == .pending {
            if Task.isCancelled { break }
            if pauseRequested || stopped { break }
            guard let asset = byID[job.results[idx].originalID] else {
                job.results[idx].state = .skipped; job.results[idx].errorCode = .fetchFailed
                continue
            }
            // 温度・メモリの確認(危険なら待機、回復しなければ安全に中断)
            if let stop = await awaitClearance(&job, idx, onUpdate) {
                job.results[idx].errorCode = stop
                stopped = true
                await d.store.save(job)
                break
            }
            job.results[idx].errorCode = nil
            let stop = await process(&job, idx: idx, asset: asset, onUpdate: onUpdate)
            stopped = stop
            await d.store.save(job)
            report(job, nil, nil, nil, onUpdate)
        }

        if Task.isCancelled {
            for i in job.results.indices where job.results[i].state == .pending {
                job.results[i].state = .cancelled; job.results[i].errorCode = .cancelled
            }
            job.status = .cancelled
        } else if pauseRequested || stopped {
            job.status = .interrupted
        } else {
            job.status = .completed
        }
        job.finishedAt = Date()
        await d.store.save(job)
        d.workspace.removeJob(job.id)     // キャンセル・中断・完了いずれも一時ファイルを削除
        report(job, nil, nil, nil, onUpdate)
        return job
    }

    private func report(_ job: CompressionJob, _ idx: Int?, _ stage: ItemState?, _ waiting: String?, _ cb: Update) {
        let t = job.totals
        let done = job.results.filter { $0.state.isTerminal }.count
        cb(job, JobProgress(completed: done, total: job.results.count, currentIndex: idx,
                            currentAssetID: idx.map { job.results[$0].originalID }, stage: stage,
                            succeeded: t.succeeded, failed: t.failed, skipped: t.skipped, unreached: t.unreached,
                            waitingReason: waiting))
    }

    private func setStage(_ job: inout CompressionJob, _ idx: Int, _ s: ItemState, _ cb: Update) async {
        job.results[idx].state = s
        await d.store.save(job)
        report(job, idx, s, nil, cb)
    }

    /// - Returns: 中断すべき場合のエラーコード(nilなら続行)
    private func awaitClearance(_ job: inout CompressionJob, _ idx: Int, _ cb: Update) async -> ItemErrorCode? {
        var waited: TimeInterval = 0
        while true {
            switch d.governor.evaluate() {
            case .proceed: return nil
            case .stop: return .thermalStop
            case .wait(let reason):
                if waited >= d.governor.maxWait { return .thermalStop }
                report(job, idx, .pending, reason, cb)
                try? await Task.sleep(nanoseconds: UInt64(d.governor.pollInterval * 1_000_000_000))
                waited += d.governor.pollInterval
                if Task.isCancelled || pauseRequested { return nil }
            }
        }
    }

    // MARK: 1項目

    /// - Returns: ジョブ全体を安全停止すべきならtrue(権限喪失・空き容量不足)
    private func process(_ job: inout CompressionJob, idx: Int, asset: MediaAsset, onUpdate: @escaping Update) async -> Bool {
        let settings = job.settings
        job.results[idx].attempts += 1
        let dir: URL
        do { dir = try d.workspace.itemDirectory(job: job.id, index: idx) }
        catch { job.results[idx].state = .failed; job.results[idx].errorCode = .insufficientStorage; return true }
        defer { try? FileManager.default.removeItem(at: dir) }

        do {
            guard asset.isProcessable else { throw PipelineError.unsupported(asset.exclusionReason) }
            guard d.library.authorization.canRead else { throw PipelineError.permission }

            // 重複処理の防止: 処理済みの原本、および過去の出力コピー自体は処理しない
            if settings.skipAlreadyProcessed, settings.saveToLibrary, await isAlreadyProcessed(asset) {
                job.results[idx].state = .skipped; job.results[idx].errorCode = .alreadyProcessed
                return false
            }

            let need = TempWorkspace.requiredBytes(originalBytes: asset.byteSize, kind: asset.kind)
            let free = d.workspace.availableBytes()
            if free < need { throw PipelineError.insufficientStorage(required: need, available: free) }

            await setStage(&job, idx, .fetching, onUpdate)
            let exported = try await fetchOriginal(asset, dir, allowNetwork: settings.allowICloudDownload)
            job.results[idx].originalBytes = exported.bytes
            try Task.checkCancellation()

            switch asset.kind {
            case .photo: try await processPhoto(&job, idx, asset, exported, dir, onUpdate)
            case .video: try await processVideo(&job, idx, asset, exported, dir, onUpdate)
            }
            return false
        } catch let e as PipelineError {
            return apply(error: e, to: &job.results[idx])
        } catch is CancellationError {
            job.results[idx].state = .cancelled; job.results[idx].errorCode = .cancelled
            return false
        } catch {
            job.results[idx].state = .failed; job.results[idx].errorCode = .unknown
            return false
        }
    }

    private func isAlreadyProcessed(_ asset: MediaAsset) async -> Bool {
        if await d.store.isOutputAsset(asset.localIdentifier) { return true }
        if let copy = await d.store.savedCopy(of: asset.localIdentifier, modified: asset.modificationDate) {
            return await d.library.savedAssetInfo(id: copy).exists   // コピーが残っている場合のみ
        }
        return false
    }

    /// iCloud原本の取得。通信エラーは1度だけ再試行し、許可がない場合は取得しない。
    private func fetchOriginal(_ asset: MediaAsset, _ dir: URL, allowNetwork: Bool) async throws -> ExportedFile {
        do { return try await d.library.exportOriginal(id: asset.localIdentifier, to: dir, allowNetwork: allowNetwork) }
        catch PipelineError.network where allowNetwork {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return try await d.library.exportOriginal(id: asset.localIdentifier, to: dir, allowNetwork: allowNetwork)
        }
    }

    private func apply(error e: PipelineError, to r: inout CompressionItemResult) -> Bool {
        r.errorCode = e.code
        switch e {
        case .cancelled: r.state = .cancelled
        case .unsupported, .iCloudDownloadNotAllowed: r.state = .skipped
        case .permission, .insufficientStorage:
            r.state = .pending; r.errorCode = e.code   // 未処理のまま安全停止(再開可能)
            return true
        default: r.state = .failed
        }
        return false
    }

    // MARK: 写真

    private func processPhoto(_ job: inout CompressionJob, _ idx: Int, _ asset: MediaAsset, _ exported: ExportedFile,
                              _ dir: URL, _ cb: Update) async throws {
        let s = job.settings
        var ps = s.photo
        let decision = PhotoPolicy.decide(asset: asset, originalBytes: exported.bytes, settings: ps)
        let outType: PhotoPolicy.PhotoOutputType
        switch decision {
        case .exclude(let k): throw PipelineError.unsupported(k)
        case .skipAlreadySmall:
            job.results[idx].state = .skipped; job.results[idx].errorCode = .alreadySmallEnough; return
        case .skipNoConversion:
            job.results[idx].state = .skipped; job.results[idx].errorCode = .noConversionNeeded; return
        case .process(let t, _): outType = t
        }
        // 削減率モードはこの原本の実測サイズから目標を確定する
        if let t = PhotoPolicy.targetBytes(settings: ps, originalBytes: exported.bytes) { ps.targetBytes = t }

        await setStage(&job, idx, .encoding, cb)
        let out = dir.appendingPathComponent("output").appendingPathExtension(outType == .heic ? "heic" : "jpg")
        let meta = exported.metadata
        let overrides = MetadataOverrides(creationDate: s.keepCreationDate ? meta.creationDate : nil,
                                          location: s.keepLocation ? meta.coordinate : nil,
                                          altitude: s.keepLocation ? meta.altitude : nil)
        let req = ImageEncodeRequest(input: exported.url, output: out, outputType: outType, settings: ps,
                                     keepDate: s.keepCreationDate, keepLocation: s.keepLocation, overrides: overrides)
        let compressor = d.imageCompressor
        let outcome: ImageEncodeOutcome
        do { outcome = try await Offload.run { try compressor.encode(req) } }
        catch let e as PipelineError { throw e }
        catch { throw PipelineError.encode("encode") }
        try Task.checkCancellation()

        guard case .encoded(let enc) = outcome else {
            if case .unreachable(let smallest) = outcome { job.results[idx].outputBytes = smallest }
            job.results[idx].state = .targetUnreachable; job.results[idx].errorCode = .targetUnreachable
            return
        }
        job.results[idx].outputBytes = enc.bytes
        job.results[idx].appliedDescription = (outType == .heic ? "HEIC " : "JPEG ") + enc.description

        if !PhotoPolicy.shouldSave(outputBytes: enc.bytes, originalBytes: exported.bytes, mode: ps.mode) {
            job.results[idx].state = .skipped; job.results[idx].errorCode = .notSmaller
            return
        }
        if ps.mode == .convertOnly && enc.bytes >= exported.bytes {
            job.results[idx].appliedDescription! += " ⚠︎サイズ増加"
        }

        // 検証(ファイル内メタデータ)
        await setStage(&job, idx, .validating, cb)
        let enforce = ps.mode.searchesForSize
        var v = ImageVerifier.verify(output: out, expectedType: PhotoPolicy.outputUTType(outType),
                                     limit: ps.targetBytes, enforceLimit: enforce,
                                     expectedWidthHeight: (enc.width, enc.height))
        var rep = PreservationReport()
        rep.hdrDropped = enc.hdrDropped
        let srcMD = ImageMetadata.read(url: exported.url), outMD = ImageMetadata.read(url: out)
        if let md = outMD {
            (v.dateOK, v.locationOK) = Self.fileLevelChecks(settings: s, meta: meta,
                                                            fileDate: md.exifDate, lat: md.latitude, lon: md.longitude)
        }
        ImageMetadata.fileLevelPreservation(source: srcMD, output: outMD, keepDate: s.keepCreationDate,
                                            keepLocation: s.keepLocation, overrides: overrides, into: &rep)
        job.results[idx].verification = v
        job.results[idx].preservation = rep
        guard v.decodable, v.orientationOK, v.sizeWithinLimit else { throw PipelineError.validation("output invalid") }
        try Task.checkCancellation()

        let ext = outType == .heic ? "heic" : "jpg"
        try await finish(&job, idx, asset, meta, out, ext: ext, kind: .photo, dir: dir, cb) { saved in
            var vv = ImageVerifier.verify(output: saved, expectedType: PhotoPolicy.outputUTType(outType),
                                          limit: ps.targetBytes, enforceLimit: enforce)
            vv.orientationOK = true
            return vv.decodable && vv.sizeWithinLimit
        }
    }

    // MARK: 動画

    private func processVideo(_ job: inout CompressionJob, _ idx: Int, _ asset: MediaAsset, _ exported: ExportedFile,
                              _ dir: URL, _ cb: Update) async throws {
        let s = job.settings, vs = s.video
        var (info, special) = try await VideoInspector.inspect(url: exported.url)
        info.bytes = exported.bytes
        if let special { throw PipelineError.unsupported(special) }   // HDR動画は安全な変換が確認できるまで対象外
        if case .targetSize(let t) = vs.mode, exported.bytes <= t {
            job.results[idx].state = .skipped; job.results[idx].errorCode = .alreadySmallEnough; return
        }
        if vs.mode == .convertOnly, (asset.container ?? "") == vs.container.rawValue {
            job.results[idx].state = .skipped; job.results[idx].errorCode = .noConversionNeeded; return
        }
        await setStage(&job, idx, .encoding, cb)
        let ext = vs.container == .mov ? "mov" : "mp4"
        let out = dir.appendingPathComponent("output").appendingPathExtension(ext)
        let meta = exported.metadata
        let vmeta = VideoMetadataOverrides(
            creationDate: s.keepCreationDate ? meta.creationDate : nil,
            latitude: s.keepLocation ? meta.latitude : nil, longitude: s.keepLocation ? meta.longitude : nil,
            altitude: s.keepLocation ? meta.altitude : nil)
        let outcome = try await d.videoService.compress(input: exported.url, output: out, source: info,
                                                        settings: vs, metadata: vmeta)
        job.results[idx].attempts = outcome.attempts
        job.results[idx].outputBytes = outcome.bytes > 0 ? outcome.bytes : nil
        switch outcome.kind {
        case .unreachable:
            job.results[idx].state = .targetUnreachable; job.results[idx].errorCode = .targetUnreachable; return
        case .notSmaller:
            job.results[idx].state = .skipped; job.results[idx].errorCode = .notSmaller; return
        case .encoded: break
        }
        job.results[idx].appliedDescription = outcome.description
        if vs.mode != .convertOnly, outcome.bytes >= exported.bytes {
            job.results[idx].state = .skipped; job.results[idx].errorCode = .notSmaller; return
        }

        await setStage(&job, idx, .validating, cb)
        var v = outcome.verification ?? VerificationResult()
        let fm = await VideoMetadataReader.read(url: out)
        (v.dateOK, v.locationOK) = Self.fileLevelChecks(settings: s, meta: meta, fileDate: fm.date, lat: fm.latitude, lon: fm.longitude)
        var rep = PreservationReport()
        rep.fileDate = Self.preservation(keep: s.keepCreationDate, present: meta.creationDate != nil, ok: v.dateOK, fileHas: fm.date != nil)
        rep.fileLocation = Self.preservation(keep: s.keepLocation, present: meta.latitude != nil, ok: v.locationOK, fileHas: fm.latitude != nil)
        job.results[idx].verification = v
        job.results[idx].preservation = rep
        guard v.decodable, v.orientationOK, v.sizeWithinLimit, v.durationOK == true, v.audioOK == true else {
            throw PipelineError.validation("video invalid")
        }
        try Task.checkCancellation()
        let params = outcome.params
        let limit = VideoPlanner.targetBytes(mode: vs.mode, source: info)
        let expectAudio = info.hasAudio && vs.keepAudio
        try await finish(&job, idx, asset, meta, out, ext: ext, kind: .video, dir: dir, cb) { saved in
            let sv = await VideoVerifier.verify(output: saved, source: info, params: params, limit: limit, expectAudio: expectAudio)
            return sv.decodable && sv.sizeWithinLimit && sv.durationOK == true && sv.audioOK == true
        }
    }

    // MARK: 保存・保存後検証

    static func preservation(keep: Bool, present: Bool, ok: Bool?, fileHas: Bool) -> Preservation {
        if !keep { return fileHas ? .lost : .removedByUser }
        if !present { return fileHas ? .lost : .notPresent }
        guard let ok else { return .unverified }
        return ok ? .kept : .lost
    }

    /// 保持OFFの場合は「除去されていること」を検証する。保持ONで原本に情報がなければ検証対象外(nil)。
    static func fileLevelChecks(settings s: CompressionSettings, meta: OriginalAssetMetadata, fileDate: Date?,
                                lat: Double?, lon: Double?) -> (Bool?, Bool?) {
        var dateOK: Bool?, locOK: Bool?
        if s.keepCreationDate { if meta.creationDate != nil { dateOK = MetadataCompare.sameDate(fileDate, meta.creationDate) } }
        else { dateOK = fileDate == nil }
        if s.keepLocation { if meta.latitude != nil { locOK = MetadataCompare.sameLocation(lat, lon, meta.latitude, meta.longitude) } }
        else { locOK = (lat == nil && lon == nil) }
        return (dateOK, locOK)
    }

    /// 検証済みの出力を、(a)ライブラリへ保存して保存後検証、または(b)共有用に保持する。
    private func finish(_ job: inout CompressionJob, _ idx: Int, _ asset: MediaAsset, _ meta: OriginalAssetMetadata,
                        _ file: URL, ext: String, kind: MediaKind, dir: URL, _ cb: Update,
                        savedFileCheck: (URL) async -> Bool) async throws {
        let s = job.settings
        if !s.saveToLibrary {
            // 共有のみ: ライブラリは変更しない。原本削除の対象にもならない。
            let rel = try d.outputs.keep(file, job: job.id, index: idx, ext: ext)
            job.results[idx].outputFile = rel
            job.results[idx].state = .succeeded
            job.results[idx].deletion = .ineligible
            return
        }
        try await saveAndVerify(&job, idx, asset, meta, file, kind: kind, dir: dir, cb, savedFileCheck: savedFileCheck)
    }

    private func saveAndVerify(_ job: inout CompressionJob, _ idx: Int, _ asset: MediaAsset, _ meta: OriginalAssetMetadata,
                               _ file: URL, kind: MediaKind, dir: URL, _ cb: Update,
                               savedFileCheck: (URL) async -> Bool) async throws {
        let s = job.settings
        await setStage(&job, idx, .saving, cb)
        let req = SaveRequest(fileURL: file, kind: kind,
                              creationDate: s.keepCreationDate ? meta.creationDate : nil,
                              latitude: s.keepLocation ? meta.latitude : nil,
                              longitude: s.keepLocation ? meta.longitude : nil,
                              altitude: s.keepLocation ? meta.altitude : nil,
                              isFavorite: meta.isFavorite)
        let newID: String
        do { newID = try await d.library.save(req) }
        catch let e as PipelineError { throw e }
        catch { throw PipelineError.save("save") }
        job.results[idx].newID = newID
        job.results[idx].state = .savedUnverified
        await d.store.save(job)

        var rep = job.results[idx].preservation ?? PreservationReport()
        if meta.userAlbumIDs.isEmpty { rep.albums = .notPresent }
        else {
            let ok = await d.library.addToAlbums(newID: newID, albumIDs: meta.userAlbumIDs)
            rep.albums = ok ? .kept : .lost
            if !ok { job.results[idx].appliedDescription = (job.results[idx].appliedDescription ?? "") + " ⚠︎アルバム追加失敗" }
        }

        // 保存後: PHAsset側のメタデータと実ファイルを再検証(ファイル内メタデータとは区別)
        var v = job.results[idx].verification ?? VerificationResult()
        let info = await d.library.savedAssetInfo(id: newID)
        var assetDateOK: Bool?, assetLocOK: Bool?
        if s.keepCreationDate, meta.creationDate != nil { assetDateOK = MetadataCompare.sameDate(info.creationDate, meta.creationDate) }
        if s.keepLocation, meta.latitude != nil { assetLocOK = MetadataCompare.sameLocation(info.latitude, info.longitude, meta.latitude, meta.longitude) }
        if !s.keepLocation { assetLocOK = (info.latitude == nil) }
        func both(_ a: Bool?, _ b: Bool?) -> Bool? { (a == nil && b == nil) ? nil : ((a ?? true) && (b ?? true)) }
        v.dateOK = both(v.dateOK, assetDateOK)
        v.locationOK = both(v.locationOK, assetLocOK)
        rep.assetDate = Self.preservation(keep: s.keepCreationDate, present: meta.creationDate != nil, ok: assetDateOK, fileHas: false)
        rep.assetLocation = Self.preservation(keep: s.keepLocation, present: meta.latitude != nil, ok: assetLocOK, fileHas: !s.keepLocation && info.latitude != nil)
        if !s.keepLocation && info.latitude != nil { rep.assetLocation = .lost }
        rep.favorite = meta.isFavorite ? (info.isFavorite ? .kept : .lost) : .notPresent

        var fileOK = false
        if info.exists, let saved = try? await d.library.exportSaved(id: newID, to: dir) {
            fileOK = await savedFileCheck(saved.url)
            try? FileManager.default.removeItem(at: saved.url)
        }
        v.postSaveVerified = info.exists && fileOK
        job.results[idx].verification = v
        job.results[idx].preservation = rep
        if v.passesForDeletion { job.results[idx].state = .succeeded }
        else {
            job.results[idx].state = .savedUnverified   // 「保存済み・未検証」として区別。原本削除対象外
            if v.dateOK == false || v.locationOK == false { job.results[idx].errorCode = .metadataMismatch }
        }
    }
}

enum Offload {
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                // 1項目ごとに自動解放プールを回し、デコード済み画像のメモリを即時解放する
                autoreleasepool {
                    do { cont.resume(returning: try work()) } catch { cont.resume(throwing: error) }
                }
            }
        }
    }
}

extension PhotoPolicy {
    public static func outputUTType(_ t: PhotoOutputType) -> UTType { t == .heic ? .heic : .jpeg }
}

/// 原本削除(仕様8章)。保存と削除は別トランザクション。ユーザーの明示許可(confirmed)が必須。
public struct OriginalDeletionService: Sendable {
    let library: PhotoLibraryProviding
    let store: JobStore
    public init(library: PhotoLibraryProviding, store: JobStore) { self.library = library; self.store = store }

    /// 削除可能な項目ID(保存・検証済みかつ原本に変更がない)。
    public func eligibleIDs(in job: CompressionJob) async -> [String] {
        var out: [String] = []
        for r in job.results {
            let cur = await library.currentModificationDate(id: r.originalID)
            if DeletionPolicy.isEligible(r, currentModificationDate: cur) { out.append(r.originalID) }
        }
        return out
    }

    /// - Parameter confirmed: ユーザーが削除を明示的に許可した場合のみtrue。falseなら何も行わない。
    /// 写真アプリ側の確認/拒否を尊重し、保存コピーには触れない。
    @discardableResult
    public func deleteOriginals(job input: CompressionJob, confirmed: Bool) async -> CompressionJob {
        guard confirmed else { return input }
        var job = input
        let ids = await eligibleIDs(in: job)
        guard !ids.isEmpty else { return job }
        for i in job.results.indices where ids.contains(job.results[i].originalID) { job.results[i].deletion = .requested }
        await store.save(job)
        let outcome = await library.deleteAssets(ids: ids)
        for i in job.results.indices where ids.contains(job.results[i].originalID) {
            switch outcome {
            case .deleted: job.results[i].deletion = .deleted
            case .denied: job.results[i].deletion = .denied
            case .failed: job.results[i].deletion = .failed
            }
        }
        for i in job.results.indices where !ids.contains(job.results[i].originalID) && job.results[i].deletion == .notRequested {
            job.results[i].deletion = .ineligible
        }
        await store.save(job)
        return job
    }
}
