import Foundation
import AVFoundation

public enum VideoInspector {
    /// 原本ファイルから動画情報と特殊素材判定を取得する。判別不能なら安全側(.unknown)。
    public static func inspect(url: URL) async throws -> (info: VideoSourceInfo, special: SpecialKind?) {
        let asset = AVURLAsset(url: url)
        let vTracks = try await asset.loadTracks(withMediaType: .video)
        let aTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let v = vTracks.first else { return (VideoSourceInfo(displayWidth: 0, displayHeight: 0, duration: 0, frameRate: 0, hasAudio: false, bytes: 0), .unknown) }
        let (size, transform, fps, rate) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate)
        let dur = try await asset.load(.duration)
        let display = size.applying(transform)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let info = VideoSourceInfo(
            displayWidth: Int(abs(display.width).rounded()), displayHeight: Int(abs(display.height).rounded()),
            duration: dur.seconds.isFinite ? dur.seconds : 0, frameRate: Double(fps), hasAudio: !aTracks.isEmpty,
            bytes: bytes, estimatedVideoBitrate: rate > 0 ? Int(rate) : nil)
        var special: SpecialKind?
        let chars = try await v.load(.mediaCharacteristics)
        if chars.contains(.containsHDRVideo) { special = .hdrVideo }
        else if vTracks.count > 1 || aTracks.count > 1 { special = .multiTrack }
        else if info.duration <= 0 || info.displayWidth <= 0 { special = .unknown }
        return (info, special)
    }
}

public enum VideoVerifier {
    public static let syncTolerance: TimeInterval = 0.1
    /// 出力動画の検証(仕様6.4 / T07-T09)。尺の許容差は max(1フレーム, 50ms)。
    public static func verify(output: URL, source: VideoSourceInfo, params: VideoEncodeParams?,
                              limit: Int64?, expectAudio: Bool, sourceTransform: CGAffineTransform? = nil) async -> VerificationResult {
        var v = VerificationResult()
        let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? -1
        v.sizeWithinLimit = size > 0 && (limit.map { size <= $0 } ?? true)
        let asset = AVURLAsset(url: output)
        guard let isPlayable = try? await asset.load(.isPlayable), isPlayable,
              let vt = try? await asset.loadTracks(withMediaType: .video).first,
              let dur = try? await asset.load(.duration) else { return v }
        v.decodable = true
        let tol = max(1.0 / max(source.frameRate, 1), 0.05)
        v.durationOK = abs(dur.seconds - source.duration) <= tol
        let audio = (try? await asset.loadTracks(withMediaType: .audio))?.count ?? 0
        v.audioOK = expectAudio ? audio == 1 : audio == 0
        // 音声同期: 音声トラックの開始位置・長さが映像トラックと大きくずれていないこと(許容 0.1秒。実機で要調整)
        if expectAudio, audio == 1, let at = try? await asset.loadTracks(withMediaType: .audio).first,
           let (vr, ar) = try? await (vt.load(.timeRange), at.load(.timeRange)) {
            let startDiff = abs(vr.start.seconds - ar.start.seconds)
            let endDiff = abs(vr.end.seconds - ar.end.seconds)
            if startDiff > syncTolerance || endDiff > syncTolerance { v.audioOK = false }
        }
        if let (size, t) = try? await vt.load(.naturalSize, .preferredTransform) {
            let d = size.applying(t)
            let w = Int(abs(d.width).rounded()), h = Int(abs(d.height).rounded())
            // 向き(縦横)と縦横比の維持
            let srcPortrait = source.displayHeight > source.displayWidth
            let sameOrientation = (h > w) == srcPortrait || w == h
            let ar = Double(w) / Double(max(h, 1)), srcAR = Double(source.displayWidth) / Double(max(source.displayHeight, 1))
            v.orientationOK = sameOrientation && abs(ar - srcAR) / srcAR < 0.02
        }
        return v
    }
}

public struct VideoCompressionOutcome: Sendable {
    public enum Kind: Sendable { case encoded, unreachable, notSmaller }
    public var kind: Kind
    public var bytes: Int64
    public var params: VideoEncodeParams?   // パススルー変換ではnil
    public var attempts: Int
    public var passthrough = false
    public var verification: VerificationResult?
    public var description: String {
        guard let p = params else { return passthrough ? "再エンコードなし(パススルー)" : "" }
        return "\(p.codec == .hevc ? "HEVC" : "H.264") \(min(p.outputWidth, p.outputHeight))p \(Int(p.frameRate))fps \(p.videoBitrate / 1000)kbps"
    }
}

/// 試行ループ(最大 maxAttempts 回)。毎回原本から再エンコードし、出力候補は再圧縮しない。
public struct VideoCompressionService: Sendable {
    public let encoder: VideoEncoding
    public init(encoder: VideoEncoding = AVFoundationVideoEncoder()) { self.encoder = encoder }

