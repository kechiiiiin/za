import SwiftUI
import AppKit
import ZaCore

// MARK: - 依頼の欄

/// クリップボード／ドラッグの中から、画像ファイルの URL だけを取り出す
func imageFileURLs(in pb: NSPasteboard) -> [URL] {
    guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return [] }
    return urls.filter { MessageAttachments.isImageFile($0) }
}

/// クリップボードの画像（ファイルではなく画像そのもの。⌘⌃⇧4 のスクショなど）。
/// png → tiff → NSImage が読める型（heic・jpeg など）の順に探す。文字も載っていれば（ブラウザで画像の
/// コピーなど）文字の貼り付けを優先して nil
func pastedImageData(in pb: NSPasteboard) -> Data? {
    if pb.string(forType: .string) != nil { return nil }
    if let d = pb.data(forType: .png) ?? pb.data(forType: .tiff) { return d }
    guard pb.canReadObject(forClasses: [NSImage.self], options: nil),
          let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation else { return nil }
    return tiff
}

/// pastedImageData が画像を返すか（中身は読まずに型だけで見る。メニューの検証で何度も呼ばれるため）
func pasteboardHasImage(_ pb: NSPasteboard) -> Bool {
    guard pb.availableType(from: [.string]) == nil else { return false }
    return pb.availableType(from: [.png, .tiff]) != nil || pb.canReadObject(forClasses: [NSImage.self], options: nil)
}

/// ⌘Enter で送る・変換中（marked text）の Enter では送らない・画像の貼り付け／ドロップを添付にする。
///
/// 平文の NSTextView（isRichText = false・importsGraphics = false）は readablePasteboardTypes に
/// png・tiff を含まないので、クリップボードが画像だけのとき「ペースト」のメニュー項目を無効にする。
/// ⌘V はメニューの項目から届くため、無効のままだと paste(_:) が呼ばれず画像を貼れなかった。
/// 画像があるときは項目を有効にする（validateMenuItem・validateUserInterfaceItem）。
final class ComposerTextView: NSTextView {
    var onSend: (() -> Void)?
    var onPasteImage: ((Data) -> Void)?
    var onPasteImageFiles: (([URL]) -> Void)?
    var onDragHover: ((Bool) -> Void)?
    var placeholder = ""

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let command = event.modifierFlags.contains(.command)
        if ComposerPolicy.shouldSend(isReturn: isReturn, command: command, hasMarkedText: hasMarkedText()) {
            onSend?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘Enter はメニューより先にここで受ける（変換中は IME に任せる）
        if window?.firstResponder === self, event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.contains(.command), !hasMarkedText() {
            if ComposerPolicy.shouldSend(isReturn: true, command: true, hasMarkedText: hasMarkedText()) { onSend?() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        let imageFiles = imageFileURLs(in: pb)
        if !imageFiles.isEmpty {
            onPasteImageFiles?(imageFiles)
            return
        }
        if let data = pastedImageData(in: pb) {
            onPasteImage?(data)
            return
        }
        super.paste(sender)
    }

    /// 画像だけのクリップボードでも「ペースト」を有効にする（既定では平文の欄は画像を読めないとして無効になる）
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)), canPasteImage { return true }
        return super.validateMenuItem(menuItem)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), canPasteImage { return true }
        return super.validateUserInterfaceItem(item)
    }

    private var canPasteImage: Bool {
        isEditable && pasteboardHasImage(.general)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !imageFileURLs(in: sender.draggingPasteboard).isEmpty {
            onDragHover?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !imageFileURLs(in: sender.draggingPasteboard).isEmpty { return .copy }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragHover?(false)
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = imageFileURLs(in: sender.draggingPasteboard)
        onDragHover?(false)
        if !files.isEmpty {
            onPasteImageFiles?(files)
            return true
        }
        return super.performDragOperation(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !hasMarkedText() && !placeholder.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 13 * ZaFont.shared.scale),
                                                        .foregroundColor: NSColor(hex: 0xaaaaaa)]
            let inset = textContainerInset
            let pad = textContainer?.lineFragmentPadding ?? 5
            (placeholder as NSString).draw(at: NSPoint(x: inset.width + pad, y: inset.height), withAttributes: attrs)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var focusToken: String
    var onSend: () -> Void
    var onPasteImage: (Data) -> Void
    var onPasteImageFiles: ([URL]) -> Void = { _ in }
    var onDragHover: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let tv = ComposerTextView()
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.font = NSFont.systemFont(ofSize: 13 * ZaFont.shared.scale)
        tv.textColor = NSColor(hex: 0x222222)
        tv.backgroundColor = .clear
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 6, height: 8)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.registerForDraggedTypes(tv.registeredDraggedTypes + [.fileURL])
        scroll.documentView = tv
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? ComposerTextView else { return }
        tv.onSend = onSend
        tv.onPasteImage = onPasteImage
        tv.onPasteImageFiles = onPasteImageFiles
        tv.onDragHover = onDragHover
        if context.coordinator.lastScale != ZaFont.shared.scale {
            context.coordinator.lastScale = ZaFont.shared.scale
            tv.font = NSFont.systemFont(ofSize: 13 * ZaFont.shared.scale)
            tv.needsDisplay = true
        }
        if tv.placeholder != placeholder { tv.placeholder = placeholder; tv.needsDisplay = true }
        if tv.string != text && !tv.hasMarkedText() {
            tv.string = text
            context.coordinator.measure(tv)
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        weak var textView: ComposerTextView?
        var lastFocusToken = ""
        var lastScale: CGFloat = ZaFont.shared.scale
        init(_ p: ComposerField) { parent = p }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
            measure(tv)
        }

        func measure(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let h = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
            let clamped = min(160, max(40, ceil(h)))
            if abs(clamped - parent.height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = clamped }
            }
        }
    }
}

