import Testing
import AVFoundation
import Foundation
@testable import PhotoSlimCore

@Suite("容量探索・計画・方針")
struct LogicTests {
    // MARK: SizeSearch
    @Test func searchPicksHighestQualityUnderLimit() {
        let s = PhotoSettings(targetBytes: 1_000_000)
        // bytes = quality * 1.5MB (単調)
        let out = SizeSearch.run(settings: s, originalLongEdge: 4000) { q, _ in Int64(q * 1_500_000) }
        let best = try! #require(out.best)
        #expect(best.bytes <= 1_000_000)
        #expect(best.quality > 0.64 && best.quality <= 0.667)
        #expect(out.trials.count <= s.maxIterationsPerResolution)
        #expect(best.longEdge == 4000)   // 解像度は維持
    }

    @Test func searchHandlesNonMonotonic() {
        let s = PhotoSettings(targetBytes: 1_000_000)
        // 非単調: q=0.65付近が局所的に大きい
        let out = SizeSearch.run(settings: s, originalLongEdge: 4000) { q, _ in
            Int64(q * 1_500_000) + ((q > 0.60 && q < 0.66) ? 200_000 : 0)
        }
        #expect(out.best != nil)
        #expect(out.best!.bytes <= 1_000_000)
        // 全試行の実測のうち、上限以下の最高品質が選ばれている
        let ok = out.trials.filter { $0.bytes <= 1_000_000 }.map(\.quality).max()
        #expect(out.best!.quality == ok)
    }

    @Test func searchDownscalesWhenQualityFloorFails() {
        let s = PhotoSettings(targetBytes: 500_000)
        // bytes ∝ edge^2 * quality
        let out = SizeSearch.run(settings: s, originalLongEdge: 4000) { q, e in
            Int64(Double(e * e) * q * 0.2)
        }
        let best = try! #require(out.best)
        #expect(best.longEdge < 4000 && best.longEdge >= 640)
        #expect(best.bytes <= 500_000)
        // 長辺は0.85倍ずつ
        #expect(out.trials.map(\.longEdge).contains(Int(4000 * 0.85)))
    }

    @Test func searchUnreachableAndNoUpscale() {
        let s = PhotoSettings(targetBytes: 1_000)
        let out = SizeSearch.run(settings: s, originalLongEdge: 500) { _, _ in 5_000_000 }
        #expect(out.best == nil)
        // 元が最小長辺(640)未満なら拡大も縮小もしない
        #expect(Set(out.trials.map(\.longEdge)) == [500])
    }

    // MARK: VideoPlanner
    @Test func bitrateFormulaMatchesSpecExample() {
        // 60秒・50MB・音声128kbps → 約6.2Mbps
        let vb = VideoPlanner.initialVideoBitrate(targetBytes: 50_000_000, duration: 60, audioBitrate: 128_000)
        #expect(vb == Int((50_000_000.0 * 8 * 0.95 / 60 - 128_000).rounded(.down)))
        #expect(vb > 6_100_000 && vb < 6_300_000)
        #expect(VideoPlanner.initialVideoBitrate(targetBytes: 10, duration: 0, audioBitrate: 0) == 0)
    }

    @Test func reductionTargetIsHalfOfOriginal() {
        let src = VideoSourceInfo(displayWidth: 1920, displayHeight: 1080, duration: 10, frameRate: 30, hasAudio: true, bytes: 40_000_000)
        #expect(VideoPlanner.targetBytes(mode: .reduction(percent: 50), source: src) == 20_000_000)
        #expect(VideoPlanner.targetBytes(mode: .preset(.standard), source: src) == nil)
    }

    @Test func plannerRetryLowersBitrateAndDegradesInOrder() {
        let src = VideoSourceInfo(displayWidth: 3840, displayHeight: 2160, duration: 600, frameRate: 60, hasAudio: true, bytes: 2_000_000_000)
        var settings = VideoSettings(mode: .targetSize(bytes: 50_000_000))
        settings.allowFrameRateReduction = true
        var pl = VideoPlanner.Planner(source: src, settings: settings)
        guard case .params(let p0) = pl.initial() else { Issue.record("unreachable"); return }
        // 600秒/50MBは約0.6Mbps → 2160pの品質下限を割るので解像度が下がる
        #expect(min(p0.outputWidth, p0.outputHeight) < 2160)
        #expect(p0.outputWidth % 2 == 0 && p0.outputHeight % 2 == 0)
        // 縦横比維持
        #expect(abs(Double(p0.outputWidth) / Double(p0.outputHeight) - 16.0 / 9) < 0.02)
        guard case .params(let p1) = pl.next(previous: p0, measuredBytes: 60_000_000) else { Issue.record("unreachable"); return }
        #expect(p1.videoBitrate < p0.videoBitrate || min(p1.outputWidth, p1.outputHeight) < min(p0.outputWidth, p0.outputHeight))
    }

    @Test func plannerDetectsUnreachableBeforeEncoding() {
        let src = VideoSourceInfo(displayWidth: 1920, displayHeight: 1080, duration: 3600, frameRate: 30, hasAudio: true, bytes: 5_000_000_000)
        var pl = VideoPlanner.Planner(source: src, settings: VideoSettings(mode: .targetSize(bytes: 1_000_000)))
        #expect(pl.initial() == .unreachable(reason: "belowQualityFloor") || pl.initial() == .unreachable(reason: "invalidTarget"))
    }

