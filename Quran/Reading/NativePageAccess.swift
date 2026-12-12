import SwiftUI

/// One mistake word of a native page: where it is on the page, for tapping and for VoiceOver. A mistake is a word in state 2 (red), 3
/// (masked and underlined), 8 (red and underlined) or 7 (marked correct), whether the eye is on or off.
nonisolated struct MistakeSpot: Equatable {
    var id: String
    /// The word's box in its own space, and the map from there to the view's points (top left origin).
    var box: CGRect
    var toView: CGAffineTransform

    /// The word's box in view points.
    var rect: CGRect { box.applying(toView) }

    /// A word marked correct (7) is still a spot: VoiceOver and Tab reach it, and its popover offers Undo.
    /// Any word read so far can be tapped (to see what was heard); only mistakes are VoiceOver and Tab stops.
    static func isTappable(_ state: Int) -> Bool { isMistake(state) || state == WordRenderState.visible.rawValue || state == WordRenderState.current.rawValue }

    static func isMistake(_ state: Int) -> Bool { state == 2 || state == 3 || state == 8 || state == WordRenderState.fixed.rawValue }

    static func spots(scene s: SVGScene, geo: PageGeometry, states: [String: Int]?) -> [MistakeSpot] {
        guard let crop = geo.content else { return [] }
        return (states ?? [:]).compactMap { id, state -> MistakeSpot? in
            guard isTappable(state), let g = s.groups[id], !g.ops.isEmpty, let box = s.bbox(of: id) else { return nil }
            return MistakeSpot(id: id, box: box, toView: geo.transform(of: g.ops.lowerBound, in: s).concatenating(crop.transform))
        }
    }

    /// The mistake nearest the point, if the point is on a word or within 15% of its larger side around it (the web page's rule).
    static func hit(_ spots: [MistakeSpot], at point: CGPoint) -> MistakeSpot? {
        var best: (spot: MistakeSpot, d: Double)?
        for spot in spots {
            let local = point.applying(spot.toView.inverted())
            let b = spot.box, pad = max(b.width, b.height) * 0.15
            guard local.x >= b.minX - pad, local.x <= b.maxX + pad, local.y >= b.minY - pad, local.y <= b.maxY + pad else { continue }
            let d = hypot(local.x - b.midX, local.y - b.midY)
            if best == nil || d < best!.d { best = (spot, d) }
        }
        return best?.spot
    }
}

/// What a native page's view layer needs to know to answer a tap or VoiceOver: the page's current scene, states and size.
final class NativePageModel {
    var scene: SVGScene?
    var page = 0, opener = false, align = PageGeometry.Align.xMid, phone = false, band: CGFloat = 0
    var states: [String: Int]?
    private let memo = GeometryMemo()

    func spots(size: CGSize, scale: CGFloat) -> [MistakeSpot] {
        guard let scene, size.width > 0, states?.values.contains(where: MistakeSpot.isTappable) == true else { return [] }  // no geometry work on a page nothing was read on
        let geo = memo.geometry(scene: scene, page: page, opener: opener, align: align, size: size, scale: scale, phone: phone, band: band)
        return MistakeSpot.spots(scene: scene, geo: geo, states: states)
    }
}