    public func compress(input: URL, output: URL, source: VideoSourceInfo, settings: VideoSettings,
                         metadata: VideoMetadataOverrides,
                         progress: (@Sendable (Int) -> Void)? = nil) async throws -> VideoCompressionOutcome {
        if settings.mode == .convertOnly {
            return try await convertOnly(input: input, output: output, source: source, settings: settings, metadata: metadata)
        }
        var planner = VideoPlanner.Planner(source: source, settings: settings)
        var plan = planner.initial()
        var smallest: Int64 = .max
        var attempts = 0
        var lastParams: VideoEncodeParams?

        while attempts < max(1, settings.maxAttempts) {
            guard case .params(let p) = plan else { break }
            try Task.checkCancellation()
            attempts += 1; lastParams = p; progress?(attempts)
            try await encoder.encode(VideoEncodeRequest(input: input, output: output, params: p,
                                                        container: settings.container, metadata: metadata))
            let size = (try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? 0
            smallest = min(smallest, size)

            if let target = planner.target {
                if size <= target {
                    let ver = await VideoVerifier.verify(output: output, source: source, params: p, limit: target,
                                                         expectAudio: source.hasAudio && settings.keepAudio)
                    return .init(kind: .encoded, bytes: size, params: p, attempts: attempts, verification: ver)
                }
                try? FileManager.default.removeItem(at: output)
                plan = planner.next(previous: p, measuredBytes: size)
            } else {
                // 画質プリセット: 固定容量は保証しない。原本より小さければ採用。
                if size < source.bytes {
                    let ver = await VideoVerifier.verify(output: output, source: source, params: p, limit: nil,
                                                         expectAudio: source.hasAudio && settings.keepAudio)
                    return .init(kind: .encoded, bytes: size, params: p, attempts: attempts, verification: ver)
                }
                try? FileManager.default.removeItem(at: output)
                return .init(kind: .notSmaller, bytes: size, params: p, attempts: attempts, verification: nil)
            }
        }
        // 予算内で達成できなかった → 未達(保存しない)
        try? FileManager.default.removeItem(at: output)
        return .init(kind: .unreachable, bytes: smallest == .max ? 0 : smallest, params: lastParams,
                     attempts: attempts, verification: nil)
    }

    /// 形式(コンテナ)のみの変換。まずパススルー(再エンコードなし・無劣化)。失敗時は高画質で1回だけ再エンコード。
    func convertOnly(input: URL, output: URL, source: VideoSourceInfo, settings: VideoSettings,
                     metadata: VideoMetadataOverrides, keepLocation: Bool = true) async throws -> VideoCompressionOutcome {
        let expectAudio = source.hasAudio && settings.keepAudio
        do {
            try await PassthroughExporter.export(input: input, output: output, container: settings.container,
                                                 metadata: metadata, stripLocation: metadata.latitude == nil)
            let ver = await VideoVerifier.verify(output: output, source: source, params: nil, limit: nil, expectAudio: expectAudio)
            if ver.decodable {
                let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? 0
                var o = VideoCompressionOutcome(kind: .encoded, bytes: size, params: nil, attempts: 1, verification: ver)
                o.passthrough = true
                return o
            }
        } catch is CancellationError { throw PipelineError.cancelled }
        catch let e as PipelineError { if e == .cancelled { throw e } }
        catch {}
        try? FileManager.default.removeItem(at: output)
        // フォールバック: 高画質で再エンコード(コンテナ変換が目的で、容量は問わない)
        var planner = VideoPlanner.Planner(source: source, settings: settings)
        guard case .params(let p) = planner.initial() else {
            return .init(kind: .unreachable, bytes: 0, params: nil, attempts: 1, verification: nil)
        }
        try await encoder.encode(VideoEncodeRequest(input: input, output: output, params: p, container: settings.container, metadata: metadata))
        let size = (try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? 0
        let ver = await VideoVerifier.verify(output: output, source: source, params: p, limit: nil, expectAudio: expectAudio)
        return .init(kind: .encoded, bytes: size, params: p, attempts: 2, verification: ver)
    }
}

/// AVAssetExportSessionのパススルーによるコンテナ変換(再エンコードなし)。
enum PassthroughExporter {
    static func export(input: URL, output: URL, container: VideoContainer, metadata: VideoMetadataOverrides,
                       stripLocation: Bool) async throws {
        try? FileManager.default.removeItem(at: output)
        let asset = AVURLAsset(url: input)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw PipelineError.encode("passthrough unavailable")
        }
        session.outputURL = output
        session.outputFileType = container == .mov ? .mov : .mp4
        session.metadata = AVFoundationVideoEncoder.metadataItems(metadata)
        if stripLocation { session.metadataItemFilter = AVMetadataItemFilter.forSharing() }   // 位置情報などの除去
        nonisolated(unsafe) let s = session
        try await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in s.exportAsynchronously { c.resume() } }
        } onCancel: { s.cancelExport() }
        if Task.isCancelled { try? FileManager.default.removeItem(at: output); throw PipelineError.cancelled }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw PipelineError.encode("passthrough failed")
        }
    }
}
