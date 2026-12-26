import SwiftUI
import PerchCore

extension QuotaFormat {
    static func percent(_ value: Double) -> String {
        if value > 0 && value < 1 { return "<1%" }
        if value > 99 && value < 100 { return ">99%" }
        return "\(Int(value.rounded(.toNearestOrEven)))%"
    }
}

/// Tick only while a countdown is visible. In particular, don't leave last
/// period's percentage on screen until a coarse periodic timer catches up.
struct QuotaSchedule: TimelineSchedule {
    let resets: [Date]

    func entries(from startDate: Date, mode: Mode) -> some Sequence<Date> {
        sequence(first: startDate) { date in
            guard let next = resets.lazy.filter({ $0 > date }).min() else {
                // On macOS, TimelineView can skip the final entry if there is no
                // following date. Keep the last reset drawable without polling.
                return date < .distantFuture && resets.contains(date) ? .distantFuture : nil
            }
            // Long waits show a fixed weekday until the final 24 hours.
            if next.timeIntervalSince(date) >= 86400 { return next.addingTimeInterval(-86399) }
            return min(next, date.addingTimeInterval(30))
        }
    }
}

struct QuotaRowView: View {
    let quota: QuotaDisplay

    var body: some View {
        Group {
            switch quota.value {
            case .windows(let windows)? where windows.isEmpty:
                Text("暂无数据").foregroundStyle(.secondary)
            case .windows(let windows)?:
                let cells = QuotaCell.cells(windows, for: quota)
                let layout = GridItem(.flexible(minimum: 0), spacing: 18, alignment: .topLeading)
                let resets = windows.compactMap(\.resetsAt)
                TimelineView(QuotaSchedule(resets: resets)) { context in
                    LazyVGrid(columns: [layout, layout], spacing: 8) {
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                            QuotaWindowView(cell: cell, now: context.date)
                        }
                    }
                }
                .id(resets)
            case .unlimited(let why)?:
                Text("不限").help(why)
            case .signedOut?:
                Text("未登录").foregroundStyle(ReadableStatusColor.amber)
            case .noData?:
                Text("没有返回额度").foregroundStyle(.secondary)
            case nil:
                Text(quota.liveFailed ? "暂无数据" : "查询中…")
                    .foregroundStyle(.secondary)
                    .help(quota.liveFailure ?? "正在查询额度")
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct QuotaCell {
    let title: String
    let window: QuotaWindow?

    /// Claude's local history may only include the week. Reserve its 5-hour
    /// slot without treating the absence of a reading as a zero allowance.
    static func cells(_ windows: [QuotaWindow], for quota: QuotaDisplay) -> [Self] {
        var cells: [Self] = []
        if quota.isClaude, quota.cached, !windows.contains(where: { $0.minutes == 300 }) {
            cells.append(Self(title: "5 小时", window: nil))
        }
        for window in windows {
            let period = switch window.minutes {
            case 300: "5 小时"
            case 1440: "每天"
            case 10080: "每周"
            default: window.duration
            }
            let title = window.pool.map { $0 + " · " + (window.minutes == 300 ? "5h" : period) } ?? period
            cells.append(Self(title: title, window: window))
        }
        return cells
    }

    func remaining(at now: Date) -> Double? {
        guard let window, !window.hasReset(now: now) else { return nil }
        return 100 - window.usedPercent
    }
}

/// Cache age belongs to the account header, separate from each window's reset time.
struct QuotaFreshnessView: View {
    let quota: QuotaDisplay

    var body: some View {
        Group {
            if quota.cached, let observed = quota.observedAt {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    HStack(spacing: 3) {
                        Text("缓存 \(QuotaFormat.age(observed, now: context.date))")
                        if quota.liveFailed {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(ReadableStatusColor.amber)
                                .accessibilityLabel("查询失败")
                        }
                    }
                    .help("缓存于 " + QuotaFormat.resetTimestamp(observed)
                        + (quota.liveFailure.map { "\n" + $0 } ?? ""))
                }
            } else if let failure = quota.liveFailure {
                Text("查询失败").foregroundStyle(ReadableStatusColor.amber).help(failure)
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .fixedSize()
    }
}

private struct AllowanceMeter: View {
    let remaining: Double

    var body: some View {
        Capsule().fill(Color.primary.opacity(0.09))
            .overlay(alignment: .leading) {
                GeometryReader { frame in
                    Capsule().fill(remaining <= 10 ? ReadableStatusColor.red : Color.primary.opacity(0.53))
                        .frame(width: frame.size.width * remaining / 100)
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
    }
}

private struct QuotaWindowView: View {
    let cell: QuotaCell
    let now: Date

    var body: some View {
        let remaining = cell.remaining(at: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: cell.title)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let remaining {
                    Text("剩余 " + QuotaFormat.percent(remaining))
                        .monospacedDigit().fontWeight(.medium)
                        .foregroundStyle(remaining <= 10 ? ReadableStatusColor.red : Color.primary)
                        .fixedSize()
                } else {
                    Text(cell.window == nil ? "暂无数据" : "已重置")
                        .foregroundStyle(.secondary).fixedSize()
                }
            }
            if let remaining {
                AllowanceMeter(remaining: remaining)
                Text(cell.window?.resetsAt.map { QuotaFormat.resetCountdown($0, now: now) } ?? "重置时间未知")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("用量待更新").font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(details)
    }

    private var details: String {
        guard let window = cell.window else {
            return "本地旧记录无法确认当前 5 小时用量。点击账号旁的刷新按钮同步。"
        }
        let used = QuotaFormat.percent(window.usedPercent)
        let left = QuotaFormat.percent(100 - window.usedPercent)
        let usage = window.hasReset(now: now) ? "旧周期已失效" : "已用 \(used)，剩余 \(left)"
        let time = window.resetsAt.map { "重置时间 " + QuotaFormat.resetTimestamp($0) }
        return "\(cell.title) · \(usage)\n" + (time ?? "重置时间未知")
    }
}
