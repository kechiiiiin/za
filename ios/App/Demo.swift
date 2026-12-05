import Foundation

/// make snap の擬似データ（画面の絵「座 iPhone 版の画面」と同じ中身。作りもの）
enum Demo {
    static let openID = "kakera-cho"

    @MainActor
    static func store() -> Store {
        let s = Store(api: nil, demo: true)
        let now = Date()
        func ago(_ sec: TimeInterval) -> String { ISO.format(now.addingTimeInterval(-sec)) }
        s.tantos = [
            PhoneTanto(id: "kakera-cho", name: "かけら帳", status: "waiting", preview: "【確認待ち】写真の枠は灰色と白どちらにしますか"),
            PhoneTanto(id: "za", name: "座", status: "running", statusAt: ago(180), preview: "タスク #4 にしましたわ（文字の大きさ）", tasks: 1),
            PhoneTanto(id: "radio", name: "いつまじラジオ", status: "done", statusAt: ago(3600 * 1.5), preview: "#44 のタイトル案を3つ出しましたわ"),
            PhoneTanto(id: "tayori", name: "便り", status: "idle", preview: "見出しの大きさを揃えましたわ"),
        ]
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
        s.requests[openID] = [
            PhoneRequest(id: "r1", clientID: "c1", tantoID: openID, text: "灰色でいい、出して", createdAt: ago(300),
                         pickedAt: ago(297), deliveredAt: ago(297)),
            PhoneRequest(id: "r2", clientID: "c2", tantoID: openID, text: "出したら知らせて", createdAt: ago(20),
                         pickedAt: ago(18), deliveredAt: ago(18)),
        ]
        s.local = [LocalSend(clientID: "c3", tantoID: openID, text: "あと、余白も少し詰めて", created: now)]
        return s
    }
}
