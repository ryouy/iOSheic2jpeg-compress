import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

public struct ImageEncodeRequest: Sendable {
    public var input: URL
    public var output: URL
    public var outputType: PhotoPolicy.PhotoOutputType
    public var settings: PhotoSettings
    public var keepDate: Bool
    public var keepLocation: Bool
    public var overrides: MetadataOverrides

    public init(input: URL, output: URL, outputType: PhotoPolicy.PhotoOutputType, settings: PhotoSettings,
                keepDate: Bool = true, keepLocation: Bool = true, overrides: MetadataOverrides = .init()) {
        self.input = input; self.output = output; self.outputType = outputType; self.settings = settings
        self.keepDate = keepDate; self.keepLocation = keepLocation; self.overrides = overrides
    }
}

public struct ImageEncodeResult: Sendable {
    public let bytes: Int64
    public let quality: Double
    public let width: Int
    public let height: Int
    public let trialCount: Int
    public let droppedAuxiliary: [String]
    /// HDRゲインマップを破棄してSDRで出力した
    public var hdrDropped: Bool { droppedAuxiliary.contains("hdrGainMap") }
    public var description: String { "q\(String(format: "%.2f", quality)) \(max(width, height))px" }
}

public enum ImageEncodeOutcome: Sendable {
    case encoded(ImageEncodeResult)
    /// 品質下限・最小解像度でも上限に届かなかった(保存しない)。
    case unreachable(smallestBytes: Int64)
}

public protocol ImageCompressing: Sendable {
    func encode(_ request: ImageEncodeRequest) throws -> ImageEncodeOutcome
}

/// ImageIOによる静止画エンコーダ。入力・出力はファイルベース。
public struct ImageIOCompressor: ImageCompressing {
    public init() {}

    public static func utType(_ t: PhotoPolicy.PhotoOutputType) -> UTType { t == .heic ? .heic : .jpeg }

    /// 通常の単一フレームHEIC/JPEGか確認し、特殊データを検出する。
    public static func inspect(_ src: CGImageSource) -> (special: SpecialKind?, auxiliary: [String]) {
        if CGImageSourceGetCount(src) > 1 { return (.animated, []) }
        var aux: [String] = []
        var types: [(CFString, String)] = [
            (kCGImageAuxiliaryDataTypeHDRGainMap, "hdrGainMap"),
            (kCGImageAuxiliaryDataTypeDepth, "depth"),
            (kCGImageAuxiliaryDataTypeDisparity, "disparity"),
        ]
        if #available(iOS 18.0, macOS 15.0, *) { types.append((kCGImageAuxiliaryDataTypeISOGainMap, "hdrGainMap")) }
        for (t, name) in types where CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, t) != nil && !aux.contains(name) { aux.append(name) }
        if aux.contains("depth") || aux.contains("disparity") { return (.depthOrHDR, aux) }
        return (nil, aux)
    }

    /// 縮小版を復号して、不透明でない画素が1つでもあるか調べる。
    static func hasTransparentPixels(_ src: CGImageSource) throws -> Bool {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw PipelineError.encode("decode failed")
        }
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let base = ctx.data else { throw PipelineError.encode("alpha context") }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var i = 3
        let n = w * h * 4
        while i < n { if bytes[i] != 255 { return true }; i += 4 }
        return false
    }

    public func encode(_ r: ImageEncodeRequest) throws -> ImageEncodeOutcome {
        guard let src = CGImageSourceCreateWithURL(r.input as CFURL, nil) else {
            throw PipelineError.encode("cannot open source")
        }
        let (special, aux) = Self.inspect(src)
        if let special { throw PipelineError.unsupported(special) }
        if aux.contains("hdrGainMap") && !r.settings.allowDroppingHDRGainMap { throw PipelineError.unsupported(.hdrPhoto) }
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else {
            throw PipelineError.encode("no properties")
        }
        // 透明部分を含む画像(PNG等)はJPEG/HEICへ変換すると透明が失われるため対象外にする。
        // アルファチャンネルがあっても全画素が不透明なら(スクリーンショット等)通常どおり処理する。
        let hasAlphaChannel = (props[kCGImagePropertyHasAlpha] as? Bool) ?? false
        if hasAlphaChannel, try Self.hasTransparentPixels(src) { throw PipelineError.unsupported(.png) }
        let orient = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        // 向きが90度系なら表示上の長辺は同じ(長辺は入れ替わらない)
        _ = orient
        let originalLongEdge = max(w, h)
        let type = Self.utType(r.outputType)
        var cache: [Int: CGImage] = [:]
        func image(edge: Int) throws -> CGImage {
            if let c = cache[edge] { return c }
            cache.removeAll()   // メモリ節約: 直近の解像度のみ保持
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,   // 向きを実画素へ適用(二重回転防止)
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceShouldCacheImmediately: true,
                // HDR写真は明示的にSDR(ベース画像)として復号する。ゲインマップは適用しない。
                kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR,
            ]
            guard let raw = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                throw PipelineError.encode("decode failed")
            }
            var img = try SDRColor.ensureSDR(raw)
            if hasAlphaChannel { img = try SDRColor.dropAlpha(img) }   // 全画素不透明を確認済み
            cache[edge] = img
            return img
        }
        func encodeData(_ img: CGImage, quality: Double) throws -> Data {
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
                throw PipelineError.encode("destination unavailable")
            }
            var p = ImageMetadata.buildOutputProperties(
                source: props, keepDate: r.keepDate, keepLocation: r.keepLocation,
                overrides: r.overrides, width: img.width, height: img.height)
            p[kCGImageDestinationLossyCompressionQuality] = quality
            CGImageDestinationAddImage(dest, img, p as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw PipelineError.encode("finalize failed") }
            return data as Data
        }

        let s = r.settings
        var best: (Data, Double, CGImage)?
        var trialCount = 0
        var smallest: Int64 = .max

        if !s.mode.searchesForSize {
            // 形式変換のみ / 画質優先の自動: 容量探索はせず1回エンコード
            let q = s.mode == .convertOnly ? s.convertQuality : (r.outputType == .heic ? s.autoQualityHEIC : s.autoQualityJPEG)
            let edge = SizeSearch.initialEdge(settings: s, originalLongEdge: originalLongEdge)
            let img = try image(edge: edge)
            let d = try encodeData(img, quality: q)
            best = (d, q, img); trialCount = 1
        } else {
            var lastData: [String: Data] = [:]   // "q@edge" -> data (最良候補の再利用)
            let outcome = try SizeSearch.run(settings: s, originalLongEdge: originalLongEdge) { q, edge in
                try Task.checkCancellation()
                let img = try image(edge: edge)
                let d = try encodeData(img, quality: q)
                lastData["\(q)@\(edge)"] = d
                smallest = min(smallest, Int64(d.count))
                return Int64(d.count)
            }
            trialCount = outcome.trials.count
            guard let hit = outcome.best, let d = lastData["\(hit.quality)@\(hit.longEdge)"] else {
                return .unreachable(smallestBytes: smallest == .max ? 0 : smallest)
            }
            best = (d, hit.quality, try image(edge: hit.longEdge))
        }

        guard let (data, q, img) = best else { throw PipelineError.encode("no result") }
        try data.write(to: r.output, options: .atomic)
        // 手順5-6: 完成ファイルの実測サイズを再確認
        let attrs = try FileManager.default.attributesOfItem(atPath: r.output.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? Int64(data.count)
        if s.mode.searchesForSize && size > s.targetBytes {
            try? FileManager.default.removeItem(at: r.output)
            return .unreachable(smallestBytes: size)
        }
        return .encoded(ImageEncodeResult(bytes: size, quality: q, width: img.width, height: img.height,
                                          trialCount: trialCount, droppedAuxiliary: aux))
    }
}

