import SwiftUI

#if DEBUG
/// Every kit control in both directions. Launch with `-kitGallery YES` to open it instead of the reader.
struct KitGallery: View {
    var body: some View {
        HStack(spacing: 0) {
            pane(title: "English", rtl: false, strings: .en)
            Rectangle().fill(Theme.raised).frame(width: 1)
            pane(title: "العربية", rtl: true, strings: .ar)
        }
        .background(Theme.background)
        .frame(minWidth: 860, minHeight: 600)
    }

    private struct Strings {
        var history, mic, settings, eye, done, gentle, standard, strict, strictness, strictnessHelp, hint, hintSub, test, testSub: String
        static let en = Strings(history: "History", mic: "Start reciting", settings: "Settings", eye: "Show whole page", done: "Done",
                                gentle: "Gentle", standard: "Standard", strict: "Strict", strictness: "How strict should the checker be?",
                                strictnessHelp: "Wrong or missing words count. Pauses and restarts are forgiven.",
                                hint: "Start with the page hidden ahead", hintSub: "The eye in the bar shows the whole page",
                                test: "Keep recordings of my sessions", testSub: "Stored only on this Mac. Never uploaded")
        static let ar = Strings(history: "السجل", mic: "ابدأ التلاوة", settings: "الإعدادات", eye: "إظهار الصفحة كاملة", done: "تم",
                                gentle: "ليّن", standard: "عادي", strict: "صارم", strictness: "ما مدى صرامة المدقق؟",
                                strictnessHelp: "تُحتسب الكلمات الخاطئة أو الناقصة. يُتجاوز عن التوقف والإعادة.",
                                hint: "ابدأ بإخفاء ما بعد الكلمة الحالية", hintSub: "العين في الشريط تُظهر الصفحة كاملة",
                                test: "احتفظ بتسجيلات جلساتي", testSub: "تُخزَّن على هذا الجهاز فقط ولا تُرفع")
    }

    private func pane(title: String, rtl: Bool, strings s: Strings) -> some View {
        Pane(title: title, strings: s)
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .environment(\.locale, Locale(identifier: rtl ? "ar" : "en"))
    }

    private struct Pane: View {
        let title: String
        let strings: Strings
        @State private var mode = 1
        @State private var keepHidden = true
        @State private var recordings = false
        @State private var strictness = 1

        var body: some View {
            let s = strings
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text(title).font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text)

                    section("Round icon button") {
                        HStack(spacing: 14) {
                            RoundIconButton(systemImage: "clock.arrow.circlepath", label: LocalizedStringKey(s.history)) {}
                            RoundIconButton(systemImage: "mic", label: LocalizedStringKey(s.mic), style: .primary) {}
                            RoundIconButton(systemImage: "gearshape", label: LocalizedStringKey(s.settings)) {}
                            Spacer().frame(width: 4)
                            HStack(spacing: 10) {
                                Text("96%").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                RoundIconButton(systemImage: "eye.slash", label: LocalizedStringKey(s.eye), style: .plain) {}
                            }
                            .padding(.leading, 18).padding(.trailing, 6).frame(height: 64)
                            .background(Capsule().fill(Theme.surface))
                            .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
                        }
                    }

                    section("Segmented control") {
                        KitSegmentedControl(options: [(0, LocalizedStringKey(s.gentle)), (1, LocalizedStringKey(s.standard)), (2, LocalizedStringKey(s.strict))],
                                            selection: $mode)
                            .frame(maxWidth: 360)
                    }

                    section("Switch") {
                        KitCard {
                            VStack(spacing: 0) {
                                KitRow(title: LocalizedStringKey(s.hint), subtitle: LocalizedStringKey(s.hintSub)) {
                                    Toggle(s.hint, isOn: $keepHidden).toggleStyle(KitSwitchStyle())
                                }
                                KitDivider()
                                KitRow(title: LocalizedStringKey(s.test), subtitle: LocalizedStringKey(s.testSub)) {
                                    Toggle(s.test, isOn: $recordings).toggleStyle(KitSwitchStyle())
                                }
                            }
                        }
                    }

                    section("Card") {
                        HStack(spacing: 12) {
                            ForEach([(0, s.gentle), (1, s.standard), (2, s.strict)], id: \.0) { id, name in
                                Button { strictness = id } label: {
                                    KitCard(selected: strictness == id) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                                            Text(s.strictnessHelp).font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .padding(16)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(strictness == id ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        private func section<C: View>(_ name: String, @ViewBuilder _ content: () -> C) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(name).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                content()
            }
        }
    }
}
#endif