    @Test func plannerRespectsNoDownscaleAndNoUpscale() {
        let src = VideoSourceInfo(displayWidth: 1280, displayHeight: 720, duration: 300, frameRate: 30, hasAudio: false, bytes: 500_000_000)
        var s = VideoSettings(mode: .targetSize(bytes: 5_000_000)); s.allowAutoDownscale = false
        var pl = VideoPlanner.Planner(source: src, settings: s)
        #expect(pl.initial() == .unreachable(reason: "belowQualityFloor"))   // 固定解像度では下げない
        let (w, h) = VideoPlanner.outputSize(source: src, shortSideLimit: 1080)
        #expect(w == 1280 && h == 720)   // アップスケールしない
    }

    @Test func portraitVideoKeepsAspect() {
        let src = VideoSourceInfo(displayWidth: 1080, displayHeight: 1920, duration: 10, frameRate: 30, hasAudio: true, bytes: 30_000_000)
        let (w, h) = VideoPlanner.outputSize(source: src, shortSideLimit: 720)
        #expect(w == 720 && h == 1280)
    }

    // MARK: Policy
    func asset(_ f: PhotoFormat, special: Set<SpecialKind> = []) -> MediaAsset {
        MediaAsset(localIdentifier: "a", kind: .photo, photoFormat: f, specialKinds: special)
    }

    @Test func policyHEICToJPEGDefault() {
        let d = PhotoPolicy.decide(asset: asset(.heic), originalBytes: 3_000_000, settings: .default)
        #expect(d == .process(.jpeg, forced: true))
    }
    @Test func policyJPEGAlreadySmallIsSkipped() {   // T02
        let d = PhotoPolicy.decide(asset: asset(.jpeg), originalBytes: 800_000,
                                   settings: PhotoSettings(mode: .compressOnly, outputFormat: .keepOriginal))
        #expect(d == .skipAlreadySmall)
    }
    @Test func policyConvertOnlyForcedEvenIfSmall() {
        let d = PhotoPolicy.decide(asset: asset(.heic), originalBytes: 100_000,
                                   settings: PhotoSettings(mode: .convertOnly, outputFormat: .jpeg))
        #expect(d == .process(.jpeg, forced: true))
    }
    @Test func policyExcludesSpecialButProcessesPNG() {   // T11
        #expect(PhotoPolicy.decide(asset: asset(.jpeg, special: [.livePhoto]), originalBytes: 9, settings: .default) == .exclude(.livePhoto))
        // PNGは対象。常にJPEG(または指定のHEIC)へ変換される
        #expect(PhotoPolicy.decide(asset: asset(.png), originalBytes: 9_000_000, settings: .default) == .process(.jpeg, forced: true))
        #expect(PhotoPolicy.decide(asset: asset(.png), originalBytes: 100,
                                   settings: PhotoSettings(mode: .compressOnly, outputFormat: .heic)) == .process(.heic, forced: true))
    }
    @Test func policyNotSmallerIsNotSaved() {   // T03
        #expect(!PhotoPolicy.shouldSave(outputBytes: 2_000_000, originalBytes: 1_500_000, mode: .compressOnly))
        #expect(PhotoPolicy.shouldSave(outputBytes: 2_000_000, originalBytes: 1_500_000, mode: .convertOnly))
    }

    // MARK: Deletion
    @Test func deletionEligibility() {   // T14/T20
        let d = Date()
        var r = CompressionItemResult(originalID: "a", kind: .photo, newID: "b", state: .succeeded,
                                      verification: VerificationResult(sizeWithinLimit: true, decodable: true, orientationOK: true, postSaveVerified: true),
                                      originalModificationDate: d)
        #expect(DeletionPolicy.isEligible(r, currentModificationDate: d))
        #expect(!DeletionPolicy.isEligible(r, currentModificationDate: d.addingTimeInterval(5)))   // 原本変更
        #expect(!DeletionPolicy.isEligible(r, currentModificationDate: nil))                       // 判定不能
        r.verification?.locationOK = false
        #expect(!DeletionPolicy.isEligible(r, currentModificationDate: d))                         // メタデータ不合格
        r.verification?.locationOK = nil; r.state = .savedUnverified
        #expect(!DeletionPolicy.isEligible(r, currentModificationDate: d))                         // 未検証
        for s in [ItemState.failed, .targetUnreachable, .skipped, .cancelled] {
            r.state = s; #expect(!DeletionPolicy.isEligible(r, currentModificationDate: d))
        }
    }

    @Test func totalsUseMeasuredBytesOnlyForSavedCopies() {
        let a = CompressionItemResult(originalID: "1", kind: .photo, originalBytes: 3_000_000, outputBytes: 900_000, state: .succeeded)
        let b = CompressionItemResult(originalID: "2", kind: .video, originalBytes: 90_000_000, outputBytes: 40_000_000, state: .succeeded)
        let c = CompressionItemResult(originalID: "3", kind: .photo, originalBytes: 5_000_000, outputBytes: 5_100_000, state: .targetUnreachable)
        let job = CompressionJob(targetIDs: ["1", "2", "3"], settings: .default, results: [a, b, c])
        #expect(job.totals.succeeded == 2 && job.totals.unreached == 1)
        #expect(job.totals.potentialSavings == 3_000_000 + 90_000_000 - 900_000 - 40_000_000)
    }

    @Test func iso6709() {
        #expect(AVFoundationVideoEncoder.iso6709(lat: 35.6812, lon: 139.7671, alt: 12) == "+35.6812+139.7671+012.000/")
        #expect(AVFoundationVideoEncoder.iso6709(lat: -33.8688, lon: -70.5, alt: nil) == "-33.8688-070.5000/")
    }
}
