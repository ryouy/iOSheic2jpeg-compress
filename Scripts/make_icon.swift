// アプリアイコン(1024x1024, 不透明)を生成する。使い方: swift Scripts/make_icon.swift <出力先.png>
// デザイン: 青緑のグラデーション背景に、写真(山と太陽)を内向きの矢印で「ぎゅっ」と挟むモチーフ。
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

let size = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let S = CGFloat(size)
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }

// 背景グラデーション
let grad = CGGradient(colorsSpace: cs, colors: [c(0.10, 0.62, 0.86), c(0.16, 0.36, 0.78)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: S), end: CGPoint(x: S, y: 0), options: [])

// 写真カード(白)
let card = CGRect(x: 232, y: 262, width: 560, height: 500)
let cardPath = CGPath(roundedRect: card, cornerWidth: 70, cornerHeight: 70, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: c(0, 0, 0, 0.28))
ctx.setFillColor(c(1, 1, 1)); ctx.addPath(cardPath); ctx.fillPath()
ctx.restoreGState()

// カード内: 空・山・太陽
ctx.saveGState()
ctx.addPath(cardPath); ctx.clip()
ctx.setFillColor(c(0.78, 0.90, 0.98)); ctx.fill(card)
ctx.setFillColor(c(1.0, 0.80, 0.25)); ctx.fillEllipse(in: CGRect(x: 572, y: 560, width: 110, height: 110))
ctx.setFillColor(c(0.20, 0.55, 0.45))
ctx.move(to: CGPoint(x: 200, y: 262)); ctx.addLine(to: CGPoint(x: 420, y: 560)); ctx.addLine(to: CGPoint(x: 590, y: 262)); ctx.fillPath()
ctx.setFillColor(c(0.13, 0.42, 0.38))
ctx.move(to: CGPoint(x: 450, y: 262)); ctx.addLine(to: CGPoint(x: 640, y: 480)); ctx.addLine(to: CGPoint(x: 820, y: 262)); ctx.fillPath()
ctx.restoreGState()

// 左右から押し込む矢印(白)
func arrow(fromX: CGFloat, dir: CGFloat) {
    let y: CGFloat = 512
    ctx.setStrokeColor(c(1, 1, 1)); ctx.setLineWidth(40); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: fromX, y: y)); ctx.addLine(to: CGPoint(x: fromX + dir * 90, y: y)); ctx.strokePath()
    ctx.move(to: CGPoint(x: fromX + dir * 60, y: y + 40)); ctx.addLine(to: CGPoint(x: fromX + dir * 100, y: y)); ctx.addLine(to: CGPoint(x: fromX + dir * 60, y: y - 40)); ctx.strokePath()
}
arrow(fromX: 70, dir: 1)
arrow(fromX: 954, dir: -1)

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png")
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest))
print("wrote", out.path)
