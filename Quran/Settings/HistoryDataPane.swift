import SwiftUI
import UniformTypeIdentifiers

/// History and data (#46, #47, variant B): storage summary, retention as cards, export, and a red delete zone whose "all history" sheet
/// needs an "I understand" tick before its button works.
struct HistoryDataPane: View {
    var settings = AppSettings.shared
    @State private var model: HistoryDataModel
    @State private var confirm: Confirm?
    @Environment(\.locale) private var locale

    enum Confirm: String, Identifiable { case recordings, everything; var id: String { rawValue } }

    @MainActor init(model: HistoryDataModel? = nil) { _model = State(initialValue: model ?? .live()) }

    private var language: AppLanguage { locale.language.languageCode?.identifier == "ar" ? .arabic : .english }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            storageCard
            recordings
            history
            if !PhoneLayout.isPhone { exportRow }  // saving a file is a Mac panel; not on the phone yet
            deleteZone
            if let failure = model.failure {
                Text(failure == .export ? "Couldn’t export. Try again." : "Couldn’t delete. Try again.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.bad).accessibilityAddTraits(.isStaticText)
            }
        }
        .onAppear { model.refresh() }
        .sheet(item: Binding(get: { model.pendingRetention }, set: { if $0 == nil { model.cancelRetention() } })) { change in
            RetentionSheet(change: change, summary: summary, language: language, onConfirm: { model.confirmRetention(settings: settings) }, onCancel: { model.cancelRetention() })
        }
        .sheet(item: $confirm) { kind in
            DeleteSheet(kind: kind, summary: summary, language: language, onExport: export, onDelete: { acknowledged in
                if kind == .recordings { model.deleteAllRecordings() } else { model.deleteAll(acknowledged: acknowledged) }
                confirm = nil
            }, onCancel: { confirm = nil })
        }
    }

    private var summary: DataSummary { DataSummary(storage: model.storage, language: language, locale: locale) }

    // MARK: Pieces

    private var storageCard: some View {
        KitCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(onThisDevice("Used by Furqan on this Mac", "Used by Furqan on this iPhone")).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Text(summary.total).font(.system(size: 30, weight: .semibold)).foregroundStyle(Theme.text)
                GeometryReader { g in
                    HStack(spacing: 0) {
                        Rectangle().fill(Theme.goldInk).frame(width: g.size.width * summary.recordingShare)
                        Rectangle().fill(Theme.textSecondary)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 6).background(Capsule().fill(Theme.raised)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    legend(Theme.goldInk, "Recordings", summary.recordingsLine)
                    legend(Theme.textSecondary, "Scores and progress", summary.historyLine)
                }
            }
            .padding(18)
        }
        .accessibilityElement(children: .combine)
    }

    private func legend(_ colour: Color, _ title: LocalizedStringKey, _ detail: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(colour).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            Text(verbatim: "· \(detail)").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var recordings: some View {
        VStack(alignment: .leading, spacing: 8) {
            KitCard {
                KitRow(title: "Keep recordings of my sessions", subtitle: onThisDevice("Hear yourself back. Stored only on this Mac, never uploaded", "Hear yourself back. Stored only on this iPhone, never uploaded")) {
                    Toggle("Keep recordings of my sessions", isOn: Bindable(settings).keepRecordings).toggleStyle(KitSwitchStyle()).labelsHidden()
                }
            }
            Text("Delete recordings after").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).padding(.top, 6).accessibilityHidden(true)
            cards(Bindable(settings).deleteRecordingsAfterDays, [(7, "7 days"), (30, "30 days"), (90, "90 days"), (nil, "Never")], label: "Delete recordings after")
            Text("Recordings older than this are deleted when Furqan opens.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Keep session history").font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
            cards(Binding(get: { settings.keepHistoryDays }, set: { model.chooseHistoryRetention($0, settings: settings) }), [(nil, "Forever"), (365, "1 year"), (182, "6 months"), (90, "90 days")], label: "Keep session history")
            Text("Older sessions are deleted automatically, after you confirm a shorter period.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }

    private func cards(_ value: Binding<Int?>, _ options: [(Int?, LocalizedStringKey)], label: LocalizedStringKey) -> some View {
        // two by two on the phone: four across leaves no room for the tick beside the label
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: PhoneLayout.isPhone ? 2 : options.count), spacing: 10) {
            ForEach(options.indices, id: \.self) { i in
                OptionCard(selected: value.wrappedValue == options[i].0, title: options[i].1, pick: { value.wrappedValue = options[i].0 }) { EmptyView() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(label))
    }

    private var exportRow: some View {
        KitCard {
            KitRow(title: "Export history", subtitle: "A JSON file with every session, word and mistake") {
                Button("Export history…", action: export).buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    private var deleteZone: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Delete").font(.system(size: 12.5)).foregroundStyle(Theme.bad).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                deleteRow("Delete all recordings", "Frees \(summary.recordings). Scores and progress stay") {
                    Button("Delete all recordings…") { confirm = .recordings }.buttonStyle(.bordered).controlSize(.large).tint(Theme.bad)
                        .disabled(model.storage.recordingCount == 0)
                }
                KitDivider()
                deleteRow("Delete all history", "Sessions, scores, mistakes and recordings") {
                    Button("Delete all history…") { confirm = .everything }.buttonStyle(.bordered).controlSize(.large).tint(Theme.bad)
                        .disabled(model.storage.sessionCount == 0)
                }
            }
            .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.bad, lineWidth: 1))
        }
    }

    /// A row with its button beside the words; on the phone the button goes under them, where it has room for its label.
    @ViewBuilder private func deleteRow<B: View>(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey, @ViewBuilder button: () -> B) -> some View {
        if PhoneLayout.isPhone {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14)).foregroundStyle(Theme.text)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                button()
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        } else {
            KitRow(title: title, subtitle: subtitle, trailing: button)
        }
    }

    private func export() {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "furqan-history.json"
        if panel.runModal() == .OK, let url = panel.url { model.export(to: url) }
        #endif
    }
}

