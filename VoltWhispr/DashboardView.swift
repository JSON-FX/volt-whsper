import SwiftUI
import AppKit

/// The dictation dashboard window. A brand-topped sidebar splits it into three
/// pages: "History" (a running, searchable log of past dictation outputs,
/// grouped by day, with a masthead that turns your cumulative word count and
/// recent activity into the app's signature waveform), "Dictionary" (custom
/// words), and "Settings" (configure-once preferences).
struct DashboardView: View {
    @EnvironmentObject var history: HistoryStore
    @EnvironmentObject var settings: AppSettings
    let keychain: KeychainHelper
    let hotkeyManager: HotkeyManager
    @ObservedObject var frontmostTracker: FrontmostAppTracker

    @State private var selectedSection: DashboardSection? = .history
    @State private var searchText = ""

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            switch selectedSection ?? .history {
            case .history:
                historyContent
            case .usage:
                UsagePane()
            case .dictionary:
                DictionaryPane()
            case .settings:
                SettingsPane(keychain: keychain, hotkeyManager: hotkeyManager, frontmostTracker: frontmostTracker)
            }
        }
        .frame(minWidth: 780, minHeight: 520)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selectedSection) {
            ForEach(DashboardSection.allCases) { item in
                Label(item.title, systemImage: item.systemImage)
                    .tag(item)
                    .padding(.vertical, 2)
            }
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 208, max: 240)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                BrandMark(size: 24)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 10)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 7) {
                    Image(systemName: "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Volt.accent)
                    KeycapChip(text: settings.hotkey.description)
                    Text("to dictate")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - History

    @ViewBuilder
    private var historyContent: some View {
        if history.records.isEmpty {
            emptyState
        } else {
            VStack(spacing: 0) {
                masthead
                    .padding(.horizontal, 28)
                    .padding(.top, 24)
                    .padding(.bottom, 18)
                searchField
                    .padding(.horizontal, 28)
                    .padding(.bottom, 14)
                Divider()
                recordsList
            }
        }
    }

    private var masthead: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow("History")
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(formattedWordCount(history.totalWords))
                        .font(.voltDisplay(36))
                        .contentTransition(.numericText())
                    Text("words dictated")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                Text(statsLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 7) {
                ActivityStrip(counts: activityCounts())
                Text("Last 14 days")
                    .font(.voltMono(10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var statsLine: String {
        let count = history.records.count
        let base = "\(count) \(count == 1 ? "dictation" : "dictations")"
        let today = history.records.filter { Calendar.current.isDateInToday($0.date) }.count
        return today > 0 ? "\(base) · \(today) today" : base
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search dictations", text: $searchText)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Volt.hairline.opacity(0.8), lineWidth: 1)
        )
    }

    private var filteredRecords: [DictationRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return history.records }
        return history.records.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    @ViewBuilder
    private var recordsList: some View {
        let sections = HistorySections.make(from: filteredRecords)
        if sections.isEmpty {
            noResults
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        sectionView(section)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
    }

    private var noResults: some View {
        VStack {
            Spacer()
            Text("No dictations match “\(searchText)”.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            VoltBars(level: 0, color: Volt.accent, idleColor: Volt.accent.opacity(0.35),
                     barCount: 7, width: 84, height: 30)
            VStack(spacing: 5) {
                Text("Nothing here yet")
                    .font(.voltDisplay(19))
                Text("Press \(settings.hotkey.description) and start talking — your cleaned-up text lands here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 40)
    }

    // MARK: - Day sections

    @ViewBuilder
    private func sectionView(_ section: HistorySections.Section) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Eyebrow(section.title)
                .padding(.horizontal, 8)
                .padding(.top, 20)
                .padding(.bottom, 6)

            ForEach(section.records) { record in
                RecordRow(record: record)
            }
        }
    }

    // MARK: - Stats helpers

    /// Compact word count for large totals, e.g. 14800 -> "14.8K".
    private func formattedWordCount(_ n: Int) -> String {
        guard n >= 1000 else { return "\(n)" }
        let thousands = (Double(n) / 1000 * 10).rounded() / 10
        return thousands.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0fK", thousands)
            : String(format: "%.1fK", thousands)
    }

    /// Dictations per day for the last 14 days, oldest→today, for the activity
    /// strip. Real data rendered in the app's own waveform language.
    private func activityCounts(days: Int = 14) -> [Int] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var counts = Array(repeating: 0, count: days)
        for record in history.records {
            let day = cal.startOfDay(for: record.date)
            if let delta = cal.dateComponents([.day], from: day, to: today).day,
               delta >= 0, delta < days {
                counts[days - 1 - delta] += 1
            }
        }
        return counts
    }
}

/// The 14-day activity mini-waveform on the History masthead: one bar per day,
/// today accented. Fixed sizes, no `GeometryReader`.
private struct ActivityStrip: View {
    let counts: [Int]

    var body: some View {
        let maxV = max(counts.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(counts.enumerated()), id: \.offset) { index, count in
                let isToday = index == counts.count - 1
                Capsule()
                    .fill(barColor(count: count, isToday: isToday))
                    .frame(width: 5, height: max(3, 34 * CGFloat(count) / CGFloat(maxV)))
            }
        }
        .frame(height: 34, alignment: .bottom)
    }

    private func barColor(count: Int, isToday: Bool) -> Color {
        if count == 0 { return Volt.hairline }
        return isToday ? Volt.accent : Volt.accent.opacity(0.45)
    }
}

/// The Dashboard sidebar's pages.
private enum DashboardSection: String, CaseIterable, Identifiable, Hashable {
    case history, usage, dictionary, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .history: return "History"
        case .usage: return "Usage"
        case .dictionary: return "Dictionary"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .usage: return "dollarsign.circle"
        case .dictionary: return "character.book.closed"
        case .settings: return "gearshape"
        }
    }
}

/// One dictation row: a fixed-width monospaced timestamp, the cleaned text, and
/// hover-revealed Copy/Delete actions over a soft hover highlight.
private struct RecordRow: View {
    @EnvironmentObject var history: HistoryStore
    let record: DictationRecord

    @State private var isHovering = false
    @State private var justCopied = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(record.date.formatted(date: .omitted, time: .shortened))
                .font(.voltMono(11))
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
                .padding(.top, 2)

            Text(record.text)
                .font(.system(size: 14))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            actions
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovering ? Volt.accentSoft.opacity(0.6) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 4) {
            Button(action: copyText) {
                Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(justCopied ? Volt.signal : Color.secondary)
            }
            .help("Copy")

            Button {
                history.delete(record.id)
            } label: {
                Image(systemName: "trash").foregroundStyle(.secondary)
            }
            .help("Delete")
        }
        .buttonStyle(.borderless)
        .opacity(isHovering ? 1 : 0)
        .padding(.top, 1)
    }

    private func copyText() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(record.text, forType: .string)
        justCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { justCopied = false }
    }
}
