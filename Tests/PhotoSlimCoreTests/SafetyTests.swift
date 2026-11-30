import Testing
import Foundation
@testable import PhotoSlimCore

/// 判定結果を順に返すガバナー(温度・メモリ状況の模擬)。
final class ScriptedGovernor: ProcessingGovernor, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [GovernorDecision]
    private let last: GovernorDecision
    private(set) var evaluations = 0
    var pollInterval: TimeInterval { 0.01 }
    var maxWait: TimeInterval { 0.05 }
    init(_ script: [GovernorDecision], then last: GovernorDecision = .proceed) { self.script = script; self.last = last }
    func evaluate() -> GovernorDecision {
        lock.lock(); defer { lock.unlock() }
        evaluations += 1
        return script.isEmpty ? last : script.removeFirst()
    }
}

@Suite("安全性: 温度・重複・共有のみ・原本削除・再開")
struct SafetyTests {
    func settings(target: Int64 = 1_000_000) -> CompressionSettings {
        CompressionSettings(photo: PhotoSettings(mode: .targetSize, outputFormat: .keepOriginal, targetBytes: target))
    }
    func isEligible(_ r: CompressionItemResult, _ d: Date) -> Bool { DeletionPolicy.isEligible(r, currentModificationDate: d) }

    // MARK: 温度・メモリ

