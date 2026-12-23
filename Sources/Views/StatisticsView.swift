import SwiftUI

/// Usage insights, computed from what is actually recorded.
struct StatisticsView: View {
    @Environment(ClipboardStore.self) private var store
    @Environment(SubscriptionManager.self) private var subscriptions
    /// Bars grow from nothing when the page opens.
    @State private var grown = false

    var body: some View {
        if !subscriptions.checkAccess(for: .statistics) {
            EmptyStateView(
                icon: "chart.bar",
                title: L("Statistics are part of CopyWell Pro"),
                message: L("See what you copy most, which apps you copy from, and how your history grows over time."),
                actionTitle: L("See CopyWell Pro"),
                action: { subscriptions.showingPaywall = true }
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Metric.sectionSpacing) {
                    summaryRow
                    typeBreakdown
                    topApps
                }
                .padding(Theme.Metric.gutter + 4)
            }
            .onAppear { withAnimation(Motion.isReduced ? nil : .spring(response: 0.7, dampingFraction: 0.85).delay(0.05)) { grown = true } }
        }
    }

    private var tracker: StatisticsTracker { .shared }

    private var summaryRow: some View {
        HStack(spacing: 12) {
            StatTile(label: L("Clips stored"), value: store.items.count)
            StatTile(label: L("Copied all time"), value: tracker.totalCopied)
            StatTile(label: L("Pasted all time"), value: tracker.totalPasted)
            StatTile(label: L("Copied today"), value: tracker.dailyCopies)
        }
    }

    /// How many clips of each type, most first. Equal counts keep the order of the
    /// filter bar: a dictionary has no order of its own, and the rows changed
    /// places every time the page opened.
    nonisolated static func tally(_ types: [ContentType]) -> [(type: ContentType, count: Int)] {
        ContentType.allCases
            .map { type in (type: type, count: types.count(where: { $0 == type })) }
            .filter { $0.count > 0 }
            .enumerated()
            .sorted { ($1.element.count, $0.offset) < ($0.element.count, $1.offset) }
            .map(\.element)
    }

    private var typeBreakdown: some View {
        let counts = Self.tally(store.items.map(\.type))

        return VStack(alignment: .leading, spacing: 8) {
            Text(L("By type"))
                .font(.headline)
            if counts.isEmpty {
                Text(L("Nothing recorded yet."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                // Rows rather than a chart: the axis labels of the chart sat on
                // top of its own grid lines, and the numbers had to be guessed.
                let most = max(counts.first?.count ?? 1, 1)
                ForEach(counts, id: \.type) { entry in
                    ShareRow(name: entry.type.displayName, count: entry.count, most: most, grown: grown)
                }
            }
        }
    }

    private var topApps: some View {
        let apps = tracker.getTopApps(limit: 8)
        return VStack(alignment: .leading, spacing: 8) {
            Text(L("Most copied from"))
                .font(.headline)
            if apps.isEmpty {
                Text(L("No source apps recorded yet."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                let most = max(apps.first?.count ?? 1, 1)
                ForEach(apps, id: \.app) { entry in
                    ShareRow(name: entry.app, count: entry.count, most: most, grown: grown)
                }
            }
        }
    }
}

/// A name and a number, with its share drawn behind them rather than in a column
/// of its own.
private struct ShareRow: View {
    let name: String
    let count: Int
    let most: Int
    let grown: Bool

    var body: some View {
        HStack {
            Text(name)
                .lineLimit(1)
            Spacer()
            Text(count.formatted(.number.locale(LanguageBundle.locale)))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(alignment: .leading) {
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.accent.opacity(0.14))
                    .frame(width: grown ? proxy.size.width * CGFloat(count) / CGFloat(most) : 0)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct StatTile: View {
    let label: String
    let value: Int

    @State private var shown = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(shown.formatted(.number.locale(LanguageBundle.locale)))
                .font(.title.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText(value: Double(shown)))
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.secondaryBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.separator, lineWidth: 0.5))
        .onAppear {
            guard !Motion.isReduced else { shown = value; return }
            withAnimation(.easeOut(duration: 0.6)) { shown = value }
        }
        .onChange(of: value) { _, new in withAnimation(Motion.quick) { shown = new } }
    }
}
