import Foundation
import AVFoundation
import CoreLocation

public struct VideoMetadataOverrides: Sendable {
    public var creationDate: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public init(creationDate: Date? = nil, latitude: Double? = nil, longitude: Double? = nil, altitude: Double? = nil) {
        self.creationDate = creationDate; self.latitude = latitude; self.longitude = longitude; self.altitude = altitude
    }
}

public struct VideoEncodeRequest: Sendable {
    public var input: URL
    public var output: URL
    public var params: VideoEncodeParams
    public var container: VideoContainer
    public var metadata: VideoMetadataOverrides
    public init(input: URL, output: URL, params: VideoEncodeParams, container: VideoContainer,
                metadata: VideoMetadataOverrides = .init()) {
        self.input = input; self.output = output; self.params = params
        self.container = container; self.metadata = metadata
    }
}

public protocol VideoEncoding: Sendable {
    func encode(_ request: VideoEncodeRequest) async throws
}

/// 読み書き途中のキャンセルを共有するフラグ。
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

/// 1映像トラック＋最大1音声トラックの通常SDR動画を、指定ビットレートで再エンコードする。
public struct AVFoundationVideoEncoder: VideoEncoding {
    public init() {}

    public func encode(_ req: VideoEncodeRequest) async throws {
        let asset = AVURLAsset(url: req.input)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw PipelineError.encode("no video track")
        }
        let aTrack = req.params.audioBitrate > 0 ? try await asset.loadTracks(withMediaType: .audio).first : nil
        let (natural, transform, nominalFPS) = try await vTrack.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let duration = try await asset.load(.duration)

