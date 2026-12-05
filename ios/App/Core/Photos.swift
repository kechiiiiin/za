import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 送る前の写真の下ごしらえ: 長辺を縮めて JPEG にする（HEIC・PNG なども JPEG になる）。
/// 向き（EXIF の Orientation）は画素に焼き込み、位置情報などのメタデータは載せない。
/// UIKit に依らない（ImageIO だけ）ので、Mac の swift test でも確かめられる
public enum PhotoPrep {
    /// 長辺（px）
    public static let maxSide = 1600
    /// JPEG の品質
    public static let quality = 0.8
    /// 1枚の大きさの目安（中継の上限 1.2MB より少し下）。超えたら品質・長辺を落としてやり直す
    public static let maxBytes = 1_000_000

    /// 写真のデータ（JPEG・HEIC・PNG など）→ 縮めた JPEG。読めなければ nil
    public static func jpeg(from data: Data, maxSide: Int = maxSide, quality: Double = quality, maxBytes: Int = maxBytes) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        let tries: [(Int, Double)] = [(maxSide, quality), (maxSide, 0.6), (maxSide * 3 / 4, 0.6), (maxSide / 2, 0.5)]
        var last: Data?
        for (side, q) in tries {
            guard let img = thumbnail(src, maxSide: side), let out = encode(img, quality: q) else { return nil }
            if out.count <= maxBytes { return out }
            last = out
        }
        return last
    }

    /// 長辺 maxSide 以下に縮めた画像（向きを焼き込む）。元が小さければ元の大きさのまま
    static func thumbnail(_ src: CGImageSource, maxSide: Int) -> CGImage? {
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let h = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let side = max(1, min(maxSide, max(w, h) > 0 ? max(w, h) : maxSide))
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func encode(_ img: CGImage, quality: Double) -> Data? {
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return nil }
        return out as Data
    }

    /// JPEG の幅と高さ（テスト・確かめ用）
    public static func pixelSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }
}
