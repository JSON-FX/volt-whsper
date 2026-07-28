import SwiftUI

/// The Dashboard's "Usage" page: what the Claude cleanup engine has cost. A
/// total-spend hero, a current-month subtotal, and a per-model breakdown, all
/// from `UsageStore`. On-device Apple Intelligence cleanups are free and never
/// recorded, so this page is Claude-only.
struct UsagePane: View {
    @EnvironmentObject var usage: UsageStore
    @EnvironmentObject var settings: AppSettings
    @State private var confirmingReset = false

    private var totals: UsageSummary.Totals { UsageSummary.totals(usage.records) }
    private var month: [UsageRecord] { UsageSummary.currentMonth(usage.records) }
    private var byModel: [UsageSummary.ModelTotal] { UsageSummary.byModel(usage.records) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if usage.records.isEmpty {
                    emptyState
                } else {
                    masthead
                    monthCard
                    modelsCard
                    footer
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: 680, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Masthead

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Usage")
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(money(totals.cost))
                    .font(.voltDisplay(36))
                    .contentTransition(.numericText())
                Text("spent on Claude")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            Text("\(totals.count) \(totals.count == 1 ? "cleanup" : "cleanups") · \(tokens(totals.inputTokens)) in · \(tokens(totals.outputTokens)) out")
                .font(.voltMono(12))
                .foregroundStyle(.secondary)
            if totals.hasUnpriced {
                Text("Some cleanups used a model with no known price and are counted in tokens only.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: This month

    private var monthCard: some View {
        let m = UsageSummary.totals(month)
        return titledCard("This month — \(monthLabel)") {
            HStack(alignment: .firstTextBaseline) {
                Text(money(m.cost))
                    .font(.voltDisplay(22))
                Spacer()
                Text("\(m.count) · \(tokens(m.inputTokens)) in · \(tokens(m.outputTokens)) out")
                    .font(.voltMono(12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: By model

    private var modelsCard: some View {
        let maxCost = byModel.map(\.cost).max() ?? 0
        return titledCard("By model") {
            VStack(spacing: 0) {
                ForEach(Array(byModel.enumerated()), id: \.element.id) { index, m in
                    modelRow(m, maxCost: maxCost)
                    if index < byModel.count - 1 {
                        Divider().padding(.vertical, 10)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func modelRow(_ m: UsageSummary.ModelTotal, maxCost: Double) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(modelName(m.modelID))
                    .font(.system(size: 14, weight: .medium))
                Text("\(m.count) \(m.count == 1 ? "cleanup" : "cleanups") · \(tokens(m.inputTokens)) in · \(tokens(m.outputTokens)) out")
                    .font(.voltMono(11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(m.hasUnpriced ? "—" : money(m.cost))
                    .font(.voltMono(14, weight: .medium))
                SpendBar(fraction: maxCost > 0 ? m.cost / maxCost : 0)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(alignment: .center) {
            Text("Prices are Anthropic's list rates, applied at the time of each dictation.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Reset usage…") { confirmingReset = true }
                .controlSize(.small)
                .confirmationDialog("Reset usage stats?", isPresented: $confirmingReset, titleVisibility: .visible) {
                    Button("Reset usage", role: .destructive) { usage.clearAll() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This clears all recorded token counts and costs. It doesn't affect your dictation history.")
                }
        }
        .padding(.top, 4)
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow("Usage")
            IconTile(systemName: "dollarsign.circle", size: 40)
            VStack(alignment: .leading, spacing: 6) {
                Text("No Claude usage yet")
                    .font(.voltDisplay(19))
                Text("Clean up a dictation with the Claude engine and its token cost lands here. On-device Apple Intelligence is free, so it's never counted.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    // MARK: Building blocks

    @ViewBuilder
    private func titledCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    // MARK: Formatting

    private func money(_ v: Double) -> String {
        if v <= 0 { return "$0.00" }
        if v >= 1 { return String(format: "$%.2f", v) }
        if v >= 0.01 { return String(format: "$%.3f", v) }
        return String(format: "$%.4f", v)
    }

    /// Compact token count, e.g. 3_400_000 -> "3.4M", 128_000 -> "128K".
    private func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.0fK", Double(n) / 1_000) }
        return "\(n)"
    }

    private var monthLabel: String {
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        return f.string(from: Date())
    }

    /// Friendly model name — the user's live model lists first, then the
    /// built-in names, then the raw id as a last resort. Searches every
    /// provider, since history spans whichever ones have been used.
    private func modelName(_ id: String) -> String {
        for provider in CloudProvider.allCases {
            if let name = settings.models(for: provider).first(where: { $0.id == id })?.displayName {
                return name
            }
        }
        for provider in CloudProvider.allCases {
            if let name = provider.builtInModels.first(where: { $0.id == id })?.displayName {
                return name
            }
        }
        return id
    }
}

/// A thin horizontal bar showing one model's share of total spend. Fixed size
/// (no `GeometryReader`), volt-accented.
private struct SpendBar: View {
    let fraction: Double
    private let width: CGFloat = 90
    private let height: CGFloat = 6

    private var clamped: CGFloat {
        let v = fraction.isFinite ? fraction : 0
        return CGFloat(min(1, max(0, v)))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Volt.hairline.opacity(0.6))
            Capsule().fill(Volt.accent).frame(width: max(2, width * clamped))
        }
        .frame(width: width, height: height)
    }
}
