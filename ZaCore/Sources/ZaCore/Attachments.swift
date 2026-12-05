import Foundation

/// 依頼の本文に積む添付行（`添付: <パス>`）の読み書き。
/// 形式は AppModel.send() が本文の末尾に積むものと同じ（iPhone の写真も RelaySync が compose で同じ形に積む）。
public enum MessageAttachments {
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "gif", "tiff", "tif", "bmp", "webp",
    ]

    /// パスの拡張子が画像として扱えるか
    public static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// 本文の末尾に積まれた `添付: <パス>` 行を切り分ける。
    /// 残りの行に `添付: ` で始まる行が混じっていても、末尾から連続する分だけを添付として扱う
    /// （AppModel.send() が本文の後ろに積む形式に合わせる）。
    public static func split(_ text: String) -> (body: String, attachments: [String]) {
        var lines = text.components(separatedBy: "\n")
        var attachments: [String] = []
        let prefix = "添付: "
        while let last = lines.last, last.hasPrefix(prefix) {
            attachments.insert(String(last.dropFirst(prefix.count)), at: 0)
            lines.removeLast()
        }
        if !attachments.isEmpty, lines.last == "" {
            lines.removeLast()
        }
        return (lines.joined(separator: "\n"), attachments)
    }

    /// 本文の末尾に `添付: <パス>` の行を積む（AppModel.send() と同じ形: 本文が空でなければ空行を1つ挟む）
    public static func compose(_ text: String, paths: [String]) -> String {
        guard !paths.isEmpty else { return text }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (body.isEmpty ? "" : body + "\n\n") + paths.map { "添付: \($0)" }.joined(separator: "\n")
    }

    /// 画像のバイト列の先頭から拡張子を決める（JPEG・PNG・HEIC・GIF。分からなければ jpg）
    public static func fileExtension(for data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if b.count >= 12, String(bytes: b[4..<8], encoding: .ascii) == "ftyp",
           let brand = String(bytes: b[8..<12], encoding: .ascii), ["heic", "heix", "mif1", "msf1"].contains(brand) { return "heic" }
        return "jpg"
    }
}
