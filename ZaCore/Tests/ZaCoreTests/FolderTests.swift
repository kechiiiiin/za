import XCTest
@testable import ZaCore

/// 左の一覧のフォルダ（1段）と、担当を外す
final class FolderTests: XCTestCase {
    private func t(_ id: String, _ folder: String? = nil) -> Tanto {
        Tanto(id: id, name: id.uppercased(), workdir: "~/w", rules: ["common.md"], folder: folder)
    }

    // MARK: - 並び

    func testSectionsFollowFolderOrderThenOutside() {
        let list = [t("a"), t("b", "畑"), t("c", "台所"), t("d", "畑"), t("e")]
        let s = FolderRules.sections(list, folders: ["台所", "畑"])
        XCTAssertEqual(s.map(\.folder), ["台所", "畑", nil])
        XCTAssertEqual(s.map { $0.tantos.map(\.id) }, [["c"], ["b", "d"], ["a", "e"]], "フォルダの中は tanto.json の順・外は最後")
    }

    func testFoldersOnlyInTantoJSONComeAfterInFirstAppearanceOrder() {
        let list = [t("a", "物置"), t("b", "畑"), t("c", "物置")]
        XCTAssertEqual(FolderRules.order(tantos: list, folders: ["畑"]), ["畑", "物置"])
        XCTAssertEqual(FolderRules.order(tantos: list, folders: []), ["物置", "畑"], "folders.json が無くても読める")
    }

    func testEmptyFolderStaysAndBlankFolderIsOutside() {
        let list = [t("a", "  "), t("b", " 畑 ")]
        let s = FolderRules.sections(list, folders: ["空き箱", "畑"])
        XCTAssertEqual(s.map(\.folder), ["空き箱", "畑", nil])
        XCTAssertEqual(s[0].tantos, [], "空のフォルダも出す")
        XCTAssertEqual(s[1].tantos.map(\.id), ["b"], "前後の空白は落とす")
        XCTAssertEqual(s[2].tantos.map(\.id), ["a"], "空の名前はフォルダの外")
    }

    func testNoFoldersMeansOneOutsideSection() {
        let s = FolderRules.sections([t("a"), t("b")], folders: [])
        XCTAssertEqual(s, [TantoSection(folder: nil, tantos: [t("a"), t("b")])])
        XCTAssertEqual(FolderRules.sections([], folders: []), [])
    }

    // MARK: - たたんだ見出しの数

    func testCollapsedCounts() {
        // 0 確認待ち・1 動いている（指示役が走っている・タスクが動いている）・2 そのほか
        let groups = [
            TaskRules.group(.waiting("見て"), runningTasks: 0),
            TaskRules.group(.idle, runningTasks: 2),
            TaskRules.group(.running(since: nil), runningTasks: 0),
            TaskRules.group(.done("済", at: nil), runningTasks: 0),
            TaskRules.group(.waiting("こちらも"), runningTasks: 1),
        ]
        XCTAssertEqual(FolderRules.counts(groups), FolderRules.Counts(waiting: 2, running: 2),
                       "確認待ちはタスクが動いていても確認待ちに数える")
        XCTAssertTrue(FolderRules.counts([2, 2]).isEmpty)
    }

    func testNameProblems() {
        XCTAssertNotNil(FolderRules.problem("  ", existing: []))
        XCTAssertNotNil(FolderRules.problem("畑", existing: ["畑"]))
        XCTAssertNil(FolderRules.problem("畑", existing: ["畑"], except: "畑"), "同じ名前への付け直しは通す")
        XCTAssertNotNil(FolderRules.problem(String(repeating: "あ", count: FolderRules.maxName + 1), existing: []))
        XCTAssertNil(FolderRules.problem("物置", existing: ["畑"]))
    }

    // MARK: - tanto.json の読み書き

    private func store(_ json: String) throws -> ConfigStore {
        let s = ConfigStore(dir: J.tempDir())
        try FileManager.default.createDirectory(at: s.dir, withIntermediateDirectories: true)
        try json.write(to: s.tantoURL, atomically: true, encoding: .utf8)
        return s
    }

