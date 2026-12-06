#if os(macOS)
import AppKit

/// Transparent and click-through (never takes a mouse event); holds one `MistakeKey` per mistake word on screen.
final class MistakeAccessLayer: NSView {
    var onLayout: (() -> Void)?
    /// Where keyboard focus goes when the key that had it goes away and no other key is left.
    weak var fallbackFocus: NSView?
    /// True only while `show` hands focus back to `fallbackFocus`.
    private(set) var restoringFocus = false
    private var keys: [String: MistakeKey] = [:]
    override var isFlipped: Bool { true }  // the page's client coordinates
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func layout() { super.layout(); onLayout?() }

    /// In Tab order, which is reading order.
    var words: [MistakeKey] { subviews.compactMap { $0 as? MistakeKey } }

    /// Reading order: rows top to bottom, within a row right to left (the page is always right to left).
    static func readingOrder(_ a: [(id: String, rect: CGRect)]) -> [(id: String, rect: CGRect)] {
        var rows: [[(id: String, rect: CGRect)]] = []
        for w in a.sorted(by: { $0.rect.midY < $1.rect.midY }) {
            if let first = rows.last?.first, w.rect.midY - first.rect.midY < first.rect.height / 2 { rows[rows.count - 1].append(w) } else { rows.append([w]) }
        }
        return rows.flatMap { $0.sorted { $0.rect.midX > $1.rect.midX } }
    }

    private final class WeakView { weak var view: NSView?; init(_ v: NSView?) { view = v } }
    /// The page's own `nextKeyView` from before the chain was spliced in (nil is a value too), put back when it empties.
    private var original: WeakView?

    /// The first key-view candidate after this layer in view-hierarchy order (what AppKit's default loop would reach next).
    private func nextFocusableInHierarchy() -> NSView? {
        func first(in v: NSView) -> NSView? {
            if v.isHidden || v is MistakeKey { return nil }
            if v.canBecomeKeyView { return v }
            return v.subviews.lazy.compactMap(first).first
        }
        var node: NSView = self
        while let parent = node.superview {
            if let i = parent.subviews.firstIndex(of: node), let found = parent.subviews[(i + 1)...].lazy.compactMap(first).first { return found }
            node = parent
        }
        return nil
    }

    /// Tab follows the window's key-view loop, not subview order: chain the keys in reading order and splice the chain
    /// between the page (which Tab enters it from) and the view that followed the page, both ways. Run again on every
    /// refresh, so the tail follows whatever follows now.
    private func linkKeyLoop(_ ordered: [MistakeKey]) {
        guard let page = fallbackFocus else { return }
        // The page's own link, if it is not one of ours: first time, or set from elsewhere while the chain was up.
        func capture() { if original == nil || !(page.nextKeyView is MistakeKey) { original = WeakView(page.nextKeyView) } }
        // Where the page led before, if that view is still on screen, else the next focusable view after the layer.
        func following() -> NSView? { original?.view.flatMap { $0.window != nil && !$0.isHidden ? $0 : nil } ?? nextFocusableInHierarchy() }
        guard let first = ordered.first else {
            // Put the page's link back (a hidden or gone view becomes the next focusable one), unless something else has set
            // its own meanwhile: then that stays.
            if let original, page.nextKeyView == nil || page.nextKeyView is MistakeKey {
                page.nextKeyView = original.view == nil ? nil : following()
            }
            original = nil
            return
        }
        capture()
        let tail = following()
        page.nextKeyView = first
        for (i, key) in ordered.enumerated() { key.nextKeyView = i + 1 < ordered.count ? ordered[i + 1] : tail }
    }

    /// Brings the keys to `words`: existing ones keep their view (and focus), only gone or new words change the set.
    func show(_ words: [(id: String, rect: CGRect)], make: ((String, CGRect) -> MistakeKey)? = nil) {
        var changed = false
        let before = self.words
        let focused = before.firstIndex { $0 === window?.firstResponder }
        for id in keys.keys where !words.contains(where: { $0.id == id }) {
            keys[id]?.removeFromSuperview(); keys[id] = nil; changed = true
        }
        for (id, rect) in words {
            if let key = keys[id] {
                if key.frame != rect { key.frame = rect; key.noteFocusRingMaskChanged() }
            } else if let make {
                let key = make(id, rect)
                key.frame = rect
                addSubview(key)
                keys[id] = key
                changed = true
            }
        }
        let ordered = Self.readingOrder(words).compactMap { keys[$0.id] }
        if ordered.map(ObjectIdentifier.init) != self.words.map(ObjectIdentifier.init) { subviews = ordered }
        linkKeyLoop(ordered)
        if let focused, !ordered.contains(where: { $0 === window?.firstResponder }) {
            // Focus goes to the nearest key that is left in reading order: the next one, else the previous one, else the page.
            let alive = { (k: MistakeKey) in ordered.contains { $0 === k } }
            let heir = before[(focused + 1)...].first(where: alive) ?? before[..<focused].last(where: alive)
            restoringFocus = true; defer { restoringFocus = false }  // the page refuses focus once it has no keys, except to take it back now
            window?.makeFirstResponder(heir ?? fallbackFocus)
        }
        if changed { NSAccessibility.post(element: self, notification: .layoutChanged) }
    }
}

/// A mistake word as a control: a keyboard stop with a focus ring, a VoiceOver button, Space or Return opens the popover.
final class MistakeKey: NSView {
    let wordID: String
    private let speech: () -> (title: String, word: String)?
    /// Gets the key's current frame, so the popover anchors where the word is now.
    private let press: (CGRect) -> Bool
    init(id: String, speech: @escaping () -> (title: String, word: String)?, press: @escaping (CGRect) -> Bool) {
        wordID = id
        self.speech = speech
        self.press = press
        super.init(frame: .zero)
        focusRingType = .exterior
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: -2, dy: -2), xRadius: 4, yRadius: 4).fill() }
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        if plain, !event.isARepeat, [" ", "\r"].contains(event.charactersIgnoringModifiers) { _ = press(frame) } else { super.keyDown(with: event) }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { speech()?.title }
    override func accessibilityValue() -> Any? { speech()?.word }
    override func accessibilityPerformPress() -> Bool { press(frame) }
}
#endif
