import SwiftUI
import AppKit

/// The "history dashboard" window (opened from the menu bar): a running
/// transcript of past dictation outputs, grouped by day.
struct DashboardView: View {
    @EnvironmentObject var history: HistoryStore

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if history.records.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(HistorySections.make(from: history.records)) { section in
                            sectionView(section)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 400)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("History")
                .font(.system(size: 26, weight: .semibold))
            Text(statsLine)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 18)
    }

    private var statsLine: String {
        "\(formattedWordCount(history.totalWords)) words · \(history.records.count) dictations"
    }

    /// Compact word count for large totals, e.g. 14800 -> "14.8K".
    private func formattedWordCount(_ n: Int) -> String {
        guard n >= 1000 else { return "\(n)" }
        let thousands = (Double(n) / 1000 * 10).rounded() / 10
        return thousands.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0fK", thousands)
            : String(format: "%.1fK", thousands)
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack {
            Spacer()
            Text("No dictations yet — press ⌃⌥Space to start dictating.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Sections

    @ViewBuilder
    private func sectionView(_ section: HistorySections.Section) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(section.title.uppercased())
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
                .padding(.top, 20)
                .padding(.bottom, 8)

            ForEach(Array(section.records.enumerated()), id: \.element.id) { index, record in
                RecordRow(record: record)
                if index < section.records.count - 1 {
                    Divider()
                }
            }
        }
    }
}

/// One dictation row: a fixed-width timestamp, the cleaned text, and
/// hover-revealed Copy/Delete actions.
private struct RecordRow: View {
    @EnvironmentObject var history: HistoryStore
    let record: DictationRecord

    @State private var isHovering = false
    @State private var justCopied = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(record.date.formatted(date: .omitted, time: .shortened))
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
                .padding(.top, 1)

            Text(record.text)
                .font(.body)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            actions
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 6) {
            Button(action: copyText) {
                Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
            }
            .help("Copy")

            Button {
                history.delete(record.id)
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .opacity(isHovering ? 1 : 0)
    }

    private func copyText() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(record.text, forType: .string)
        justCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { justCopied = false }
    }
}