    private func raw(_ s: ConfigStore) throws -> [[String: Any]] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: s.tantoURL)) as! [[String: Any]]
    }

    /// folder の無い旧形式。知らない項目（extra）も入れておく
    private let legacy = """
    [
      {"id": "niwa", "name": "庭", "workdir": "/tmp", "rules": ["common.md"], "handoff": "notes/庭・引き継ぎ.md", "extra": {"keep": 1}},
      {"id": "kura", "name": "蔵", "workdir": "/tmp", "rules": ["common.md", "_new.md"]}
    ]
    """

    func testLegacyTantoJSONReadsWithoutFolder() throws {
        let s = try store(legacy)
        let list = try s.loadTanto()
        XCTAssertEqual(list.map(\.id), ["niwa", "kura"])
        XCTAssertEqual(list.map(\.folder), [nil, nil])
        XCTAssertEqual(list[0].handoff, "notes/庭・引き継ぎ.md")
        XCTAssertEqual(s.loadFolders(), [], "folders.json が無くても読める")
    }

    func testSetFolderKeepsOtherFields() throws {
        let s = try store(legacy)
        try s.setFolder(tantoID: "niwa", folder: "外回り")
        let r = try raw(s)
        XCTAssertEqual(r[0]["folder"] as? String, "外回り")
        XCTAssertEqual(r[0]["handoff"] as? String, "notes/庭・引き継ぎ.md", "handoff を落とさない")
        XCTAssertEqual((r[0]["extra"] as? [String: Any])?["keep"] as? Int, 1, "座の知らない項目も落とさない")
        XCTAssertEqual(r[1]["rules"] as? [String], ["common.md", "_new.md"])
        XCTAssertNil(r[1]["folder"])
        XCTAssertEqual(s.loadFolders(), ["外回り"])
        XCTAssertEqual(try s.loadTanto().map(\.folder), ["外回り", nil])

        try s.setFolder(tantoID: "niwa", folder: nil)
        XCTAssertNil(try raw(s)[0]["folder"], "フォルダから出すと folder の項目ごと消す")
        XCTAssertEqual(s.loadFolders(), ["外回り"], "空になったフォルダは残る")
        XCTAssertThrowsError(try s.setFolder(tantoID: "nai", folder: "x"))
    }

    func testCreateRenameDeleteFolder() throws {
        let s = try store(legacy)
        try s.createFolder("外回り")
        try s.createFolder("家の中")
        XCTAssertThrowsError(try s.createFolder(" 外回り "), "同じ名前は作れない")
        try s.setFolder(tantoID: "niwa", folder: "外回り")
        try s.setFolder(tantoID: "kura", folder: "外回り")
        XCTAssertEqual(try s.folderOrder(), ["外回り", "家の中"])

        try s.renameFolder("外回り", to: "屋外")
        XCTAssertEqual(try s.folderOrder(), ["屋外", "家の中"], "並びの位置はそのまま")
        XCTAssertEqual(try s.loadTanto().map(\.folder), ["屋外", "屋外"])
        XCTAssertThrowsError(try s.renameFolder("屋外", to: "家の中"), "ほかのフォルダと同じ名前にはできない")

        try s.deleteFolder("屋外")
        XCTAssertEqual(try s.folderOrder(), ["家の中"])
        XCTAssertEqual(try s.loadTanto().map(\.id), ["niwa", "kura"], "担当は消さない")
        XCTAssertEqual(try s.loadTanto().map(\.folder), [nil, nil], "中の担当はフォルダの外へ")
        XCTAssertEqual(try raw(s)[0]["handoff"] as? String, "notes/庭・引き継ぎ.md")
    }

    func testAppendTantoKeepsUnknownFields() throws {
        let s = try store(legacy)
        try s.appendTanto(Tanto(id: "ido", name: "井戸", workdir: "/tmp", rules: ["common.md"]))
        let r = try raw(s)
        XCTAssertEqual(r.map { $0["id"] as? String }, ["niwa", "kura", "ido"])
        XCTAssertNotNil(r[0]["extra"])
        XCTAssertNil(r[2]["folder"], "folder が無ければ書かない")
    }

    // MARK: - 担当を外す

    func testRemoveTanto() throws {
        let s = try store(legacy)
        let state = J.tempDir()
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let jsonl = state.appendingPathComponent("niwa.jsonl")
        try "{}\n".write(to: jsonl, atomically: true, encoding: .utf8)
        try s.setFolder(tantoID: "niwa", folder: "外回り")

        XCTAssertThrowsError(try s.removeTanto(id: "niwa", busy: true)) { e in
            XCTAssertEqual(e as? TantoEditError, .running("庭"))
        }
        XCTAssertEqual(try s.loadTanto().count, 2, "走っている担当は外さない")

        try s.removeTanto(id: "niwa", busy: false)
        XCTAssertEqual(try s.loadTanto().map(\.id), ["kura"])
        XCTAssertEqual(try raw(s)[0]["rules"] as? [String], ["common.md", "_new.md"], "残りの項目は落とさない")
        XCTAssertEqual(try s.folderOrder(), ["外回り"], "最後の1人が抜けたフォルダも残る")
        XCTAssertTrue(FileManager.default.fileExists(atPath: jsonl.path), "状態ファイルは消さない")
        XCTAssertThrowsError(try s.removeTanto(id: "niwa", busy: false)) { e in
            XCTAssertEqual(e as? TantoEditError, .notFound("niwa"))
        }
    }

    // MARK: - 中継

    func testRelayTantoCarriesFolder() throws {
        let r = RelayMirror.tanto(t("a", " 畑 "), state: .idle, runningTasks: 0, transcript: Transcript())
        XCTAssertEqual(r.folder, "畑")
        let d = try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as! [String: Any]
        XCTAssertEqual(d["folder"] as? String, "畑")
        let none = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            RelayMirror.tanto(t("b"), state: .idle, runningTasks: 0, transcript: Transcript()))) as! [String: Any]
        XCTAssertNil(none["folder"], "フォルダの外なら載せない")
    }

    // MARK: - ドラッグでの並べ替え

    private let four = """
    [
      {"id": "a", "name": "A", "workdir": "/tmp", "rules": ["common.md"], "folder": "畑", "handoff": "h.md"},
      {"id": "b", "name": "B", "workdir": "/tmp", "rules": ["common.md"], "folder": "畑"},
      {"id": "c", "name": "C", "workdir": "/tmp", "rules": ["common.md"], "folder": "蔵", "extra": {"keep": 1}},
      {"id": "d", "name": "D", "workdir": "/tmp", "rules": ["common.md"]}
    ]
    """

    private func layout(_ s: ConfigStore) throws -> [String] {
        FolderRules.sections(try s.loadTanto(), folders: s.loadFolders())
            .map { ($0.folder ?? "外") + ":" + $0.tantos.map(\.id).joined() }
    }

    func testPlaceTantoIntoFolderEnd() throws {
        let s = try store(four)
        try s.placeTanto(id: "d", folder: "畑", before: nil)
        XCTAssertEqual(try layout(s), ["畑:abd", "蔵:c"])
        try s.placeTanto(id: "a", folder: "蔵", before: nil)
        XCTAssertEqual(try layout(s), ["畑:bd", "蔵:ca"])
        XCTAssertEqual(try raw(s).first { $0["id"] as? String == "a" }?["handoff"] as? String, "h.md", "handoff を落とさない")
        XCTAssertEqual(s.loadFolders(), ["畑", "蔵"])
    }

    func testPlaceTantoReorderWithinFolder() throws {
        let s = try store(four)
        try s.placeTanto(id: "b", folder: "畑", before: "a")
        XCTAssertEqual(try layout(s), ["畑:ba", "蔵:c", "外:d"])
        try s.placeTanto(id: "b", folder: "畑", before: nil)
        XCTAssertEqual(try layout(s), ["畑:ab", "蔵:c", "外:d"])
        try s.placeTanto(id: "a", folder: "畑", before: "a")
        XCTAssertEqual(try layout(s), ["畑:ab", "蔵:c", "外:d"], "自分の手前は動かない")
    }

    func testPlaceTantoBetweenOthersChangesFolder() throws {
        let s = try store(four)
        try s.placeTanto(id: "d", folder: "畑", before: "b")
        XCTAssertEqual(try layout(s), ["畑:adb", "蔵:c"])
        XCTAssertEqual(try raw(s).first { $0["id"] as? String == "d" }?["folder"] as? String, "畑")
    }

    func testPlaceTantoOutOfFolder() throws {
        let s = try store(four)
        try s.placeTanto(id: "c", folder: nil, before: nil)
        XCTAssertEqual(try layout(s), ["畑:ab", "蔵:", "外:dc"], "空になったフォルダは残る")
        XCTAssertNil(try raw(s).first { $0["id"] as? String == "c" }?["folder"])
        XCTAssertEqual((try raw(s).first { $0["id"] as? String == "c" }?["extra"] as? [String: Any])?["keep"] as? Int, 1)
        try s.placeTanto(id: "a", folder: nil, before: "d")
        XCTAssertEqual(try layout(s), ["畑:b", "蔵:", "外:adc"])
        XCTAssertThrowsError(try s.placeTanto(id: "zzz", folder: nil, before: nil))
    }

    func testPlaceFolderReorders() throws {
        let s = try store(four)
        try s.placeFolder("蔵", before: "畑")
        XCTAssertEqual(s.loadFolders(), ["蔵", "畑"])
        XCTAssertEqual(try layout(s), ["蔵:c", "畑:ab", "外:d"])
        try s.placeFolder("蔵", before: nil)
        XCTAssertEqual(s.loadFolders(), ["畑", "蔵"])
        XCTAssertEqual(try raw(s).count, 4, "担当は動かさない")
        XCTAssertThrowsError(try s.placeFolder("無い", before: nil))
    }
}
