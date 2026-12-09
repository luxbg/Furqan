import SwiftUI

/// Recitation pane: the sound for a confirmed mistake (layout A): switch, one list to pick from (a tap also plays it), then
/// volume, vibration (iPhone only) and headphones only.
struct MistakeSoundSection: View {
    var settings = AppSettings.shared

    var body: some View {
        let bound = Bindable(settings)
        VStack(alignment: .leading, spacing: 8) {
            Text("Sound on mistake").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
            KitCard {
                VStack(spacing: 0) {
                    KitRow(title: "Sound on mistake", subtitle: "Plays once a mistake is confirmed") {
                        Toggle("Sound on mistake", isOn: bound.mistakeSoundOn).toggleStyle(KitSwitchStyle()).labelsHidden()
                    }
                    VStack(spacing: 0) {
                        ForEach(MistakeSound.allCases, id: \.self) { sound in
                            KitDivider()
                            row(sound)
                        }
                    }
                    .disabled(!settings.mistakeSoundOn).opacity(settings.mistakeSoundOn ? 1 : 0.7)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Text("Sound on mistake"))
                }
            }
            KitCard {
                VStack(spacing: 0) {
                    volume.disabled(!settings.mistakeSoundOn).opacity(settings.mistakeSoundOn ? 1 : 0.7)
                    if PhoneLayout.isPhone {
                        KitDivider()
                        KitRow(title: "Vibrate", subtitle: "With the sound, or on its own") {
                            Toggle("Vibrate", isOn: bound.mistakeVibrate).toggleStyle(KitSwitchStyle()).labelsHidden()
                        }
                    }
                    KitDivider()
                    KitRow(title: "Only with headphones", subtitle: "Stays quiet on the speaker") {
                        Toggle("Only with headphones", isOn: bound.mistakeHeadphonesOnly).toggleStyle(KitSwitchStyle()).labelsHidden()
                    }
                    .disabled(!settings.mistakeSoundOn).opacity(settings.mistakeSoundOn ? 1 : 0.7)
                }
            }
        }
    }

    private func row(_ sound: MistakeSound) -> some View {
        let selected = settings.mistakeSound == sound
        return Button {
            settings.mistakeSound = sound
            MistakeAlert.shared.play(sound, volume: settings.mistakeVolume)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.goldInk)
                    .opacity(selected ? 1 : 0).frame(width: 18).accessibilityHidden(true)
                Text(sound.title).font(.system(size: 14)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                Waveform(sound: sound).frame(width: 74, height: 22).accessibilityHidden(true)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(true, interactions: .activate)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var volume: some View {
        HStack(spacing: 10) {
            Text("Volume").font(.system(size: 14)).foregroundStyle(Theme.text).accessibilityHidden(true)
            Slider(value: Bindable(settings).mistakeVolume, in: AppSettings.volumeRange) { Text("Volume") } onEditingChanged: { editing in
                if !editing { MistakeAlert.shared.play(settings.mistakeSound, volume: settings.mistakeVolume) }
            }
            .labelsHidden().tint(Theme.goldInk)
            Text(settings.mistakeVolume, format: .percent.precision(.fractionLength(0)))
                .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.textSecondary).frame(minWidth: 40, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 56)
    }
}

extension MistakeSound {
    var title: LocalizedStringKey {
        switch self {
        case .glass: "Glass"
        case .crystal: "Crystal"
        case .echo: "Echo"
        case .bamboo: "Bamboo"
        case .pebble: "Pebbles"
        case .stepDown: "Step down"
        case .heartbeat: "Heartbeat"
        }
    }
}

/// The sound's own shape, every one on the same time scale so their lengths compare.
private struct Waveform: View {
    let sound: MistakeSound
    @State private var bars: [Float] = []

    private static let count = 25, seconds = 0.9

    var body: some View {
        let levels = bars  // read here, or the Canvas is not redrawn when the samples arrive
        return Canvas { ctx, size in
            let step = size.width / CGFloat(Self.count)
            for (i, level) in levels.enumerated() {
                let height = max(1, CGFloat(level) * size.height)
                ctx.fill(Path(CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2, width: step * 0.55, height: height)), with: .color(Theme.goldInk))
            }
        }
        .environment(\.layoutDirection, .leftToRight)  // time runs one way in both languages
        .task {
            guard let url = sound.url, let samples = try? WAVLoader.load(url: url), let peak = samples.map(abs).max(), peak > 0 else { return }
            let width = Int(Self.seconds * 16_000) / Self.count
            bars = stride(from: 0, to: samples.count, by: width).prefix(Self.count).map { lo in
                samples[lo..<min(lo + width, samples.count)].map(abs).max()! / peak
            }
        }
    }
}
