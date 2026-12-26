import SwiftUI
import PerchCore

/// One conversation row in an account card: a Codex task or a Claude desktop session.
struct SessionRow: Identifiable {
    enum Kind {
        case codex(CodexTask)
        case claude(ClaudeSession)
        case local(LocalProviderSession)
        case dshWeb(DshSession)
    }
    let kind: Kind

    var id: String {
        switch kind {
        case .codex(let task): return task.id
        case .claude(let session): return session.id
        case .local(let session): return session.id
        case .dshWeb(let session): return session.id
        }
    }
    var title: String {
        switch kind {
        case .codex(let task): return task.title
        case .claude(let session): return session.title
        case .local(let session): return session.title
        case .dshWeb(let session): return session.title
        }
    }
    var path: String? {
        switch kind {
        case .codex(let task): return task.rolloutPath
        case .claude(let session): return session.path
        case .local(let session): return session.path
        case .dshWeb: return nil
        }
    }
    var status: TaskStatus {
        switch kind {
        case .codex(let task): return task.status
        case .claude(let session): return session.status
        case .local(let session): return session.status
        case .dshWeb(let session): return session.status
        }
    }
    var updatedAt: Date? {
        switch kind {
        case .codex(let task): return task.updatedAt
        case .claude(let session): return session.updatedAt
        case .local(let session): return session.updatedAt
        case .dshWeb(let session): return session.updatedAt
        }
    }
    var isClaudeCode: Bool {
        guard case .claude(let session) = kind else { return false }
        return URL(fileURLWithPath: session.path).pathExtension == "jsonl"
            && URL(fileURLWithPath: session.path).lastPathComponent != "audit.jsonl"
    }
    /// A `codex exec` run, such as one a delegate skill started; these are not user conversations, so they are not notified.
    var isExec: Bool {
        guard case .codex(let task) = kind else { return false }
        return task.isExec
    }
    var isActive: Bool { status.isActive }
    var statusLabel: String {
        if case .dshWeb(let session) = kind { return session.statusLabel }
        if case .local = kind, status == .unknown { return "本地记录" }
        return status.label
    }
    /// Every row shows its status; the time is shown beside it, never instead of it.
    var age: String {
        let now = Date()
        guard let updatedAt else { return "时间未知" }
        // A file touched a moment ago can be a hair ahead of `now`; "0 秒后" reads wrong.
        if abs(now.timeIntervalSince(updatedAt)) < 60 { return "刚刚" }
        return Self.relative.localizedString(for: updatedAt, relativeTo: now)
    }
    var icon: String {
        switch status {
        case .running: return "ellipsis.circle"
        case .completed: return "checkmark.circle"
        case .waiting: return "hand.raised"
        case .failed: return "exclamationmark.circle"
        case .interrupted: return "pause.circle"
        case .unknown: return "circle.dashed"
        }
    }
    var tint: Color {
        switch status {
        case .running: return .accentColor
        case .waiting: return ReadableStatusColor.amber
        case .failed: return ReadableStatusColor.red
        default: return .secondary
        }
    }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .abbreviated
        return formatter
    }()
}

/// Align the status column and let conversation titles wrap without covering it.
struct SessionSummary: View {
    let row: SessionRow

    var body: some View {
        let attention = row.status == .waiting || row.status == .failed
        HStack(spacing: 6) {
            Image(systemName: row.icon).foregroundStyle(row.tint)
                .frame(width: 16, height: 20).accessibilityHidden(true)
            Text(verbatim: row.title).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .fontWeight(attention ? .medium : .regular)
                .foregroundStyle(row.status == .completed ? Color.secondary : Color.primary)
            if row.isClaudeCode {
                Text("Code").font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 0) {
                Text(verbatim: row.statusLabel)
                    .font(.caption).fontWeight(attention ? .semibold : .regular)
                    .foregroundStyle(attention ? row.tint : Color.secondary)
                Text(verbatim: row.age).font(.caption).foregroundStyle(.secondary)
            }.fixedSize()
        }
        .font(.callout)
    }
}

struct SessionRowView: View {
    @ObservedObject var perch: PerchModel
    let account: Account
    let row: SessionRow
    @State private var targeted = false

    var body: some View {
        SessionSummary(row: row)
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .modifier(PanelRow { perch.open(row, in: account) })
        .accessibilityHint("打开会话所在的客户端")
        .draggable(PanelDrag.session(row.id, accountID: account.id)) { DragChip(title: row.title) }
        .help(row.title + "\n" + (row.isClaudeCode
              ? "本机 Claude Code 历史；点击调出默认 Claude 客户端，目前不支持可靠直达此 Code 会话。拖动整行排序。"
              : "点击调出所属客户端；拖动整行排序（同一账号、同一状态分区）。"))
        .overlay(alignment: .top) {
            if targeted { Capsule().fill(Color.accentColor).frame(height: 2).offset(y: -2) }
        }
        .dropDestination(for: String.self) { items, _ in
            PanelDrag.dropSession(items, on: row, account: account, perch: perch)
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("打开") { perch.open(row, in: account) }
            if let path = row.path {
                Button("复制会话文件路径") { perch.copy(path) }
                Button("在 Finder 中显示") { perch.reveal(path) }
            }
        }
    }
}