#if os(macOS)
/// Sits over the page's canvas (click-through): answers taps and holds the VoiceOver / keyboard stops for the page's mistake words, like
/// the old web page did. Its coordinates are the canvas's (top left origin), which is what the popover anchors to.
final class NativePageContainer: NSView {
    let access = MistakeAccessLayer()
    var model = NativePageModel()
    var onMistakeTap: (String, CGRect, NSView) -> Bool = { _, _, _ in false }
    var mistakeSpeech: ((String) -> (title: String, word: String)?)?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // Tab enters the page here, and focus falls back to it when a key goes away: only while the page has keys. Pages mounted off screen
    // (and pages with no mistakes) have none, so Tab never stops on them.
    override var acceptsFirstResponder: Bool { !access.words.isEmpty || access.restoringFocus }
    override var canBecomeKeyView: Bool { !access.words.isEmpty }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    init() {
        super.init(frame: .zero)
        access.autoresizingMask = [.width, .height]
        addSubview(access)
        access.fallbackFocus = self
        access.onLayout = { [weak self] in self?.refreshAccessibility() }
        NativePageRegistry.live.add(self)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() { super.layout(); access.frame = bounds }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    func spots() -> [MistakeSpot] { model.spots(size: bounds.size, scale: scale) }

    /// One real, focusable view per mistake word on screen, laid over the word. Views are reused, and VoiceOver is told only when the set
    /// of words changes.
    func refreshAccessibility() {
        guard mistakeSpeech != nil else { access.show([]); return }
        let words = spots().map { (id: $0.id, rect: $0.rect) }.filter { bounds.intersects($0.rect) && mistakeSpeech?($0.id) != nil }  // never one off screen, nor one nothing can be said of (a marked word's stop mark)
        access.show(words) { [weak self] id, _ in
            MistakeKey(id: id, speech: { [weak self] in self?.mistakeSpeech?(id) }, press: { [weak self] rect in
                guard let self else { return false }
                return self.onMistakeTap(id, rect, self)
            })
        }
    }
}

/// The live native pages, for the tap layer above them (it takes every click, so a click on a red word is forwarded here).
enum NativePageRegistry {
    static let live = NSHashTable<NativePageContainer>.weakObjects()

    /// Is the point (default: the mouse now) over a red word on any page of `window` (nil: any window)? If so reports it to that page's `onMistakeTap` and calls
    /// `completion(true)`; otherwise `completion(false)`.
    @MainActor static func hitTestMistake(in only: NSWindow? = nil, atWindowPoint windowPoint: NSPoint? = nil, completion: @escaping (Bool) -> Void) {
        for view in live.allObjects {
            guard let window = view.window, only == nil || window === only, !view.isHiddenOrHasHiddenAncestor else { continue }
            let p = view.convert(windowPoint ?? window.mouseLocationOutsideOfEventStream, from: nil)
            guard view.bounds.contains(p), let spot = MistakeSpot.hit(view.spots(), at: p), view.onMistakeTap(spot.id, spot.rect, view) else { continue }
            return completion(true)
        }
        completion(false)
    }
}

/// Puts a `NativePageContainer` over the canvas and keeps it up to date.
struct NativePageAccessLayer: NSViewRepresentable {
    var scene: SVGScene?
    var page: Int
    var opener: Bool
    var align: PageGeometry.Align
    var states: [String: Int]?
    var phone = false
    var band: CGFloat = 0
    var onMistakeTap: (String, CGRect, NSView) -> Bool
    var mistakeSpeech: ((String) -> (title: String, word: String)?)?

    func makeNSView(context: Context) -> NativePageContainer { NativePageContainer() }