// MARK: - メモ帳のエディタ

final class MarkdownTextView: NSTextView {
    var onLink: ((String) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let p = convert(event.locationInWindow, from: nil)
            let i = characterIndexForInsertion(at: p)
            if let raw = Vault.link(at: i, in: string) ?? Vault.link(at: max(0, i - 1), in: string) {
                onLink?(raw)
                return
            }
        }
        super.mouseDown(with: event)
    }
}

enum MarkdownStyle {
    static var size: CGFloat { 14 * ZaFont.shared.scale }
    static var base: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        let lineHeight = 26 * ZaFont.shared.scale
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        return [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor(hex: 0x222222), .paragraphStyle: p]
    }

    static func apply(_ storage: NSTextStorage, flash: [Int]) {
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(base, range: full)
        for s in MarkdownHighlighter.spans(storage.string) {
            guard NSMaxRange(s.range) <= storage.length else { continue }
            switch s.kind {
            case .frontmatter: storage.addAttribute(.foregroundColor, value: NSColor(hex: 0xa5a5a5), range: s.range)
            case .heading(let l):
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: l == 1 ? .heavy : .bold), range: s.range)
            case .marker: storage.addAttribute(.foregroundColor, value: NSColor(hex: 0xc9c9c9), range: s.range)
            case .bold: storage.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: .bold), range: s.range)
            case .link: storage.addAttribute(.foregroundColor, value: NSColor(hex: 0x2563eb), range: s.range)
            case .image:
                storage.addAttribute(.foregroundColor, value: NSColor(hex: 0x8a6d3b), range: s.range)
                storage.addAttribute(.backgroundColor, value: NSColor(hex: 0xfbf4e6), range: s.range)
            }
        }
        if !flash.isEmpty {
            let ns = storage.string as NSString
            var line = 0, loc = 0
            while loc < ns.length {
                let r = ns.lineRange(for: NSRange(location: loc, length: 0))
                if flash.contains(line) { storage.addAttribute(.backgroundColor, value: NSColor(hex: 0xfff3b8), range: r) }
                line += 1
                loc = NSMaxRange(r)
            }
        }
        storage.endEditing()
    }
}

struct MarkdownEditor: NSViewRepresentable {
    var text: String
    var generation: Int
    var flash: [Int]
    var onEdit: (String) -> Void
    var onLink: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let tv = MarkdownTextView()
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.insertionPointColor = NSColor(hex: 0xb5651d)
        tv.textContainerInset = NSSize(width: 0, height: 4)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.typingAttributes = MarkdownStyle.base
        tv.delegate = context.coordinator
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? MarkdownTextView else { return }
        tv.onLink = onLink
        let c = context.coordinator
        let scaleChanged = c.lastScale != ZaFont.shared.scale
        if c.generation != generation || scaleChanged {
            c.generation = generation
            c.lastScale = ZaFont.shared.scale
            if tv.string != text {
                let sel = tv.selectedRange()
                tv.string = text
                tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
            }
            tv.typingAttributes = MarkdownStyle.base
            c.flash = flash
            if let s = tv.textStorage { MarkdownStyle.apply(s, flash: flash) }
        } else if c.flash != flash {
            c.flash = flash
            if let s = tv.textStorage, !tv.hasMarkedText() { MarkdownStyle.apply(s, flash: flash) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        var generation = -1
        var flash: [Int] = []
        var lastScale: CGFloat = ZaFont.shared.scale
        init(_ p: MarkdownEditor) { parent = p }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            if !tv.hasMarkedText(), let s = tv.textStorage {
                let sel = tv.selectedRanges
                MarkdownStyle.apply(s, flash: [])
                tv.selectedRanges = sel
                tv.typingAttributes = MarkdownStyle.base
            }
            parent.onEdit(tv.string)
        }
    }
}
