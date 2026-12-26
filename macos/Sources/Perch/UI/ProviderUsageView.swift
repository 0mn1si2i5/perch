import SwiftUI
import PerchCore

struct ProviderUsageView: View {
    let usage: ProviderUsage?
    let error: String?
    let refreshing: Bool
    var cached: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let usage {
                let quota = ProviderUsagePresentation.display(usage: usage, error: error, cached: cached)
                if quota.value != nil {
                    QuotaRowView(quota: quota)
                }
                let other = ProviderUsagePresentation.rows(usage)
                if !other.isEmpty {
                    let resets = usage.metrics.compactMap(\.resetsAt)
                    if resets.isEmpty {
                        metricRows(other, help: ProviderUsagePresentation.details(usage))
                    } else {
                        // Unrecognized durations can still have a valid reset, including in the hover details.
                        TimelineView(QuotaSchedule(resets: resets)) { context in
                            metricRows(ProviderUsagePresentation.rows(usage, now: context.date),
                                       help: ProviderUsagePresentation.details(usage, now: context.date))
                        }
                        .id(resets)
                    }
                }
            } else if error != nil || refreshing {
                QuotaRowView(quota: ProviderUsagePresentation.display(usage: nil, error: error))
            } else {
                Text("点击刷新获取额度").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func metricRows(_ rows: [ProviderUsagePresentation.Row], help: String) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.label).foregroundStyle(.secondary).frame(minWidth: 20, alignment: .leading)
                Text(row.value).monospacedDigit().fixedSize()
                    .foregroundStyle(row.lowRemaining ? ReadableStatusColor.red : Color.primary)
                Spacer(minLength: 4)
                if let unit = row.unit { Text(unit).foregroundStyle(.secondary).fixedSize() }
            }
            .help(help)
        }
    }
}