/// The numbers of the pane as words, in the pane's language and digits.
struct DataSummary {
    var storage: HistoryData.Storage
    var language: AppLanguage
    var locale: Locale

    private func bytes(_ n: Int64) -> String { n.formatted(.byteCount(style: .file).locale(locale)) }
    var total: String { bytes(storage.totalBytes) }
    var recordings: String { bytes(storage.recordingBytes) }
    /// The gold part of the meter: recordings' share of everything, 0 when there is nothing.
    var recordingShare: Double { storage.totalBytes == 0 ? 0 : Double(storage.recordingBytes) / Double(storage.totalBytes) }
    var recordingsLine: String { "\(bytes(storage.recordingBytes)) · \(recordingsCount)" }
    var historyLine: String { "\(bytes(storage.historyBytes)) · \(sessionsCount)" }
    var recordingsCount: String { String(localized: "\(storage.recordingCount) recordings", bundle: language.bundle, locale: locale) }
    var sessionsCount: String { String(localized: "\(storage.sessionCount) sessions", bundle: language.bundle, locale: locale) }
}

/// The confirmation sheets. Recordings: Cancel / Delete. Everything: Export first, Cancel, and Delete everything, which stays off
/// until "I understand this can’t be undone" is ticked.
struct DeleteSheet: View {
    let kind: HistoryDataPane.Confirm
    let summary: DataSummary
    let language: AppLanguage
    let onExport: () -> Void
    let onDelete: (Bool) -> Void
    let onCancel: () -> Void
    @State private var understood = false

    private var everything: Bool { kind == .everything }
    private func text(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: language.bundle, locale: summary.locale) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16)).foregroundStyle(Theme.background)
                    .frame(width: 34, height: 34).background(Circle().fill(Theme.bad)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(everything ? "Delete all history?" : "Delete all recordings?").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(everything ? text("This removes \(summary.sessionsCount), with every score and mistake, and \(summary.recordingsCount). This can’t be undone.")
                                    : text("This removes \(summary.recordingsCount) and frees \(summary.recordings). Your scores and progress stay. This can’t be undone."))
                        .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if everything {
                Toggle(isOn: $understood) { Text("I understand this can’t be undone").font(.system(size: 13)).foregroundStyle(Theme.text) }
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #endif
            }
            HStack(spacing: 8) {
                if everything, !PhoneLayout.isPhone { Button("Export first…", action: onExport).buttonStyle(.bordered) }
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction).buttonStyle(.bordered)
                Button(everything ? "Delete everything" : "Delete recordings") { onDelete(understood) }
                    .buttonStyle(.borderedProminent).tint(Theme.bad)
                    .disabled(everything && !understood)
            }
            .controlSize(.large)
        }
        .padding(20).frame(width: 400)
        .background(Theme.background)
        .accessibilityElement(children: .contain)
    }
}

/// Asked before a shorter history period is saved: what it deletes now. Cancel keeps the data and the old period.
struct RetentionSheet: View {
    let change: HistoryDataModel.RetentionChange
    let summary: DataSummary
    let language: AppLanguage
    let onConfirm: () -> Void
    let onCancel: () -> Void

    private var period: String {
        switch change.days {
        case 365: String(localized: "1 year", bundle: language.bundle, locale: summary.locale)
        case 182: String(localized: "6 months", bundle: language.bundle, locale: summary.locale)
        default: String(localized: "\(change.days) days", bundle: language.bundle, locale: summary.locale)
        }
    }
    private func count(_ n: Int, recordings: Bool) -> String {
        recordings ? String(localized: "\(n) recordings", bundle: language.bundle, locale: summary.locale) : String(localized: "\(n) sessions", bundle: language.bundle, locale: summary.locale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16)).foregroundStyle(Theme.background)
                    .frame(width: 34, height: 34).background(Circle().fill(Theme.bad)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Delete older sessions?").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                    Text(String(localized: "Keeping only the last \(period) deletes \(count(change.sessions, recordings: false)) and \(count(change.recordings, recordings: true)) now, and older ones from then on. This can’t be undone.", bundle: language.bundle, locale: summary.locale))
                        .font(.system(size: 12.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction).buttonStyle(.bordered)
                Button("Delete and keep \(period)", action: onConfirm).buttonStyle(.borderedProminent).tint(Theme.bad)
            }
            .controlSize(.large)
        }
        .padding(20).frame(width: 400)
        .background(Theme.background)
        .accessibilityElement(children: .contain)
    }
}