    func updateNSView(_ v: NativePageContainer, context: Context) {
        let changed = v.model.states != states || v.model.scene == nil && scene != nil || (v.mistakeSpeech == nil) != (mistakeSpeech == nil)
        v.model.scene = scene; v.model.page = page; v.model.opener = opener; v.model.align = align; v.model.states = states; v.model.phone = phone; v.model.band = band
        v.onMistakeTap = onMistakeTap
        v.mistakeSpeech = mistakeSpeech
        if changed { DispatchQueue.main.async { v.refreshAccessibility() } }  // after this update, which is when the model is current
    }
}
#else
/// Sits over the page's canvas (touch-through): holds the VoiceOver stops for the page's mistake words and answers `NativePageRegistry`'s
/// taps. Its coordinates are the canvas's (top left origin), which is what the popover anchors to.
final class NativePageContainer: UIView {
    var model = NativePageModel()
    var onMistakeTap: (String, CGRect, UIView) -> Bool = { _, _, _ in false }
    var mistakeSpeech: ((String) -> (title: String, word: String)?)?
    private var shown: [(id: String, rect: CGRect)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false  // the tap layer above takes every touch and asks the registry
        NativePageRegistry.live.add(self)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() { super.layoutSubviews(); refreshAccessibility() }

    func spots() -> [MistakeSpot] { model.spots(size: bounds.size, scale: traitCollection.displayScale) }

    /// One accessibility element per mistake word on screen, laid over the word.
    func refreshAccessibility() {
        guard mistakeSpeech != nil else { shown = []; accessibilityElements = nil; return }
        let words = spots().map { (id: $0.id, rect: $0.rect) }.filter { bounds.intersects($0.rect) && mistakeSpeech?($0.id) != nil }
        guard words.map(\.id) != shown.map(\.id) || words.map(\.rect) != shown.map(\.rect) else { return }
        shown = words
        accessibilityElements = words.map { word in
            let e = MistakeElement(accessibilityContainer: self)
            e.accessibilityFrameInContainerSpace = word.rect
            e.accessibilityLabel = mistakeSpeech?(word.id)?.title
            e.accessibilityValue = mistakeSpeech?(word.id)?.word
            e.accessibilityTraits = .button
            e.press = { [weak self] in
                guard let self else { return false }
                return self.onMistakeTap(word.id, word.rect, self)
            }
            return e
        }
    }
}

private extension UIView {
    /// Not hidden itself or through an ancestor, and not faded out: a page mounted off screen never takes a tap.
    var isVisibleOnScreen: Bool {
        var v: UIView? = self
        while let view = v { if view.isHidden || view.alpha < 0.01 { return false }; v = view.superview }
        return true
    }
}

private final class MistakeElement: UIAccessibilityElement {
    var press: () -> Bool = { false }
    override func accessibilityActivate() -> Bool { press() }
}

/// The live native pages, for the tap layer above them (it takes every touch, so a tap on a red word is forwarded here).
enum NativePageRegistry {
    static let live = NSHashTable<NativePageContainer>.weakObjects()

    /// Is the window point over a red word on any visible page? If so reports it to that page's `onMistakeTap` and calls `completion(true)`.
    @MainActor static func hitTestMistake(atWindowPoint windowPoint: CGPoint, completion: @escaping (Bool) -> Void) {
        for view in live.allObjects {
            guard view.window != nil, view.isVisibleOnScreen else { continue }
            let p = view.convert(windowPoint, from: nil)
            guard view.bounds.contains(p), let spot = MistakeSpot.hit(view.spots(), at: p), view.onMistakeTap(spot.id, spot.rect, view) else { continue }
            return completion(true)
        }
        completion(false)
    }
}

/// Puts a `NativePageContainer` over the canvas and keeps it up to date.
struct NativePageAccessLayer: UIViewRepresentable {
    var scene: SVGScene?
    var page: Int
    var opener: Bool
    var align: PageGeometry.Align
    var states: [String: Int]?
    var phone = false
    var band: CGFloat = 0
    var onMistakeTap: (String, CGRect, UIView) -> Bool
    var mistakeSpeech: ((String) -> (title: String, word: String)?)?

    func makeUIView(context: Context) -> NativePageContainer { NativePageContainer() }

    func updateUIView(_ v: NativePageContainer, context: Context) {
        let changed = v.model.states != states || v.model.scene == nil && scene != nil || (v.mistakeSpeech == nil) != (mistakeSpeech == nil)
        v.model.scene = scene; v.model.page = page; v.model.opener = opener; v.model.align = align; v.model.states = states; v.model.phone = phone; v.model.band = band
        v.onMistakeTap = onMistakeTap
        v.mistakeSpeech = mistakeSpeech
        if changed { DispatchQueue.main.async { v.refreshAccessibility() } }
    }
}
#endif
