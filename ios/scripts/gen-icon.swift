// アプリアイコン（1024px）を描く: `make icon`（swift scripts/gen-icon.swift App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png）
// 座の茶色（Mac の座のアクセント #b5651d）の地に、白い「座」の一字
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"
let size = 1024
// アルファ無し（App Store のアイコンは透過を受けない）
let cg = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
let rect = NSRect(x: 0, y: 0, width: size, height: size)
NSGradient(starting: NSColor(srgbRed: 0.76, green: 0.43, blue: 0.16, alpha: 1),
           ending: NSColor(srgbRed: 0.60, green: 0.32, blue: 0.10, alpha: 1))!.draw(in: rect, angle: -90)
let font = NSFont(name: "HiraMinProN-W6", size: 640) ?? NSFont.systemFont(ofSize: 640, weight: .bold)
let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
let s = NSAttributedString(string: "座", attributes: attrs)
let b = s.size()
s.draw(at: NSPoint(x: (CGFloat(size) - b.width) / 2, y: (CGFloat(size) - b.height) / 2 - 10))
NSGraphicsContext.restoreGraphicsState()
let rep = NSBitmapImageRep(cgImage: cg.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