public enum ImageVerifier {
    /// 出力ファイルの再デコード検証。
    public static func verify(output: URL, expectedType: UTType, limit: Int64?, enforceLimit: Bool,
                              expectedWidthHeight: (Int, Int)? = nil) -> VerificationResult {
        var v = VerificationResult()
        let size = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? -1
        v.sizeWithinLimit = size > 0 && (!enforceLimit || size <= (limit ?? .max))
        guard let src = CGImageSourceCreateWithURL(output as CFURL, nil),
              let type = CGImageSourceGetType(src), UTType(type as String)?.conforms(to: expectedType) == true,
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return v }
        v.decodable = true
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let o = (props?[kCGImagePropertyOrientation] as? Int) ?? 1
        // 向きは実画素へ適用済みなので1であること、寸法が整合すること
        v.orientationOK = (o == 1) && (expectedWidthHeight.map { $0.0 == img.width && $0.1 == img.height } ?? true)
        return v
    }
}

/// SDR出力の色管理。HDR/拡張レンジの色空間が残っている場合のみ、クランプ付きでDisplay P3(8bit)へ変換する。
/// 通常のSDR画像は色空間を変更しない(色の変化を避ける)。
public enum SDRColor {
    public static func needsConversion(_ img: CGImage) -> Bool {
        guard let cs = img.colorSpace else { return true }
        if cs.model != .rgb { return true }
        if CGColorSpaceUsesITUR_2100TF(cs) { return true }
        if let name = cs.name as String?, name.contains("2100") { return true }   // PQ / HLG
        return false
    }

    /// 全画素が不透明と確認済みの画像からアルファチャンネルを除く(JPEG/HEICへ安全に書き出すため)。
    public static func dropAlpha(_ img: CGImage) throws -> CGImage {
        switch img.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return img
        default: break
        }
        let cs = (img.colorSpace?.model == .rgb ? img.colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PipelineError.encode("flatten context")
        }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let out = ctx.makeImage() else { throw PipelineError.encode("flatten render") }
        return out
    }

    public static func ensureSDR(_ img: CGImage) throws -> CGImage {
        guard needsConversion(img) else { return img }
        let target = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: target, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PipelineError.encode("sdr context")
        }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        guard let out = ctx.makeImage() else { throw PipelineError.encode("sdr render") }
        return out
    }
}
