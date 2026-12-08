import SwiftUI

/// The index (#205): jump by surah, juzʾ, ḥizb and its quarters, or page number.
struct GoToView: View {
    enum Tab: Hashable { case surah, juz, hizb, page }

    let page: Int
    var index: PageIndex = .shared
    var digits: DigitStyle = AppSettings.shared.digitStyle
    var initialTab: Tab = .surah
    let close: () -> Void
    let go: (Int) -> Void

    @Environment(\.locale) private var locale
    @State private var tab: Tab?
    @State private var typed = ""
    @FocusState private var keypadFocused: Bool

    private var text: PageStripText {
        PageStripText(language: locale.language.languageCode?.identifier == "ar" ? .arabic : .english, digits: digits)
    }
    private var selected: Binding<Tab> { Binding(get: { tab ?? initialTab }, set: { tab = $0 }) }

    var body: some View {
        let text = text
        VStack(spacing: 12) {
            HStack {
                Text("Go to").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                RoundIconButton(systemImage: "xmark", label: "Close", style: .plain, action: close)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, 20).padding(.trailing, 8).padding(.top, PhoneLayout.isPhone ? 14 : 8)

            KitSegmentedControl(options: [(.surah, "Surah"), (.juz, "Juz"), (.hizb, "Hizb"), (.page, "Page")], selection: selected)
                .padding(.horizontal, 16)

            switch selected.wrappedValue {
            case .surah: list(current: index.surah(onPage: page).number) { surahRows(text) }
            case .juz: list(current: index.rub(onPage: page).juz) { juzRows(text) }
            case .hizb: list(current: index.rub(onPage: page).number) { hizbRows(text) }
            case .page: keypad(text)
            }
        }
        .background(Theme.background)
    }

    // MARK: Lists

    private func list<Rows: View>(current: Int, @ViewBuilder rows: () -> Rows) -> some View {
        let content = rows()
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) { content }.padding(.horizontal, 8).padding(.bottom, 12)
            }
            .onAppear { proxy.scrollTo(current, anchor: .center) }
        }
        .id(selected.wrappedValue)
    }

    private func surahRows(_ text: PageStripText) -> some View {
        let current = index.surah(onPage: page).number
        return ForEach(index.surahs) { s in
            row(text, number: s.number, title: text.surah(s.number), detail: text.surahDetail(s), page: s.page, current: s.number == current) {
                Text(verbatim: text.num(s.number))
            }
        }
    }

    private func juzRows(_ text: PageStripText) -> some View {
        let current = index.rub(onPage: page).juz
        return ForEach(1...30, id: \.self) { n in
            let first = index.firstRub(juz: n)
            // No leading column: the title already is the number.
            row(text, number: n, title: text.juz(n), detail: text.place(surah: first.surah, ayah: first.ayah), page: first.page, current: n == current) {
                EmptyView()
            }
        }
    }

    private func hizbRows(_ text: PageStripText) -> some View {
        let current = index.rub(onPage: page).number
        return ForEach(index.rubs) { r in
            row(text, number: r.number, title: text.rub(r), detail: text.place(surah: r.surah, ayah: r.ayah), page: r.page, current: r.number == current) {
                RubPie(quarter: r.quarter, ink: r.number == current ? Theme.goldInk : Theme.icon).frame(width: 14, height: 14)
            }
        }
    }

    private func row<Lead: View>(_ text: PageStripText, number: Int, title: String, detail: String, page: Int, current: Bool,
                                 @ViewBuilder lead: () -> Lead) -> some View {
        Button { go(page) } label: {
            HStack(spacing: 12) {
                lead().font(.system(size: 13)).monospacedDigit().foregroundStyle(current ? Theme.goldInk : Theme.textSecondary)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.system(size: 15, weight: current ? .semibold : .regular)).foregroundStyle(Theme.text)
                    Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: text.pageDigits(page)).font(.system(size: 14)).foregroundStyle(current ? Theme.goldInk : Theme.textSecondary)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(IndexRowStyle(current: current))
        .id(number)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(title), \(detail), \(text.s("Page \(text.num(page))"))"))
        .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { go(page) }
    }

    // MARK: Page number

    /// The number typed so far with `digit` added; unchanged when it would pass the last page.
    nonisolated static func typing(_ digit: Int, after typed: String) -> String {
        let next = typed + String(digit)
        guard let n = Int(next), (1...PageIndex.pageCount).contains(n) else { return typed }
        return next
    }

    private func submit() {
        if let n = Int(typed) { go(n) }
    }

    private func keypad(_ text: PageStripText) -> some View {
        VStack(spacing: 16) {
            Text(verbatim: typed.isEmpty ? text.pageDigits(page) : text.pageDigits(Int(typed) ?? page))
                .font(.system(size: 44, weight: .semibold)).monospacedDigit()
                .foregroundStyle(typed.isEmpty ? Theme.textTertiary : Theme.text)
                .accessibilityLabel(Text("Page number"))
                .accessibilityValue(Text(verbatim: typed.isEmpty ? "" : typed))
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow { ForEach(1...3, id: \.self) { column in digitKey(row * 3 + column, text) } }
                }
                GridRow {
                    Button { if !typed.isEmpty { typed.removeLast() } } label: { Image(systemName: "delete.backward") }
                        .buttonStyle(KeyStyle())
                        .accessibilityLabel(Text("Delete digit"))
                        .disabled(typed.isEmpty)
                    digitKey(0, text)
                    Button(action: submit) { Text("Go") }
                        .buttonStyle(KeyStyle(primary: true))
                        .disabled(typed.isEmpty)
                }
            }
            // A number pad reads the same way round in every language.
            .environment(\.layoutDirection, .leftToRight)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .focusable()
        .focusEffectDisabled()
        .focused($keypadFocused)
        .onAppear { keypadFocused = true }
        .onKeyPress(.return) { submit(); return .handled }
        .onKeyPress(.delete) { if !typed.isEmpty { typed.removeLast() }; return .handled }
        .onKeyPress(characters: .decimalDigits) { press in
            guard let digit = press.characters.first?.wholeNumberValue else { return .ignored }
            typed = Self.typing(digit, after: typed)
            return .handled
        }
    }

    private func digitKey(_ digit: Int, _ text: PageStripText) -> some View {
        Button { typed = Self.typing(digit, after: typed) } label: { Text(verbatim: text.pageDigits(digit)) }
            .buttonStyle(KeyStyle())
            .accessibilityLabel(Text(verbatim: text.num(digit)))
    }
}

private struct IndexRowStyle: ButtonStyle {
    let current: Bool
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, current: current) }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        let current: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 10)
                    .fill(configuration.isPressed || current ? Theme.raised : (hovering ? Theme.surface : .clear)))
                .onHover { hovering = $0 }
        }
    }
}

private struct KeyStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, primary: primary) }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        let primary: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: primary ? 17 : 22, weight: primary ? .semibold : .regular))
                .foregroundStyle(primary ? Theme.onGold : Theme.text)
                .frame(width: 84, height: 52)
                .background(RoundedRectangle(cornerRadius: 12).fill(fill))
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }

        private var fill: Color {
            if primary { return configuration.isPressed ? Theme.goldPressed : (hovering ? Theme.goldHover : Theme.gold) }
            return configuration.isPressed || hovering ? Theme.raised : Theme.surface
        }
    }
}
