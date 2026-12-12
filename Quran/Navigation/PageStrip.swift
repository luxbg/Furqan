import SwiftUI

/// Whether the strip is up (#205). It comes and goes with the bar: a tap on the page.
nonisolated enum PageStripVisibility {
    /// What a tap on the page does. The bar is up at launch without the strip, so that first tap brings the strip; from then
    /// on both go and come together. Where the strip may not show (reciting, an overlay) the tap is the bar's alone.
    static func tap(barVisible: Bool, stripUp: Bool, allowed: Bool) -> (togglesBar: Bool, stripUp: Bool) {
        guard allowed else { return (true, false) }
        if barVisible && !stripUp { return (false, true) }
        return (true, !barVisible)
    }
}

/// Where the strip is, in pages, for the spread on screen and how far the page has been dragged or is still sliding. The
/// strip is placed from this one number, so it moves with the page: under the finger, and on the same spring after it.
nonisolated enum PageStripSync {
    /// `dragOffset` is the page's own offset in points over a spread `width` wide. A swap carries it over (the page is
    /// `step` further on and the offset a width behind), so this does not move at the swap, only as the page slides.
    static func position(rightPage: Int, step: Int, dragOffset: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return CGFloat(rightPage) }
        return CGFloat(rightPage) + CGFloat(step) * dragOffset / width
    }

    /// The pages lit for a position: the spread (or page) it is nearest to.
    static func lit(position: CGFloat, step: Int) -> [Int] {
        let last = PageIndex.pageCount
        if step == 1 { return [min(max(Int(position.rounded()), 1), last)] }
        let right = min(max(2 * Int(((position - 1) / 2).rounded()) + 1, 1), last - 1)
        return [right, right + 1]
    }

    /// The page under the middle.
    static func nearest(centre: CGFloat) -> Int { min(max(Int(centre.rounded()), 1), PageIndex.pageCount) }

    /// Keeps the middle between the first and the last page.
    static func clamped(browse: CGFloat, position: CGFloat) -> CGFloat {
        min(max(browse, 1 - position), CGFloat(PageIndex.pageCount) - position)
    }
}

/// The bottom of the reading screen: where you are, then Go to, the pages, and the way back after a jump.
struct PageStripDock: View {
    /// The page on screen (the right one of a spread): where Go to opens.
    let page: Int
    /// Where the strip is centred, in pages; see `PageStripSync`.
    let position: CGFloat
    /// 1 for a page, 2 for a spread.
    let step: Int
    /// Where a jump left from; nil hides the button.
    let returnPage: Int?
    let go: (Int) -> Void
    let goBack: () -> Void
    /// How far the strip has been browsed from the page, in pages. The page stays where it is until a page is tapped.
    var browse: Binding<CGFloat> = .constant(0)
    /// Hidden, never removed: a strip built as it appears shows page 604 for its first frames.
    var visible = true

    var index: PageIndex = .shared
    var digits: DigitStyle = AppSettings.shared.digitStyle

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsIndex = false

    static let maxWidth: CGFloat = 640

    private var text: PageStripText {
        PageStripText(language: locale.language.languageCode?.identifier == "ar" ? .arabic : .english, digits: digits)
    }

    var body: some View {
        let text = text
        VStack(spacing: 8) {
            PageStripCaption(centre: position + browse.wrappedValue, text: text, index: index)
            HStack(spacing: 10) {
                RoundIconButton(systemImage: "list.bullet", label: "Go to") { showsIndex = true }
                    .indexPresentation(isPresented: $showsIndex) {
                        GoToView(page: page, index: index, digits: digits, close: { showsIndex = false }) { target in
                            showsIndex = false
                            go(target)
                        }
                        .appLanguage()
                    }
                PageStrip(position: position, browse: browse.wrappedValue, step: step, text: text, index: index, go: go) { browse.wrappedValue = $0 }
                if let returnPage {
                    RoundIconButton(label: "Back", help: "Back to the page you came from", glyph: {
                        VStack(spacing: 1) {
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 15, weight: .semibold))
                            Text(verbatim: text.pageDigits(returnPage)).font(.system(size: 11, weight: .bold))
                        }
                    }, action: goBack)
                    .accessibilityValue(Text(verbatim: text.s("Page \(text.num(returnPage))")))
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: Self.maxWidth)
        // The bar's own fade, as one layer.
        .compositingGroup()
        .opacity(visible ? 1 : 0)
        .disabled(!visible)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: visible)
        .onChange(of: visible) { if !visible { showsIndex = false } }
    }
}

/// Where you are, named from the page under the middle of the strip as it moves.
private struct PageStripCaption: View, Animatable {
    var centre: CGFloat
    let text: PageStripText
    let index: PageIndex

    var animatableData: CGFloat {
        get { centre }
        set { centre = newValue }
    }

    var body: some View {
        let words = text.caption(page: PageStripSync.nearest(centre: centre), index: index)
        Text("\(Text(verbatim: words.surah).fontWeight(.semibold).foregroundStyle(Theme.text))\(Text(verbatim: "  ·  " + words.rest).foregroundStyle(Theme.textSecondary))")
            .font(.system(size: 13))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 14)
            .frame(minHeight: 30)
            .background(Capsule().fill(Theme.surface.opacity(0.96)).shadow(color: Theme.floatingShadow, radius: 10, y: 6))
            .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(words.surah), \(words.rest)"))
    }
}

