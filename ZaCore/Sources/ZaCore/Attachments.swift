import Foundation

/// 依頼の本文に積む添付行（`添付: <パス>`）の読み書き。
/// AppModel.send() が本文の末尾に積む形式はここでは変えない（表示の側だけが使う）。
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
}
