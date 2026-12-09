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

/// The bottom of the reading screen: where you are, then Go to, the pages, and the way back after a jump.
struct PageStripDock: View {
    /// The page on screen (the right one of a spread) and every page on screen.
    let page: Int
    let shown: [Int]
    /// Where a jump left from; nil hides the button.
    let returnPage: Int?
    let go: (Int) -> Void
    let goBack: () -> Void
    /// Hidden, never removed: a strip built as it appears shows page 604 for its first frames.
    var visible = true

    var index: PageIndex = .shared
    var digits: DigitStyle = AppSettings.shared.digitStyle

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The page under the middle of the strip, which the label names.
    @State private var centred: Int?
    @State private var showsIndex = false

    static let maxWidth: CGFloat = 640
    private static let side: CGFloat = RoundIconKind.secondary.size

    private var text: PageStripText {
        PageStripText(language: locale.language.languageCode?.identifier == "ar" ? .arabic : .english, digits: digits)
    }

    var body: some View {
        let text = text
        VStack(spacing: 8) {
            caption(text)
            HStack(spacing: 10) {
                RoundIconButton(systemImage: "list.bullet", label: "Go to") { showsIndex = true }
                    .indexPresentation(isPresented: $showsIndex) {
                        GoToView(page: page, index: index, digits: digits, close: { showsIndex = false }) { target in
                            showsIndex = false
                            go(target)
                        }
                        .appLanguage()
                    }
                PageStrip(page: page, shown: shown, visible: visible, centred: $centred, text: text, index: index, go: go)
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

    private func caption(_ text: PageStripText) -> some View {
        let words = text.caption(page: centred ?? page, index: index)
        return Text("\(Text(verbatim: words.surah).fontWeight(.semibold).foregroundStyle(Theme.text))\(Text(verbatim: "  ·  " + words.rest).foregroundStyle(Theme.textSecondary))")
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

/// All 604 pages in a capsule, right to left as a mushaf is, in both languages.
struct PageStrip: View {
    let page: Int
    let shown: [Int]
    let visible: Bool
    @Binding var centred: Int?
    let text: PageStripText
    let index: PageIndex
    let go: (Int) -> Void

    static let height: CGFloat = 60
    private static let spacing: CGFloat = 8
    private static let order = Array((1...PageIndex.pageCount).reversed())

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Self.spacing) {
                        ForEach(Self.order, id: \.self) { p in
                            Button { go(p) } label: {
                                PageThumbnail(marks: index.marks(page: p), number: shown.contains(p) ? text.pageDigits(p) : nil)
                                    .frame(width: PageThumbnail.size.width, height: Self.height)
                                    .contentShape(Rectangle().inset(by: -Self.spacing / 2))
                            }
                            .buttonStyle(ThumbnailButtonStyle())
                            .accessibilityLabel(Text(verbatim: text.thumbnailLabel(page: p, index: index)))
                            .accessibilityAddTraits(shown.contains(p) ? .isSelected : [])
                            .id(p)
                        }
                    }
                    .scrollTargetLayout()
                    // Room at both ends, so that the first and last pages can reach the middle too. Padding, not content
                    // margins: those are insets, and a Mac scroll view takes no clicks in them.
                    .padding(.horizontal, max(0, (geometry.size.width - PageThumbnail.size.width) / 2))
                }
                .scrollIndicators(.hidden)
                .scrollPosition(id: $centred, anchor: .center)
                .onAppear { centre(proxy) }
                // A page turn glides; a leap, or a strip nobody sees, is simply there.
                .onChange(of: page) { old, new in centre(proxy, gliding: visible && !reduceMotion && abs(new - old) <= 8) }
                .onChange(of: geometry.size.width) { centre(proxy) }
                // Scrolled away and dismissed: back on the current page once it has faded, and again as it returns.
                .onChange(of: visible) { if visible { centre(proxy) } }
                .task(id: visible) {
                    guard !visible, (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
                    centre(proxy)
                }
            }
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Pages"))
    }

    private func centre(_ proxy: ScrollViewProxy, gliding: Bool = false) {
        var transaction = Transaction(animation: gliding ? .easeInOut(duration: 0.3) : nil)
        transaction.disablesAnimations = !gliding
        withTransaction(transaction) { proxy.scrollTo(page, anchor: .center) }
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