        // 表示サイズ→符号化サイズ(トラック本来の向き)。向きはtransformで維持。
        let rotated = abs(transform.b) == 1 && abs(transform.c) == 1
        let dispW = rotated ? natural.height : natural.width
        let scale = Double(req.params.outputWidth) / Double(dispW)
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }
        let encW = even(natural.width * scale), encH = even(natural.height * scale)

        try? FileManager.default.removeItem(at: req.output)
        let fileType: AVFileType = req.container == .mov ? .mov : .mp4
        let writer = try AVAssetWriter(outputURL: req.output, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = false
        writer.metadata = Self.metadataItems(req.metadata)

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: req.params.videoBitrate,
            AVVideoExpectedSourceFrameRateKey: Int(req.params.frameRate.rounded()),
            AVVideoMaxKeyFrameIntervalKey: max(1, Int(req.params.frameRate.rounded()) * 2),
        ]
        if req.params.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let vSettings: [String: Any] = [
            AVVideoCodecKey: req.params.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: encW, AVVideoHeightKey: encH,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compression,
        ]
        guard writer.canApply(outputSettings: vSettings, forMediaType: .video) else {
            throw PipelineError.encode("video settings unsupported")
        }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vIn.transform = transform
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)

        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)

        var aIn: AVAssetWriterInput?
        var aOut: AVAssetReaderTrackOutput?
        if let aTrack {
            var channels = 2, rate = 44100.0
            if let fd = try await aTrack.load(.formatDescriptions).first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                channels = min(2, max(1, Int(asbd.mChannelsPerFrame))); rate = asbd.mSampleRate > 0 ? asbd.mSampleRate : rate
            }
            let aSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: channels,
                AVSampleRateKey: rate, AVEncoderBitRateKey: req.params.audioBitrate,
            ]
            let ain = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
            ain.expectsMediaDataInRealTime = false
            let aout = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            if writer.canAdd(ain) { writer.add(ain); reader.add(aout); aIn = ain; aOut = aout }
        }

        guard reader.startReading() else { throw PipelineError.encode("reader: \(reader.error?.localizedDescription ?? "?")") }
        guard writer.startWriting() else { throw PipelineError.encode("writer: \(writer.error?.localizedDescription ?? "?")") }
        writer.startSession(atSourceTime: .zero)

        let flag = CancelFlag()
        let srcFPS = Double(nominalFPS > 0 ? nominalFPS : 30)
        let minInterval = req.params.frameRate < srcFPS * 0.95 ? 1.0 / req.params.frameRate : 0
        let tolerance = 0.5 / srcFPS

        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await Self.pump(input: vIn, output: vOut, flag: flag, label: "video",
                                    limit: minInterval > 0 ? (minInterval, tolerance) : nil)
                }
                if let aIn, let aOut {
                    group.addTask { await Self.pump(input: aIn, output: aOut, flag: flag, label: "audio", limit: nil) }
                }
            }
        } onCancel: {
            // ここではフラグのみ立てる。書き込み中のAVAssetWriterを別スレッドからキャンセルすると
            // 例外で異常終了するため、ポンプ終了後(下)に reader/writer を安全に取り消す。
            flag.cancel()
        }

        if flag.isCancelled || Task.isCancelled {
            reader.cancelReading(); writer.cancelWriting()
            try? FileManager.default.removeItem(at: req.output)
            throw PipelineError.cancelled
        }
        if reader.status == .failed {
            writer.cancelWriting(); try? FileManager.default.removeItem(at: req.output)
            throw PipelineError.encode("read failed")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: req.output)
            throw PipelineError.encode("write failed")
        }
        _ = duration
    }

    /// 入出力間のバックプレッシャー対応のポンプ。limitがあれば映像フレームを間引く(FPS上限)。
    static func pump(input: AVAssetWriterInput, output: AVAssetReaderOutput, flag: CancelFlag, label: String,
                     limit: (minInterval: Double, tolerance: Double)?) async {
        let queue = DispatchQueue(label: "photoslim.pump.\(label)")
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            var finished = false
            let limiter = FrameLimiter()
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData && !finished {
                    if flag.isCancelled { finished = true; input.markAsFinished(); cont.resume(); return }
                    guard let sb = output.copyNextSampleBuffer() else {
                        finished = true; input.markAsFinished(); cont.resume(); return
                    }
                    if let limit {
                        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb))
                        if !limiter.shouldKeep(pts: pts, minInterval: limit.minInterval, tolerance: limit.tolerance) { continue }
                    }
                    if !input.append(sb) { finished = true; input.markAsFinished(); cont.resume(); return }
                }
            }
        }
    }

    // MARK: メタデータ

    static func metadataItems(_ m: VideoMetadataOverrides) -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []
        if let d = m.creationDate {
            let it = AVMutableMetadataItem()
            it.identifier = .quickTimeMetadataCreationDate
            it.dataType = kCMMetadataBaseDataType_UTF8 as String
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
            f.timeZone = .current
            it.value = f.string(from: d) as NSString
            items.append(it)
        }
        if let lat = m.latitude, let lon = m.longitude {
            let it = AVMutableMetadataItem()
            it.identifier = .quickTimeMetadataLocationISO6709
            it.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
            it.value = Self.iso6709(lat: lat, lon: lon, alt: m.altitude) as NSString
            items.append(it)
        }
        return items
    }

    /// ISO 6709 形式 例: +35.6812+139.7671+012.000/
    public static func iso6709(lat: Double, lon: Double, alt: Double?) -> String {
        func part(_ v: Double, intDigits: Int, frac: Int) -> String {
            let sign = v < 0 ? "-" : "+"
            let s = String(format: "%0\(intDigits + frac + 1).\(frac)f", abs(v))
            return sign + s
        }
        var s = part(lat, intDigits: 2, frac: 4) + part(lon, intDigits: 3, frac: 4)
        if let alt { s += part(alt, intDigits: 3, frac: 3) }
        return s + "/"
    }
}

/// 最後に採用したPTSからの間隔でフレームを間引く(ポンプ内は単一キューのため排他不要)。
final class FrameLimiter: @unchecked Sendable {
    private var last: Double = -.infinity
    func shouldKeep(pts: Double, minInterval: Double, tolerance: Double) -> Bool {
        if pts - last >= minInterval - tolerance { last = pts; return true }
        return false
    }
}
