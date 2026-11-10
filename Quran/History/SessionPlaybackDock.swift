import SwiftUI

/// The playback dock of the Session detail screen (#38): play/pause, a scrubber with red ticks at mistakes and verse-number labels
/// (no clock, no duration), speed, previous/next mistake. Reads the position itself so the rest of the screen is not redrawn 20 times a second.
struct PlaybackDock: View {
    let player: SessionPlayer
    let history: HistoryText
    let database: QuranDatabase

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 22)).foregroundStyle(Theme.background)
                        .frame(width: 52, height: 52).background(Circle().fill(Theme.gold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(player.isPlaying ? "Pause" : "Play"))
                VStack(spacing: 4) {
                    scrubber
                    labels
                }
                Button { player.cycleSpeed() } label: {
                    Text(verbatim: String(format: "%g×", Double(player.speed))).font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 12).frame(minWidth: 52, minHeight: 32)
                        .overlay(Capsule().strokeBorder(Theme.line))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Playback speed"))
                .accessibilityValue(Text(verbatim: String(format: "%g×", Double(player.speed))))
            }
            HStack(spacing: 8) {
                jump("Previous mistake", systemImage: "chevron.backward", enabled: player.hasPrevious) { player.previous() }
                jump("Next mistake", systemImage: "chevron.forward", enabled: player.hasNext) { player.next() }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.raised))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Playback controls"))
    }

    private func jump(_ key: LocalizedStringKey, systemImage: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(key, systemImage: systemImage).font(.system(size: 13)).foregroundStyle(enabled ? Theme.text : Theme.textTertiary)
                .padding(.horizontal, 14).frame(minHeight: 36)
                .overlay(Capsule().strokeBorder(Theme.line))
        }
        .buttonStyle(.plain).disabled(!enabled)
    }

    /// The timeline reads left to right in every language, like a clock face; the labels are verse numbers in the user's digits.
    private var scrubber: some View {
        GeometryReader { geo in
            let w = geo.size.width, d = max(player.duration, 0.001), x = min(max(player.position / d, 0), 1) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.raised).frame(height: 4)
                Capsule().fill(Theme.gold).frame(width: x, height: 4)
                ForEach(Array(player.plan.ticks.enumerated()), id: \.offset) { _, m in
                    RoundedRectangle(cornerRadius: 2).fill(Theme.bad).frame(width: 4, height: 20).offset(x: min(m.time / d, 1) * w - 2)
                }
                Circle().fill(Theme.text).frame(width: 16, height: 16).offset(x: x - 8)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { player.seek(to: min(max($0.location.x / max(w, 1), 0), 1) * d) })
        }
        .frame(height: 28)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Position in the recording"))
        .accessibilityValue(player.plan.ayah(at: player.position, database: database).map { Text("Verse \(history.num($0))") } ?? Text(verbatim: ""))
        .accessibilityAdjustableAction { dir in
            player.seek(to: player.position + (dir == .increment ? 5 : -5))
        }
    }

    private var labels: some View {
        GeometryReader { geo in
            ForEach(Array(player.plan.labels(duration: player.duration).enumerated()), id: \.offset) { _, l in
                Text("Verse \(history.num(l.ayah))").font(.system(size: 11)).foregroundStyle(Theme.textSecondary).fixedSize()
                    .position(x: min(max(l.fraction * geo.size.width, 28), geo.size.width - 28), y: 7)
            }
        }
        .frame(height: 14)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}