    @Test func seriousThermalWaitsThenProceeds() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        fx.governor = ScriptedGovernor([.wait(reason: "thermal.serious"), .wait(reason: "thermal.serious")])   // maxWait(0.05s)内に回復
        let (runner, _) = fx.runner()
        let seen = Box<[String]>([])
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, p in
            if let w = p.waitingReason { seen.mutate { $0.append(w) } }
        }
        #expect(job.results[0].state == .succeeded)
        #expect(seen.value.contains("thermal.serious"))       // 待機中であることがUIへ通知される
    }

    @Test func criticalThermalStopsSafelyAndResumes() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1"); try fx.addPhoto("p2")
        fx.governor = ScriptedGovernor([.proceed, .stop(reason: "thermal.critical")])    // 1件目の後に危険な温度
        let (runner, store) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(job.status == .interrupted)
        #expect(job.results[0].state == .succeeded)
        #expect(job.results[1].state == .pending && job.results[1].errorCode == .thermalStop)   // 未処理のまま
        #expect(fx.lib.saved.count == 1 && fx.lib.deleted.isEmpty)
        #expect(await store.job(job.id)?.status == .interrupted)
        // 冷めたら再開: 完了済みは再処理されない
        fx.governor = NoGovernor()
        let (runner2, _) = fx.runner(store: store)
        let done = await runner2.run(job: job, assets: fx.assets) { _, _ in }
        #expect(done.status == .completed && done.results.allSatisfy { $0.state == .succeeded })
        #expect(fx.lib.saved.count == 2)         // 重複保存なし
    }

    @Test func waitingBeyondLimitStops() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        fx.governor = ScriptedGovernor([], then: .wait(reason: "memory.warning"))       // 回復しない
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(job.status == .interrupted && job.results[0].state == .pending)
        #expect(fx.lib.exportCalls == 0)
    }

    // MARK: ストレージ

    @Test func insufficientStorageStopsBeforeFetching() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1"); try fx.addPhoto("p2")
        fx.availableBytes = 1_000                  // ほぼ空き無し
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(job.status == .interrupted)
        #expect(job.results[0].state == .pending && job.results[0].errorCode == .insufficientStorage)
        #expect(fx.lib.exportCalls == 0 && fx.lib.saved.isEmpty && fx.lib.deleted.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent("ws/\(job.id.uuidString)").path))
    }

    // MARK: 重複処理防止

    @Test func sameItemNotProcessedTwiceAcrossJobs() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let (runner, _) = fx.runner()
        let j1 = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(j1.results[0].state == .succeeded)
        let j2 = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(j2.results[0].state == .skipped && j2.results[0].errorCode == .alreadyProcessed)
        #expect(fx.lib.saved.count == 1)
        // 出力コピー自体も再処理しない
        let newID = j1.results[0].newID!
        let copy = MediaAsset(localIdentifier: newID, kind: .photo, photoFormat: .jpeg, modificationDate: fx.when)
        fx.lib.items[newID] = fx.lib.items["p1"]
        let j3 = await runner.run(job: JobRunner.makeJob(assets: [copy], settings: settings()), assets: [copy]) { _, _ in }
        #expect(j3.results[0].errorCode == .alreadyProcessed)
        // 明示的に無効化すれば再処理できる
        var s = settings(); s.skipAlreadyProcessed = false
        let j4 = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        #expect(j4.results[0].state == .succeeded && fx.lib.saved.count == 2)
    }

    @Test func duplicateIDsInSelectionAreDeduplicated() throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let job = JobRunner.makeJob(assets: fx.assets + fx.assets, settings: settings())
        #expect(job.results.count == 1 && job.targetIDs == ["p1"])
    }

    @Test func concurrentRunsAreRejected() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1"); fx.lib.items["p1"]!.exportDelay = 300_000_000
        let (runner, _) = fx.runner()
        let a = JobRunner.makeJob(assets: fx.assets, settings: settings()), b = JobRunner.makeJob(assets: fx.assets, settings: settings())
        async let first = runner.run(job: a, assets: fx.assets) { _, _ in }
        try await Task.sleep(nanoseconds: 100_000_000)
        let second = await runner.run(job: b, assets: fx.assets) { _, _ in }
        #expect(second.results[0].state == .pending)           // 2つ目は何もしない
        _ = await first
        #expect(fx.lib.saved.count == 1)
    }

    // MARK: 共有のみ(ライブラリを変更しない)

    @Test func shareOnlyKeepsFileAndNeverTouchesLibrary() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        var s = settings(); s.saveToLibrary = false
        let (runner, store) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        let r = job.results[0]
        #expect(r.state == .succeeded && r.newID == nil && r.deletion == .ineligible)
        let rel = try #require(r.outputFile)
        let url = fx.outputs.url(for: rel)
        #expect(fx.outputs.exists(rel) && TestSupport.fileSize(url) == r.outputBytes)
        #expect(fx.lib.saved.isEmpty && fx.lib.deleted.isEmpty)
        #expect(ImageVerifier.verify(output: url, expectedType: .jpeg, limit: 1_000_000, enforceLimit: true).decodable)
        // 共有のみでは原本を削除できない
        let svc = OriginalDeletionService(library: fx.lib, store: store)
        #expect(await svc.eligibleIDs(in: job).isEmpty)
        _ = await svc.deleteOriginals(job: job, confirmed: true)
        #expect(fx.lib.deleted.isEmpty)
        // 比較用の情報も読める
        let info = await MediaFileInfo.read(url: url, kind: .photo)
        #expect(info?.formatName == "JPEG")
        fx.outputs.removeJob(job.id); #expect(!fx.outputs.exists(rel))
    }

    // MARK: 原本削除の安全性(7条件)

    func verified() -> VerificationResult { VerificationResult(sizeWithinLimit: true, decodable: true, orientationOK: true, postSaveVerified: true) }

    @Test func deletionRequiresEveryCondition() {
        let d = Date()
        let ok = CompressionItemResult(originalID: "a", kind: .photo, newID: "n", state: .succeeded, verification: verified(), originalModificationDate: d)
        #expect(isEligible(ok, d))                                            // 全条件を満たす場合のみ
        var r = ok; r.state = .failed; #expect(!isEligible(r, d))             // 1. 圧縮が正常完了
        r = ok; r.verification!.sizeWithinLimit = false; #expect(!isEligible(r, d))   // 2. 指定容量
        r = ok; r.verification!.decodable = false; #expect(!isEligible(r, d))         // 3. 読み込み可能
        r = ok; r.verification!.orientationOK = false; #expect(!isEligible(r, d))
        r = ok; r.newID = nil; #expect(!isEligible(r, d))                     // 4. ライブラリ保存の確認
        r = ok; r.verification!.postSaveVerified = false; #expect(!isEligible(r, d))
        r = ok; r.verification!.dateOK = false; #expect(!isEligible(r, d))    // 5. 必須メタデータ
        r = ok; r.verification!.locationOK = false; #expect(!isEligible(r, d))
        #expect(!isEligible(ok, d.addingTimeInterval(1)))                     // 6. 元ファイルに変更なし
        r = ok; r.deletion = .deleted; #expect(!isEligible(r, d))             // 二重削除しない
    }

    @Test func deletionNeedsExplicitUserConfirmation() async throws {   // 7. ユーザーの明示許可
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let (runner, store) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        let svc = OriginalDeletionService(library: fx.lib, store: store)
        #expect(await svc.eligibleIDs(in: job) == ["p1"])
        let unconfirmed = await svc.deleteOriginals(job: job, confirmed: false)
        #expect(fx.lib.deleted.isEmpty && unconfirmed.results[0].deletion == .notRequested)
        // 処理の完了・中断・再起動のいずれでも自動削除は起きない(削除はconfirmed:trueの明示呼び出しのみ)
        #expect(fx.lib.deleted.isEmpty)
    }

    @Test func nothingIsEverDeletedWhenInterruptedOrCancelled() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        for i in 1...3 { try fx.addPhoto("p\(i)", w: 1600, h: 1200) }
        let (runner, store) = fx.runner()
        let assets = fx.assets
        fx.lib.onExport = { id in if id == "p2" { Task { await runner.requestPause() } } }   // 処理中にアプリが背景へ
        let job = await runner.run(job: JobRunner.makeJob(assets: assets, settings: settings(target: 400_000)), assets: assets) { _, _ in }
        #expect(job.status == .interrupted)
        #expect(fx.lib.deleted.isEmpty)                                               // 原本は失われない
        for id in ["p1", "p2", "p3"] { #expect(fx.lib.items[id] != nil) }
        // 永続化された途中状態でも未完了項目は削除対象外
        let persisted = try #require(await store.job(job.id))
        let pendingIDs = persisted.results.filter { $0.state == .pending }.map(\.originalID)
        let eligible = await OriginalDeletionService(library: fx.lib, store: store).eligibleIDs(in: persisted)
        #expect(Set(eligible).isDisjoint(with: pendingIDs))
    }

    @Test func resumeAfterPauseDoesNotDuplicate() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        for i in 1...3 { try fx.addPhoto("p\(i)", w: 1600, h: 1200) }
        let (runner, store) = fx.runner()
        let assets = fx.assets
        fx.lib.onExport = { id in if id == "p2" { Task { await runner.requestPause() } } }
        let paused = await runner.run(job: JobRunner.makeJob(assets: assets, settings: settings(target: 400_000)), assets: assets) { _, _ in }
        let savedBefore = fx.lib.saved.count
        #expect(paused.status == .interrupted && savedBefore >= 1 && savedBefore < 3)
        fx.lib.onExport = nil
        let (runner2, _) = fx.runner(store: store)
        let done = await runner2.run(job: paused, assets: assets) { _, _ in }
        #expect(done.status == .completed && done.results.allSatisfy { $0.state == .succeeded })
        #expect(fx.lib.saved.count == 3)                       // 完了済みを再保存していない
        #expect(Set(done.results.compactMap(\.newID)).count == 3)
    }

    // MARK: 保持レポート(PhotoKit側/ファイル側)

    @Test func preservationReportThroughRunner() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1", albums: ["albumA"], offset: "+09:00", camera: true)
        try fx.addPhoto("p2", gps: false)
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings(target: 700_000)), assets: fx.assets) { _, _ in }
        let a = try #require(job.results[0].preservation), b = try #require(job.results[1].preservation)
        #expect(job.results[0].state == .succeeded)
        #expect(a.fileDate == .kept && a.assetDate == .kept && a.fileLocation == .kept && a.assetLocation == .kept)
        #expect(a.altitude == .kept && a.timeZone == .kept && a.cameraInfo == .kept)
        #expect(a.favorite == .kept && a.albums == .kept)
        #expect(b.fileLocation == .notPresent && b.assetLocation == .notPresent && b.albums == .notPresent)   // 無い情報は付与しない
        let req = fx.lib.saved[job.results[1].newID!]!.1
        #expect(req.latitude == nil && req.longitude == nil)
    }

    @Test func lostFavoriteAndAlbumAreReported() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1", albums: ["albumA"])
        fx.lib.dropFavorite = true; fx.lib.albumAddSucceeds = false
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        let rep = try #require(job.results[0].preservation)
        #expect(rep.favorite == .lost && rep.albums == .lost)                       // 失敗を通知
        #expect(job.results[0].appliedDescription?.contains("アルバム") == true)
    }

    @Test func removedByUserIsReportedAndVerified() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        var s = settings(); s.keepLocation = false; s.keepCreationDate = false
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        let rep = try #require(job.results[0].preservation)
        #expect(rep.fileLocation == .removedByUser && rep.fileDate == .removedByUser && rep.assetLocation == .removedByUser)
    }

    // MARK: モード(ランナー経由)

    @Test func photoModesThroughRunner() async throws {
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let (runner, _) = fx.runner()
        // 形式のみ変換(同形式) → 不要としてスキップ
        var s = CompressionSettings(photo: PhotoSettings(mode: .convertOnly, outputFormat: .jpeg))
        var j = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        #expect(j.results[0].state == .skipped && j.results[0].errorCode == .noConversionNeeded)
        // 削減率50%
        s = CompressionSettings(photo: PhotoSettings(mode: .reduction, outputFormat: .keepOriginal, reductionPercent: 50))
        j = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        #expect(j.results[0].state == .succeeded && j.results[0].outputBytes! <= j.results[0].originalBytes! / 2)
        // 画質優先の自動(処理済みスキップを外して再実行)
        s = CompressionSettings(photo: PhotoSettings(mode: .autoQuality, outputFormat: .keepOriginal), skipAlreadyProcessed: false)
        j = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        #expect(j.results[0].state == .succeeded && j.results[0].outputBytes! < j.results[0].originalBytes!)
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.lock(); defer { lock.unlock() }; return v }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&v); lock.unlock() }
}