/// The pages in a capsule, right to left as a mushaf is, in both languages. Not a scroll view: each thumbnail is placed from
/// `position` and `browse`, which SwiftUI animates, so the strip keeps to the page's own motion frame by frame.
struct PageStrip: View, Animatable {
    var position: CGFloat
    var browse: CGFloat
    let step: Int
    let text: PageStripText
    let index: PageIndex
    let go: (Int) -> Void
    let setBrowse: (CGFloat) -> Void

    static let height: CGFloat = 60
    static let pitch: CGFloat = PageThumbnail.size.width + 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragFrom: CGFloat?
    @State private var dragged = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(position, browse) }
        set { (position, browse) = (newValue.first, newValue.second) }
    }

    var body: some View {
        let centre = position + browse
        let mid = centre + CGFloat(step - 1) / 2  // a spread's middle lies between its two pages
        let lit = PageStripSync.lit(position: centre, step: step)  // the highlight stays in the middle; the pages under it change
        GeometryReader { geometry in
            let reach = Int((geometry.size.width / 2 / Self.pitch).rounded(.up)) + 3  // a few past the ends, so none arrives in view
            let middle = PageStripSync.nearest(centre: centre)
            ZStack {
                ForEach(max(1, middle - reach)...min(PageIndex.pageCount, middle + reach), id: \.self) { page in
                    let x = (mid - CGFloat(page)) * Self.pitch
                    thumbnail(page, lit: lit.contains(page))
                        // The mushaf runs right to left: higher pages lie to the left.
                        .offset(x: x)
                        // A clip does not clip clicks: a thumbnail out of view would take the buttons' clicks beside the strip.
                        .allowsHitTesting(abs(x) <= geometry.size.width / 2 - Self.pitch / 2)
                }
                highlight(lit)
            }
            .frame(width: geometry.size.width, height: Self.height)
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                                     .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .padding(.horizontal, 6)
        .frame(height: Self.height)
        .environment(\.layoutDirection, .leftToRight)
        .clipShape(Capsule())
        .background(Capsule().fill(Theme.surface.opacity(0.96)).shadow(color: Theme.floatingShadow, radius: 15, y: 10))
        .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
        .simultaneousGesture(browsing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Pages"))
    }

    private func thumbnail(_ page: Int, lit: Bool) -> some View {
        Button {
            guard !dragged else { return }  // a drag that ends over a thumbnail is not a tap on it
            go(page)
        } label: {
            PageThumbnail(marks: index.marks(page: page), number: nil)
                .frame(width: PageThumbnail.size.width, height: Self.height)
                .contentShape(Rectangle().inset(by: -(Self.pitch - PageThumbnail.size.width) / 2))
        }
        .buttonStyle(ThumbnailButtonStyle())
        .accessibilityLabel(Text(verbatim: text.thumbnailLabel(page: page, index: index)))
        .accessibilityAddTraits(lit ? .isSelected : [])
    }

    /// The lit page or spread, fixed in the middle while the thumbnails slide under it.
    private func highlight(_ lit: [Int]) -> some View {
        let width = CGFloat(step - 1) * Self.pitch + PageThumbnail.size.width
        return ZStack {
            RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.goldInk, lineWidth: 2)
                .frame(width: width + 4, height: PageThumbnail.size.height + 4)
            ForEach(lit, id: \.self) { page in
                Text(verbatim: text.pageDigits(page))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.onGold)
                    .minimumScaleFactor(0.8)
                    .frame(width: PageThumbnail.size.width, height: PageThumbnail.tabHeight)
                    .background(UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6).fill(Theme.gold))
                    .offset(x: (CGFloat(lit[0]) + CGFloat(step - 1) / 2 - CGFloat(page)) * Self.pitch,
                            y: (PageThumbnail.size.height - PageThumbnail.tabHeight) / 2)
            }
        }
        .allowsHitTesting(false)
    }

    /// Dragging the strip browses it: the page stays until a page is tapped.
    private var browsing: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                dragged = true
                let from = dragFrom ?? browse
                dragFrom = from
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { setBrowse(PageStripSync.clamped(browse: from + value.translation.width / Self.pitch, position: position)) }
            }
            .onEnded { value in
                let from = dragFrom ?? browse
                dragFrom = nil
                // The page under the middle opens where the strip would come to rest.
                go(PageStripSync.nearest(centre: position + PageStripSync.clamped(browse: from + value.predictedEndTranslation.width / Self.pitch, position: position)))
                Task { @MainActor in dragged = false }  // after the button has seen the release
            }
    }
}

private struct ThumbnailButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .brightness(hovering ? 0.08 : 0)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

private extension View {
    /// The index: a popover from its button on a Mac and an iPad, a sheet on a phone.
    @ViewBuilder func indexPresentation(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
        if PhoneLayout.isPhone {
            sheet(isPresented: isPresented) { content().presentationDetents([.large]).presentationDragIndicator(.visible) }
        } else {
            popover(isPresented: isPresented, arrowEdge: .top) { content().frame(width: 360, height: 480) }
        }
    }
}
