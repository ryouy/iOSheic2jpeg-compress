import Testing
import Foundation
@testable import PhotoSlimCore

@Suite("ジョブ実行・保存・原本削除")
struct RunnerTests {
    func settings(target: Int64 = 1_000_000) -> CompressionSettings {
        CompressionSettings(photo: PhotoSettings(mode: .compressOnly, outputFormat: .keepOriginal, targetBytes: target))
    }

    @Test func photoSucceedsAndOriginalIsKept() async throws {   // T01/T04/F07
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        let r = job.results[0]
        #expect(job.status == .completed)
        #expect(r.state == .succeeded, "state=\(r.state) err=\(String(describing: r.errorCode))")
        #expect(r.outputBytes! <= 1_000_000 && r.outputBytes! < r.originalBytes!)
        #expect(r.verification?.postSaveVerified == true)
        #expect(fx.lib.deleted.isEmpty)           // 原本は既定で残る
        #expect(fx.lib.saved.count == 1)
        let req = fx.lib.saved[r.newID!]!.1
        #expect(req.creationDate == fx.when && req.latitude == 35.6812 && req.isFavorite)
    }

    @Test func alreadySmallIsSkippedWithoutSaving() async throws {   // T02
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1", w: 400, h: 300)
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(job.results[0].state == .skipped && job.results[0].errorCode == .alreadySmallEnough)
        #expect(fx.lib.saved.isEmpty)
    }

