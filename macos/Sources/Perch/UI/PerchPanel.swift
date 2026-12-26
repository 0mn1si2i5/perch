import SwiftUI
import PerchCore

struct PerchPanel: View {
    @ObservedObject var perch: PerchModel
    @ObservedObject var pet: PetModel
    @State private var page: Page = .accounts
    enum Page { case accounts, settings, newAccount, info }
    private static let panelWidth: CGFloat = 340
    private static let panelPadding: CGFloat = 14

    private var accent: Color { pet.usesCharacterTheme ? pet.theme.accent : .accentColor }
    private var title: String {
        switch page {
        case .accounts: return "Perch"
        case .settings: return "设置"
        case .info: return "信息"
        case .newAccount: return "新建账号"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if page == .accounts { waitingMenu }
                Spacer(minLength: 0)
                if page == .accounts, let insights = perch.insights {
                    insightsBadge(insights)
                }
            }
            // Keep one instance of every page, so navigation preserves scroll and expanded state.
            // The shared shell owns the size; long page contents scroll inside it.
            ZStack(alignment: .topLeading) {
                pageContent(.accounts) { cards }
                pageContent(.settings) { SettingsView(perch: perch, pet: pet) }
                pageContent(.info) { PanelInfoView(perch: perch) }
                pageContent(.newAccount) { NewAccountView(perch: perch) { page = .accounts } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let message = perch.message {
                HStack(alignment: .top, spacing: 6) {
                    Text(message).font(.callout).foregroundStyle(ReadableStatusColor.amber)
                        .lineLimit(2).help(message)
                    Spacer(minLength: 0)
                    Button { perch.dismissMessage() } label: { Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle()) }
                        .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary).accessibilityLabel("关闭提示").help("关闭提示")
                }
            }
            Divider()
            HStack(spacing: 14) {
                Button { toggle(.newAccount) } label: { Label("新建账号", systemImage: "plus").frame(height: 24) }
                    .foregroundStyle(page == .newAccount ? accent : Color.secondary)
                Spacer()
                Button { toggle(.info) } label: { footerIcon("info.circle") }
                    .foregroundStyle(page == .info ? accent : Color.secondary)
                    .help(page == .info ? "返回账号列表" : "信息")
                    .accessibilityLabel("信息")
                    .accessibilityValue(page == .info ? "已选中" : "未选中")
                Button { toggle(.settings) } label: { footerIcon("gearshape") }
                    .foregroundStyle(page == .settings ? accent : Color.secondary)
                    .help(page == .settings ? "返回账号列表" : "设置")
                    .accessibilityLabel("设置")
                    .accessibilityValue(page == .settings ? "已选中" : "未选中")
                if pet.enabled {
                    Button { pet.setVisible(!pet.visible) } label: {
                        footerIcon(pet.visible ? "pawprint.fill" : "pawprint")
                    }
                    .foregroundStyle(pet.visible ? accent : Color.secondary)
                    .help(pet.visible ? "隐藏桌宠" : "显示桌宠")
                    .accessibilityLabel("桌宠")
                    .accessibilityValue(pet.visible ? "已显示" : "已隐藏")
                }
            }
            .buttonStyle(.plain).font(.system(size: 12))
        }
        .padding(Self.panelPadding)
        .frame(width: Self.panelWidth, height: 570)
        .background {
            if pet.usesCharacterTheme { pet.theme.background } else {
                NativePanelMaterial()
                    .overlay(Color(nsColor: .windowBackgroundColor).opacity(0.35))
            }
        }
        .tint(pet.usesCharacterTheme ? pet.theme.accent : .accentColor)
        .accentColor(pet.usesCharacterTheme ? pet.theme.accent : nil)
        .preferredColorScheme(pet.usesCharacterTheme ? pet.theme.colorScheme : nil)
    }

    private func footerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .resizable().scaledToFit()
            .frame(width: 16, height: 16)
            .frame(width: 24, height: 24, alignment: .center)
            .contentShape(Rectangle())
    }

    private func toggle(_ destination: Page) {
        page = page == destination ? .accounts : destination
    }

    @ViewBuilder
    private var waitingMenu: some View {
        let sections = perch.waitingSections
        if !sections.isEmpty {
            let count = sections.reduce(0) { $0 + $1.rows.count }
            Menu {
                ForEach(sections, id: \.account.id) { section in
                    Section {
                        ForEach(section.rows) { row in
                            Button {
                                if let current = perch.waitingSession(row.id, in: section.account) {
                                    perch.open(current.row, in: current.account)
                                }
                            } label: {
                                Text(verbatim: row.title)
                            }
                        }
                    } header: {
                        Text(verbatim: "\(section.account.app.displayName) · \(perch.title(for: section.account))")
                    }
                }
            } label: {
                Text("待回应 \(count)").font(.callout.weight(.medium))
                    .foregroundStyle(ReadableStatusColor.amber)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("等你回应的会话")
            .accessibilityValue("\(count) 条")
            .help("查看最近会话中的待回应项，包含折叠的分组")
        }
    }

    private func insightsBadge(_ insights: InsightsSummary) -> some View {
        Button {
            if perch.insightsReportURL != nil {
                perch.openInsightsReport()
            } else {
                page = .settings
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 10))
                Text(InsightsPresentation.badgeText(insights))
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(maxWidth: 180, alignment: .trailing)
        }
        .buttonStyle(.plain)
        .help(InsightsPresentation.tooltip(insights, hasReport: perch.insightsReportURL != nil))
        .accessibilityLabel("使用诊断")
    }

    private func pageContent<Content: View>(_ destination: Page, @ViewBuilder content: () -> Content) -> some View {
        // A fixed text column prevents disclosure expansion from rewrapping every page.
        // Scrolling remains available without a legacy scroller taking layout space.
        ScrollView(.vertical, showsIndicators: false) {
            content()
                .frame(width: Self.panelWidth - 2 * Self.panelPadding - 8, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .opacity(page == destination ? 1 : 0)
        .disabled(page != destination)
        .allowsHitTesting(page == destination)
        .accessibilityHidden(page != destination)
    }

    private var cards: some View {
        VStack(spacing: 6) {
            if perch.accounts.isEmpty {
                Text("还没有账号，从下方新建。")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            ForEach(perch.groups, id: \.app) { group in
                GroupHeader(perch: perch, app: group.app, count: group.accounts.count)
                if !perch.collapsedApps.contains(group.app) {
                    ForEach(group.accounts) { account in
                        if account.id != group.accounts.first?.id { Divider() }
                        AccountCard(perch: perch, account: account)
                    }
                }
            }
        }
    }
}

/// Separate payloads keep account, group and session drops from affecting each other.
enum PanelDrag {
    static func account(_ id: String) -> String { "account:\(id)" }
    static func group(_ app: AppKind) -> String { "group:\(app.rawValue)" }

    static func session(_ id: String, accountID: String) -> String {
        // Encode IDs rather than splitting on punctuation that imported account IDs may contain.
        let data = try! JSONEncoder().encode([accountID, id])
        return "session:" + data.base64EncodedString()
    }

    static func dropSession(_ items: [String], on row: SessionRow, account: Account, perch: PerchModel) -> Bool {
        guard items.count == 1, let item = items.first, item.hasPrefix("session:"),
              let data = Data(base64Encoded: String(item.dropFirst("session:".count))),
              let ids = try? JSONDecoder().decode([String].self, from: data), ids.count == 2,
              ids[0] == account.id else { return false }
        return perch.moveSession(ids[1], before: row.id, in: account)
    }

    /// Handles a drop onto `app`'s header (target nil) or onto one of its accounts.
    static func drop(_ items: [String], on app: AppKind, account target: Account?, perch: PerchModel) -> Bool {
        guard let item = items.first else { return false }
        if item.hasPrefix("account:") {
            perch.moveAccount(String(item.dropFirst("account:".count)), before: target)
            return true
        }
        if item.hasPrefix("group:"), let moving = AppKind(rawValue: String(item.dropFirst("group:".count))) {
            perch.moveGroup(moving, before: app)
            return true
        }
        return false
    }
}

struct GroupHeader: View {
    @ObservedObject var perch: PerchModel
    let app: AppKind
    let count: Int
    @State private var targeted = false

    var body: some View {
        let collapsed = perch.collapsedApps.contains(app)
        // Not a Button: on macOS a Button swallows the drag gesture, so the header could not be dragged.
        HStack(spacing: 6) {
            if let icon = perch.icon(for: app) {
                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
            }
            Text(app.displayName).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            if collapsed {
                Text("\(count)").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            Spacer()
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(collapsed ? -90 : 0))
        }
        .padding(.horizontal, 4).padding(.vertical, 4)
        .contentShape(Rectangle())
        .background(targeted ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .modifier(PanelRow { withAnimation(.easeInOut(duration: 0.15)) { perch.toggleCollapsed(app) } })
        .accessibilityLabel(app.displayName)
        .accessibilityValue(collapsed ? "已收起，\(count) 个账号"
                                      : "已展开")
        .help(collapsed ? "展开 \(app.displayName)" : "收起 \(app.displayName)；拖动可调整分组顺序")
        .draggable(PanelDrag.group(app)) { DragChip(title: app.displayName) }
        .dropDestination(for: String.self) { items, _ in
            PanelDrag.drop(items, on: app, account: nil, perch: perch)
        } isTargeted: { targeted = $0 }
    }
}

/// Small drag preview; rendering a whole card as the preview made dragging stutter.
struct DragChip: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
            .foregroundStyle(.primary)
    }
}
