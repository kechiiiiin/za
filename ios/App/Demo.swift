import UIKit

/// make snap の擬似データ（画面の絵「座 iPhone 版の画面」と同じ中身。作りもの）
enum Demo {
    static let openID = "kakera-cho"
    /// 作業中の会話（指示役は返事を締めたが、裏で作業者が動いている）
    static let workingID = "radio"

    /// photos: 写真を2枚選んだ入力欄と、写真つきで送った依頼の吹き出し（make snap の photos.png）
    @MainActor
    /// folded: 一覧で「アプリ」をたたんだ場面（make snap の list-folded.png）
    static func store(photos: Bool = false, folded: Bool = false) -> Store {
        let s = Store(api: nil, demo: true)
        let now = Date()
        func ago(_ sec: TimeInterval) -> String { ISO.format(now.addingTimeInterval(-sec)) }
        s.tantos = [
            PhoneTanto(id: "kakera-cho", name: "かけら帳", status: "waiting", preview: "【確認待ち】写真の枠は灰色と白どちらにしますか", folder: "アプリ"),
            PhoneTanto(id: "za", name: "座", status: "running", statusAt: ago(180), preview: "タスク #4 にしましたわ（文字の大きさ）", tasks: 1, folder: "アプリ"),
            PhoneTanto(id: "tayori", name: "便り", status: "idle", preview: "見出しの大きさを揃えましたわ", folder: "アプリ"),
            PhoneTanto(id: "radio", name: "いつまじラジオ", status: "running", statusAt: ago(60 * 14), preview: "書き出しは作業者に任せましたわ。終わったらお知らせしますね。", folder: "ポッドキャスト"),
            PhoneTanto(id: "podcast", name: "ポッドキャスト編集", status: "done", statusAt: ago(60 * 40), preview: "書き出しましたわ", folder: "ポッドキャスト"),
            PhoneTanto(id: "slide", name: "スライド", status: "idle", preview: "下書きを10枚にしましたわ"),
        ]
        if folded { s.collapsedFolders = ["アプリ"] }
        s.serverNow = ago(0)
        s.macSeen = ago(8)
        s.convs[openID] = [
            PhoneItem(k: "sep", text: "12/5"),
            PhoneItem(k: "me", text: "写真の読み込み中が真っ白で不安。何か出して"),
            PhoneItem(k: "her", text: "引き継ぎを読みましたわ。灰色の枠を出すよう作業者に頼みますわね。"),
            PhoneItem(k: "tools", count: 2),
            PhoneItem(k: "notice", text: "タスク #3（写真の読み込み中に枠）が終わりました。報告: 直しました。make unit → 52 passed", number: 3),
            PhoneItem(k: "her", text: "PNG で確かめましたわ。枠の色は**灰色**にしましたが、白の方が馴染むかもしれません。\n【確認待ち】灰色と白、どちらにしますか"),
            PhoneItem(k: "me", text: "灰色でいい、出して", phone: true),
            PhoneItem(k: "tools", count: 4, failed: 1),
            PhoneItem(k: "her", text: "灰色のまま TestFlight に出しますわね。"),
        ]
        s.convs[workingID] = [
            PhoneItem(k: "sep", text: "12/5"),
            PhoneItem(k: "me", text: "#44 を書き出して。21分あたりの雑談はカットで", phone: true),
            PhoneItem(k: "her", text: "引き継ぎを読みましたわ。カットの範囲を確かめてから、作業者に書き出しを頼みますわね。"),
            PhoneItem(k: "tools", count: 3),
            PhoneItem(k: "her", text: "書き出しは作業者に任せましたわ。終わったらお知らせしますね。"),
            PhoneItem(k: "working", text: "DaVinci を操作", at: ago(70), running: true),
        ]
        s.requests[openID] = [
            PhoneRequest(id: "r1", clientID: "c1", tantoID: openID, text: "灰色でいい、出して", createdAt: ago(300),
                         pickedAt: ago(297), deliveredAt: ago(297)),
            PhoneRequest(id: "r2", clientID: "c2", tantoID: openID, text: "出したら知らせて", createdAt: ago(20),
                         pickedAt: ago(18), deliveredAt: ago(18)),
        ]
        s.local = [LocalSend(clientID: "c3", tantoID: openID, text: "あと、余白も少し詰めて", created: now)]
        if photos {
            s.local = [LocalSend(clientID: "c3", tantoID: openID, text: "この余白をもう少し詰めて", created: now, attachments: 2)]
            s.setDemoPhotos("c3", [picture(0), picture(1)])
            s.picked[openID] = [PickedPhoto(jpeg: Data(), thumb: picture(2)), PickedPhoto(jpeg: Data(), thumb: picture(3))]
            s.drafts[openID] = "枠の色はこの2枚のどちらか"
        }
        return s
    }

    /// 擬似の写真（画面の切り抜き風の絵。作りもの）
    static func picture(_ n: Int) -> UIImage {
        let size = CGSize(width: 300, height: n % 2 == 0 ? 400 : 300)
        let hues: [CGFloat] = [0.08, 0.55, 0.35, 0.95]
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(hue: hues[n % 4], saturation: 0.25, brightness: 0.97, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(hue: hues[n % 4], saturation: 0.55, brightness: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: 56))
            UIColor.white.setFill()
            for i in 0..<4 {
                let r = CGRect(x: 24, y: 80 + CGFloat(i) * 70, width: size.width - 48, height: 50)
                UIBezierPath(roundedRect: r, cornerRadius: 10).fill()
            }
        }
    }
}