    @Test func unreachableIsNotSavedNorDeletable() async throws {   // T10
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let (runner, store) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings(target: 1_500)), assets: fx.assets) { _, _ in }
        #expect(job.results[0].state == .targetUnreachable)
        #expect(fx.lib.saved.isEmpty)
        let after = await OriginalDeletionService(library: fx.lib, store: store).deleteOriginals(job: job, confirmed: true)
        #expect(fx.lib.deleted.isEmpty && after.results[0].deletion != .deleted)
    }

    @Test func specialAssetsAreExcluded() async throws {   // T11
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("live", special: [.livePhoto]); try fx.addPhoto("raw", format: .raw, special: [.raw])
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(job.results.allSatisfy { $0.state == .skipped && $0.errorCode == .specialAsset })
        #expect(fx.lib.exportCalls == 0 && fx.lib.saved.isEmpty)
    }

    @Test func iCloudOnlyNotFetchedWithoutPermission() async throws {   // T13
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("cloud", iCloud: true)
        let (runner, _) = fx.runner()
        var s = settings(); s.allowICloudDownload = false
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        #expect(job.results[0].state == .skipped && job.results[0].errorCode == .iCloudNotAllowed)
        #expect(fx.lib.saved.isEmpty && fx.lib.deleted.isEmpty)
        // 許可すれば取得・処理される
        s.allowICloudDownload = true
        let job2 = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        #expect(job2.results[0].state == .succeeded)
    }

    @Test func saveFailureKeepsOriginal() async throws {   // T14
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1"); fx.lib.failSave = true
        let (runner, store) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(job.results[0].state == .failed && job.results[0].errorCode == .saveFailed && job.results[0].newID == nil)
        _ = await OriginalDeletionService(library: fx.lib, store: store).deleteOriginals(job: job, confirmed: true)
        #expect(fx.lib.deleted.isEmpty)
    }

    @Test func deletionDeniedKeepsSavedCopy() async throws {   // T14
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let (runner, store) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        fx.lib.deleteOutcome = .denied
        let svc = OriginalDeletionService(library: fx.lib, store: store)
        #expect(await svc.eligibleIDs(in: job) == ["p1"])
        let after = await svc.deleteOriginals(job: job, confirmed: true)
        #expect(after.results[0].deletion == .denied)
        #expect(after.results[0].state == .succeeded && fx.lib.saved.count == 1)   // 保存コピーは維持
        // 承認されれば削除される
        fx.lib.deleteOutcome = .deleted
        let done = await svc.deleteOriginals(job: after, confirmed: true)
        #expect(done.results[0].deletion == .deleted && fx.lib.deleted == ["p1"])
    }

    @Test func metadataMismatchBlocksDeletion() async throws {   // 7章: 検証できない場合は削除対象外
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1"); fx.lib.dropSavedMetadata = true
        let (runner, store) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(job.results[0].state == .savedUnverified && job.results[0].errorCode == .metadataMismatch)
        #expect(await OriginalDeletionService(library: fx.lib, store: store).eligibleIDs(in: job).isEmpty)
    }

    @Test func modifiedOriginalIsNotDeleted() async throws {   // T20
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let (runner, store) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        fx.lib.items["p1"]!.meta.modificationDate = fx.when.addingTimeInterval(60)   // ジョブ後に編集された
        let svc = OriginalDeletionService(library: fx.lib, store: store)
        #expect(await svc.eligibleIDs(in: job).isEmpty)
        _ = await svc.deleteOriginals(job: job, confirmed: true)
        #expect(fx.lib.deleted.isEmpty)
    }

    @Test func mixedBatchAppliesPerKindSettingsAndTotals() async throws {   // T16
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1"); try await fx.addVideo("v1", seconds: 3)
        var s = settings(); s.video = VideoSettings(mode: .reduction(percent: 50))
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: s), assets: fx.assets) { _, _ in }
        let p = job.results[0], v = job.results[1]
        #expect(p.state == .succeeded, "photo \(p.state) \(String(describing: p.errorCode))")
        #expect(v.state == .succeeded, "video \(v.state) \(String(describing: v.errorCode)) \(String(describing: v.verification))")
        #expect(v.outputBytes! <= v.originalBytes! / 2)
        let t = job.totals
        #expect(t.succeeded == 2)
        #expect(t.originalBytes == p.originalBytes! + v.originalBytes!)
        #expect(t.outputBytes == p.outputBytes! + v.outputBytes!)
    }

    @Test func cancelStopsRemainingAndKeepsCompleted() async throws {   // T15
        var fx = Fixture(); defer { fx.cleanup() }
        for i in 1...4 { try fx.addPhoto("p\(i)", w: 1600, h: 1200) }
        let (runner, store) = fx.runner()
        let assets = fx.assets
        let job0 = JobRunner.makeJob(assets: assets, settings: settings(target: 400_000))
        let task = Task { await runner.run(job: job0, assets: assets) { _, _ in } }
        fx.lib.onExport = { id in if id == "p2" { task.cancel() } }
        let job = await task.value
        #expect(job.status == .cancelled)
        #expect(job.results[0].state == .succeeded)             // 完了分は保持
        #expect(job.results.last!.state == .cancelled)          // 新規処理は開始しない
        #expect(fx.lib.saved.count <= 2)
        #expect(await store.job(job.id)?.status == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent("ws/\(job.id.uuidString)").path))  // 一時ファイル掃除
    }

    @Test func permissionLossStopsSafely() async throws {   // T17
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1"); try fx.addPhoto("p2")
        fx.lib.auth = .denied
        let (runner, _) = fx.runner()
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        #expect(job.status == .interrupted)
        #expect(job.results.allSatisfy { $0.state == .pending })   // 再開可能
        #expect(fx.lib.saved.isEmpty && fx.lib.deleted.isEmpty)
    }

    @Test func recoveryAfterRestartAvoidsDuplicatesAndManualReviewForSaving() async throws {   // T15
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = JobStore(directory: dir)
        var job = CompressionJob(targetIDs: ["a", "b", "c", "d"], settings: .default, results: [
            .init(originalID: "a", kind: .photo, newID: "n1", state: .succeeded),
            .init(originalID: "b", kind: .photo, state: .encoding),
            .init(originalID: "c", kind: .photo, state: .saving),
            .init(originalID: "d", kind: .photo, state: .pending),
        ])
        job.status = .running
        await store.save(job)
        // 「再起動」: 新しいストアが永続化から読み込む
        let store2 = JobStore(directory: dir)
        let rec = await store2.recoverInterrupted()
        #expect(rec.count == 1 && rec[0].status == .interrupted)
        let r = rec[0].results
        #expect(r[0].state == .succeeded && r[0].newID == "n1")        // 完了分を保持
        #expect(r[1].state == .pending)                                // 再開可能
        #expect(r[2].state == .failed && r[2].needsManualReview)       // 保存途中は自動再試行しない
        #expect(r[3].state == .pending)
        // 再開しても完了済み・要確認項目は再実行されない(pendingのみ)
        #expect(r.filter { $0.state == .pending }.map(\.originalID) == ["b", "d"])
    }

    @Test func historyStoresNoCoordinates() async throws {
        let dir = TestSupport.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        var fx = Fixture(); defer { fx.cleanup() }
        try fx.addPhoto("p1")
        let store = JobStore(directory: dir)
        let (runner, _) = fx.runner(store: store)
        let job = await runner.run(job: JobRunner.makeJob(assets: fx.assets, settings: settings()), assets: fx.assets) { _, _ in }
        let json = try String(contentsOf: dir.appendingPathComponent("\(job.id.uuidString).json"), encoding: .utf8)
        #expect(!json.contains("35.68") && !json.contains("139.76"))
    }
}
