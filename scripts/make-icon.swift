// Draws the app icon and writes every size into the asset catalog.
// Run from the repo root: swift scripts/make-icon.swift
import AppKit

let out = URL(filePath: "App/Assets.xcassets/AppIcon.appiconset")
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func gradient(_ a: CGColor, _ b: CGColor) -> CGGradient {
  CGGradient(colorsSpace: space, colors: [a, b] as CFArray, locations: [0, 1])!
}

/// Draws on a 1024-unit canvas; the tile is Apple's 824-unit rounded square.
func draw(_ c: CGContext) {
  let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                    cornerWidth: 186, cornerHeight: 186, transform: nil)
  c.saveGState()
  c.setShadow(offset: CGSize(width: 0, height: -10 * c.ctm.a), blur: 24 * c.ctm.a, color: color(0x000000, 0.3))
  c.addPath(tile); c.setFillColor(color(0x0B4FB3)); c.fillPath()
  c.restoreGState()

  c.saveGState()
  c.addPath(tile); c.clip()
  c.drawLinearGradient(gradient(color(0x35D0E6), color(0x0B4FB3)),
                       start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100),
                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  c.restoreGState()

  c.translateBy(x: 512, y: 512)
  // Recessed round housing.
  c.setFillColor(color(0x052B66, 0.28))
  c.fillEllipse(in: CGRect(x: -345, y: -345, width: 690, height: 690))

  let blade = CGMutablePath()
  blade.move(to: CGPoint(x: -50, y: 30))
  blade.addCurve(to: CGPoint(x: -15, y: 300), control1: CGPoint(x: -140, y: 120), control2: CGPoint(x: -130, y: 270))
  // Swept, pointed tip: reads as a turning fan, not a flower.
  blade.addCurve(to: CGPoint(x: 195, y: 230), control1: CGPoint(x: 60, y: 316), control2: CGPoint(x: 140, y: 285))
  blade.addCurve(to: CGPoint(x: 30, y: 50), control1: CGPoint(x: 90, y: 225), control2: CGPoint(x: 35, y: 150))
  blade.closeSubpath()
  for i in 0..<5 {
    c.saveGState()
    c.rotate(by: -CGFloat(i) * 2 * .pi / 5)
    c.addPath(blade); c.clip()
    c.drawLinearGradient(gradient(color(0xFFFFFF), color(0xBFE6FA)),
                         start: CGPoint(x: -110, y: 250), end: CGPoint(x: 130, y: 120),
                         options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
  }
  // Hub.
  c.setFillColor(color(0x0E5FC0)); c.fillEllipse(in: CGRect(x: -88, y: -88, width: 176, height: 176))
  c.setFillColor(color(0xFFFFFF)); c.fillEllipse(in: CGRect(x: -54, y: -54, width: 108, height: 108))
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let px = points * scale
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    draw(c)
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    let png = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
    try png.write(to: out.appending(path: name))
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
  }
}
let info: [String: Any] = ["author": "xcode", "version": 1]
func json(_ o: Any, _ url: URL) throws {
  try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}
try json(["images": images, "info": info], out.appending(path: "Contents.json"))
try json(["info": info], out.deletingLastPathComponent().appending(path: "Contents.json"))
