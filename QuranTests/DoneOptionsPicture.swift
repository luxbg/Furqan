import AppKit
import SwiftUI
import XCTest
@testable import Quran

/// Review picture for the Done button's shape in the pill, written only when QURAN_SHOT_DIR is set (not a check).
@MainActor
final class DoneOptionsPicture: XCTestCase {
    private enum Option: String, CaseIterable { case current = "Now", circle = "(a) circle + check", rect = "(b) rounded rect", wide = "(c) full-width pill" }

    @ViewBuilder private func done(_ o: Option, vertical: Bool) -> some View {
        switch o {
        case .current:
            GoldPillButton(label: "Done", action: {})
        case .circle:
            VStack(spacing: 2) {
                Circle().fill(Theme.gold).frame(width: 52, height: 52)
                    .overlay(Image(systemName: "checkmark").font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.background))
                if vertical { Text("Done").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary) }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(Text("Done"))
        case .rect:
            Text("Done").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.background)
                .padding(.horizontal, 14).frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 13).fill(Theme.gold))
        case .wide:
            Text("Done").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.background)
                .frame(maxWidth: vertical ? .infinity : 90, minHeight: 48, maxHeight: 48)
                .background(Capsule().fill(Theme.gold))
        }
    }

    private func pill(_ o: Option, vertical: Bool, lang: AppLanguage) -> some View {
        let pad: CGFloat = o == .wide ? 16 : 12
        let layout: AnyLayout = vertical ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        let score: AnyLayout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            score {
                ScoreCircle(percent: 92)
                VStack(spacing: 0) {
                    Text("3").font(.system(size: 18, weight: .bold)).foregroundStyle(Theme.bad)
                    Text("mistakes").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                }.fixedSize()
            }
            RoundIconButton(systemImage: "eye.slash", label: "Show whole page", style: .plain, isOn: false, action: {})
            done(o, vertical: vertical)
        }
        .padding(.horizontal, pad)
        .padding(.vertical, vertical ? 12 : 0)
        .frame(width: vertical ? 100 : nil, height: vertical ? nil : 76)
        .background(Capsule().fill(Theme.surface.opacity(0.96)).shadow(color: Theme.floatingShadow, radius: 15, y: 10))
        .overlay(Capsule().strokeBorder(Theme.raised, lineWidth: 1))
        .environment(\.locale, lang.locale).environment(\.layoutDirection, lang.layoutDirection)
        .padding(24)
    }

    func testWriteDoneOptions() throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("set QURAN_SHOT_DIR") }
        let board = VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                Text("").frame(width: 120)
                ForEach(Option.allCases, id: \.self) { Text($0.rawValue).font(.system(size: 15, weight: .semibold)).frame(width: 400) }
            }
            ForEach(Array([(true, AppLanguage.english), (true, .arabic), (false, .english), (false, .arabic)].enumerated()), id: \.offset) { _, row in
                let (vertical, lang) = row
                HStack(alignment: .center, spacing: 0) {
                    Text("\(vertical ? "upright" : "bottom") \(lang == .english ? "EN" : "AR")").font(.system(size: 14)).frame(width: 120, alignment: .leading)
                    ForEach(Option.allCases, id: \.self) { self.pill($0, vertical: vertical, lang: lang).frame(width: 400) }
                }
            }
        }
        .foregroundStyle(Theme.text)
        .padding(24)
        .background(Theme.background)
        let r = ImageRenderer(content: board)
        r.scale = 2
        let rep = NSBitmapImageRep(data: try XCTUnwrap(r.nsImage?.tiffRepresentation))
        try XCTUnwrap(rep?.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/done-options.png"))
    }

    /// The upright pill and the idle column side by side: English, 128 mistakes, Arabic with Eastern and Western digits.
    func testWriteUprightPillSheet() throws {
        guard let dir = ProcessInfo.processInfo.environment["QURAN_SHOT_DIR"] else { throw XCTSkip("set QURAN_SHOT_DIR") }
        func pill(_ n: Int, _ lang: AppLanguage, _ digits: DigitStyle) -> some View {
            RecordingPill(percent: 92, mistakes: n, showsWholePage: false, onToggleEye: {}, onDone: {}, axis: .vertical, digitStyle: digits)
                .environment(\.locale, lang.locale).environment(\.layoutDirection, lang.layoutDirection)
        }
        let items: [(String, AnyView)] = [
            ("idle", AnyView(IdleBar(axis: .vertical, isPreparing: false, onHistory: {}, onStart: {}, onSettings: {}))),
            ("EN 3", AnyView(pill(3, .english, .western))),
            ("EN 128", AnyView(pill(128, .english, .western))),
            ("AR Eastern", AnyView(pill(3, .arabic, .arabicIndic))),
            ("AR 128 Western", AnyView(pill(128, .arabic, .western))),
        ]
        let board = ZStack {
            HStack(alignment: .center, spacing: 40) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(spacing: 12) { item.1; Text(item.0).font(.system(size: 13)).foregroundStyle(Theme.textSecondary) }.frame(width: 140)
                }
            }
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)  // the shared centre line
        }
        .padding(40).background(Theme.background)
        let r = ImageRenderer(content: board)
        r.scale = 2
        let rep = NSBitmapImageRep(data: try XCTUnwrap(r.nsImage?.tiffRepresentation))
        try XCTUnwrap(rep?.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/upright-pill.png"))
    }
}
