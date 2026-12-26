import AppKit
import Combine
import PerchCore

extension Launcher {
    /// Activation uses NSRunningApplication only: no Accessibility, AppleScript or input-monitoring permission.
    static func live() -> Launcher {
        Launcher(activate: { pid in
            let work = { () -> Bool in
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
                app.unhide()
                return app.activate(options: [.activateAllWindows])
            }
            return Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
        })
    }
}

/// Accounts, per-account Codex tasks, Claude sessions and the actions the panel offers.
final class PerchModel: ObservableObject {
    @Published var accounts: [Account] = []
    @Published var localCandidates: [LocalProviderCandidate] = []
    @Published var localLaunchUpdates: [LocalLaunchUpdate] = []
    @Published var localSessions: [String: [LocalProviderSession]] = [:]
    @Published private(set) var snapshots: [String: CodexSnapshot] = [:]
    @Published private(set) var claudeSessions: [String: [ClaudeSession]] = [:]
    @Published private(set) var runningIDs: Set<String> = []
    @Published private(set) var skippedImports: [String] = []
    /// Set when earlier API provider or custom client accounts were moved out of the account list.
    @Published private(set) var removedAccountsBackup: URL?
    @Published var message: String? {
        didSet { scheduleMessageDismissal() }
    }
    private var messageDismissal: DispatchWorkItem?
    private var panelVisible = false
    private let feedbackLifetime: TimeInterval
    private let notificationSender: (PerchNotice, @escaping (Bool) -> Void) -> Void
    private var notificationSequence: UInt64 = 0
    /// The system clipboard; tests pass a private one.
    let pasteboard: NSPasteboard
    /// Client groups in the panel, top to bottom, and which ones are folded. Both are saved in preferences.
    @Published private(set) var appOrder: [AppKind] =
        (UserDefaults.standard.stringArray(forKey: "appOrder") ?? []).compactMap(AppKind.init(rawValue:))
    @Published private(set) var collapsedApps: Set<AppKind> =
        Set((UserDefaults.standard.stringArray(forKey: "collapsedApps") ?? []).compactMap(AppKind.init(rawValue:)))
    private var appIcons: [AppKind: NSImage] = [:]
    /// Clients opened from the Dock whose data no account points at yet, minus ones the user dismissed.
    @Published private(set) var discovered: [AppKind] = []
    /// Current quota snapshots for both clients.
    @Published private(set) var quotas: [String: QuotaDisplay] = [:]
    @Published var refreshingQuotas: Set<String> = []
    @Published var providerUsage: [String: ProviderUsage] = [:]
    @Published var providerUsageErrors: [String: String] = [:]
    @Published var providerUsageCached: Set<String> = []
    let providerUsageCache: ProviderUsageCache
    @Published var dshSnapshots: [String: DshSnapshot] = [:]
    @Published var dshBalances: [String: DshBalances] = [:]
    @Published var dshErrors: [String: String] = [:]
    @Published var dshBusy: Set<String> = []
    @Published var dshInstallations: [DshInstallCandidate] = []
    @Published var dshScanning = false
    let dshService: DshService
    var dshReading: Set<String> = []
    var dshEpochs: [String: Int] = [:]
    @Published private(set) var insights: InsightsSummary?
    @Published private(set) var insightsReportURL: URL?
    private let insightsReader: InsightsSummaryReader
    @Published var automaticallySyncQuota = UserDefaults.standard.object(forKey: "automaticallySyncQuota") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automaticallySyncQuota, forKey: "automaticallySyncQuota") }
    }
    /// A system notification when a Codex or Claude conversation completes, fails or starts waiting for the owner.
    @Published var notifySessionChanges = UserDefaults.standard.object(forKey: "notifySessionChanges") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notifySessionChanges, forKey: "notifySessionChanges") }
    }
    private let claudeQuery: (URL, Bool) -> Result<ClaudeQuota.Answer, ClaudeQuota.Failure>
    private var quotaThrottle = QuotaThrottle()
    private var quotaRetryAfter: [String: Date] = [:]
    private var quotaTimer: Timer?
    private var dshBalanceTimer: Timer?
    private let quotaQueue = DispatchQueue(label: "com.omnis.perch.quota", qos: .utility, attributes: .concurrent)
    /// All Codex tasks across accounts, plus at most one task whose completion was observed this poll.
    var onTasks: (([CodexTask], CodexTask?) -> Void)?

    let store: AccountStore
    private let launcher: Launcher
    private var claudeReaders: [String: ClaudeDesktopSessionReader] = [:]
    private var claudeCodeReaders: [String: ClaudeSessionReader] = [:]
    private let sessionOrder: SessionOrderStore
    private var readers: [String: CodexReader] = [:]
    private var localReaders: [String: LocalProviderSessionReader] = [:]
    /// Claude account → the organization its last live query used. History samples are matched against it.
    private var claudeOrganizations: [String: String] = [:]
    // Local usage events do not all name their owner. After a login change
    // discard anything recorded before we observed the new identity.
    private var claudeCacheAfter: [String: Date] = [:]
    private var trackers: [String: SessionChangeTracker] = [:]
    private let worker = DispatchQueue(label: "com.omnis.perch.poll", qos: .utility)
    private var reading = false
    private var timer: Timer?
    private var launchCallbacks: [String: [(LaunchOutcome) -> Void]] = [:]

    init(store: AccountStore = .standard(), launcher: Launcher = .live(), feedbackLifetime: TimeInterval = 6,
         pasteboard: NSPasteboard = .general,
         claudeQuery: @escaping (URL, Bool) -> Result<ClaudeQuota.Answer, ClaudeQuota.Failure> = ClaudeQuota.live,
         notificationSender: @escaping (PerchNotice, @escaping (Bool) -> Void) -> Void = {
             PerchNotifications.shared.send($0, completion: $1)
         }) {
        self.claudeQuery = claudeQuery
        self.store = store
        self.providerUsageCache = ProviderUsageCache(root: store.root)
        self.dshService = DshService(root: store.root)
        self.insightsReader = InsightsSummaryReader(root: store.root)
        self.pasteboard = pasteboard
        self.accounts = store.accounts
        self.launcher = launcher
        self.sessionOrder = SessionOrderStore(root: store.root)
        self.feedbackLifetime = feedbackLifetime
        self.notificationSender = notificationSender
        do { try sessionOrder.load() }
        catch { message = "会话顺序读取失败：\(error.localizedDescription)" }
    }

    /// Background events remain visible outside the popover; denied notifications wait for the next opening,
    /// unless `fallback` is false because the panel already shows the same thing.
    func notify(title: String, body: String, action: PerchNotice.Action? = nil, fallback: Bool = true) {
        // Only a notice with a fallback may replace the panel message an earlier one is about to leave.
        if fallback { notificationSequence &+= 1 }
        let sequence = notificationSequence
        notificationSender(PerchNotice(title: title, body: body, action: action)) { [weak self] delivered in
            guard !delivered, fallback else { return }
            DispatchQueue.main.async {
                guard let self, self.notificationSequence == sequence else { return }
                self.message = "\(title)：\(body)"
            }
        }
    }

    func dismissMessage() { message = nil }

    private func scheduleMessageDismissal() {
        messageDismissal?.cancel()
        messageDismissal = nil
        guard panelVisible, message != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.message = nil }
        messageDismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + feedbackLifetime, execute: work)
    }

    func panelClosed() {
        panelVisible = false
        dismissMessage()
        schedulePolling()
    }

    /// Local reads run every 5 seconds while the panel is open and every 20 seconds while it is hidden.
    static func pollInterval(panelVisible: Bool) -> TimeInterval { panelVisible ? 5 : 20 }

    /// The current read interval, or nil before `start()`.
    var pollingInterval: TimeInterval? { timer?.timeInterval }

    private func schedulePolling() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval(panelVisible: panelVisible), repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    func start() {
        reload()
        refreshInsights()
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval(panelVisible: panelVisible), repeats: true) { [weak self] _ in
            self?.poll()
        }
        quotaTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            guard let self, self.automaticallySyncQuota else { return }
            self.refreshQuotas()
        }
        dshBalanceTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self, self.automaticallySyncQuota else { return }
            for account in self.accounts where account.dshWeb != nil { self.refreshDshBalances(account, manual: false) }
        }
        if automaticallySyncQuota { refreshQuotas() }
    }

    private func reload() {
        do { try store.load() } catch { message = "账号列表读取失败：\(error.localizedDescription)" }
        accounts = store.accounts
        skippedImports = store.skippedImports
        removedAccountsBackup = FileManager.default.fileExists(atPath: store.removedAccountsURL.path) ? store.removedAccountsURL : nil
        let cached = providerUsageCache.load()
        let validIDs = Set(accounts.map(\.id))
        providerUsageCache.prune(keeping: validIDs)
        for account in accounts where validIDs.contains(account.id) {
            if let usage = cached[account.id], providerUsage[account.id] == nil {
                providerUsage[account.id] = usage
                providerUsageCached.insert(account.id)
            }
        }
    }

    func refreshDiscovered() {
        // Discovery is now explicitly requested in New Account; previous banner dismissals
        // must not hide candidates from a user-initiated search.
        discovered = store.unclaimedDefaults()
    }

    /// Adds the Dock instance's default data as an account, named by the user.
    func addDiscovered(_ app: AppKind) {
        let alert = NSAlert()
        alert.messageText = "添加直接打开的 \(app.displayName)"
        alert.informativeText = "这是从程序坞或访达直接打开 \(app.displayName) 时使用的那份数据。Perch 只引用它，不移动、不复制。"
        let field = NSTextField(string: app.displayName)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "添加")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.addDefault(app: app, name: field.stringValue)
            accounts = store.accounts
            refreshDiscovered()
            poll()
        } catch {
            message = "添加失败：\(error.localizedDescription)"
        }
    }

    func isDefaultData(_ account: Account) -> Bool { store.isDefaultData(account) }

    /// Re-points an existing account at its client's default data, e.g. when that is the account actually in use.
    func useDefaultData(_ account: Account) {
        let alert = NSAlert()
        alert.messageText = "让“\(account.name)”改用直接打开的 \(account.app.displayName)？"
        alert.informativeText = "以后启动和读取对话都使用从程序坞直接打开时的那份数据。原来的数据目录保留在原处，不会删除：\n\(account.profilePath)"
        alert.addButton(withTitle: "改用")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.useDefaultData(id: account.id)
            accounts = store.accounts
            snapshots[account.id] = nil   // readers are keyed by session root, so the new data gets a fresh one
            claudeSessions[account.id] = nil
            trackers[account.id] = nil
            quotas[account.id] = nil
            claudeCacheAfter[account.id] = nil
            quotaThrottle.reset(account.id)
            quotaRetryAfter[account.id] = nil
            refreshDiscovered()
            poll()
        } catch {
            message = "改用默认数据失败：\(error.localizedDescription)"
        }
    }

    // MARK: Quota

    func panelOpened() {
        let wasHidden = !panelVisible
        panelVisible = true
        scheduleMessageDismissal()
        refreshInsights()
        if wasHidden, timer != nil {
            poll()   // the hidden interval can leave the list 20 seconds old
            schedulePolling()
        }
        refreshQuotas()
    }

    // MARK: Insights

    func refreshInsights() {
        let reader = insightsReader
        let home = store.home
        worker.async { [weak self] in
            let summary = reader.read()
            let reportURL = summary?.validatedReportURL(home: home)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.insights != summary { self.insights = summary }
                if self.insightsReportURL != reportURL { self.insightsReportURL = reportURL }
            }
        }
    }

    func openInsightsReport() {
        guard let url = insights?.validatedReportURL(home: store.home) else {
            insightsReportURL = nil
            message = "找不到诊断报告文件或路径不受支持。"
            return
        }
        if let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://")!) {
            NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard error != nil else { return }
                DispatchQueue.main.async {
                    NSWorkspace.shared.open(url)
                }
            }
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func revealInsightsReport() {
        guard let url = insights?.validatedReportURL(home: store.home) else {
            insightsReportURL = nil
            message = "找不到诊断报告文件或路径不受支持。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func refreshQuotas(manual: Bool = false) {
        for account in accounts { refreshQuota(account, manual: manual) }
    }

    func refreshQuota(_ account: Account, manual: Bool = true) {
        if account.dshWeb != nil {
            guard !refreshingQuotas.contains(account.id) else { return }
            if manual { quotaThrottle.reset(account.id) }
            guard quotaThrottle.allow(account.id, now: Date()) else { return }
            refreshDshBalances(account, manual: manual)
            return
        }
        if supportsProviderUsage(account) {
            // The Gemini app reports the same Antigravity quota; agy only runs when the owner asks for it.
            if account.app == .antigravity && !manual { return }
            guard !dataMissing(account), !refreshingQuotas.contains(account.id) else { return }
            if manual { quotaThrottle.reset(account.id) }
            guard quotaThrottle.allow(account.id, now: Date()) else { return }
            refreshProviderUsage(account)
            return
        }
        guard account.app.hasQuota, !dataMissing(account), !refreshingQuotas.contains(account.id) else { return }
        let now = Date()
        if let retry = quotaRetryAfter[account.id], retry > now {
            if manual { message = "Claude 正在限制查询，请在 \(QuotaFormat.resetTimestamp(retry)) 后重试。" }
            // A retry deadline only blocks the network request. The client can
            // switch logins in the same directory while it is in effect.
            quotaQueue.async { [weak self] in
                let owner = ClaudeQuota.signedInAccount(dataDir: URL(fileURLWithPath: account.profilePath))
                DispatchQueue.main.async {
                    guard let self, self.quotaRetryAfter[account.id] == retry,
                          self.accounts.contains(where: { $0.id == account.id && $0.profilePath == account.profilePath }) else { return }
                    let display = self.matchingClaudeQuota(account.id, owner: owner)
                        ?? QuotaDisplay.claude(nil, owner: owner).applyingClaude(.failure(.rateLimited(retry.timeIntervalSinceNow)), now: Date())
                    self.setQuota(display, for: account.id)
                }
            }
            return
        }
        if manual { quotaThrottle.reset(account.id) }
        let live = quotaThrottle.allow(account.id, now: now)
        if live { refreshingQuotas.insert(account.id) }
        let rollouts = (snapshots[account.id]?.tasks ?? []).sorted { $0.updatedAt > $1.updatedAt }.compactMap(\.rolloutPath).prefix(5)
        let organizations = claudeOrganizations
        let cacheAfter = claudeCacheAfter[account.id] ?? .distantPast
        let query = claudeQuery
        quotaQueue.async { [weak self] in
            let dataDir = URL(fileURLWithPath: account.profilePath)
            let owner = account.app == .claude ? ClaudeQuota.signedInAccount(dataDir: dataDir) : nil
            // History samples are kept per organization; never show another account's organization.
            let cache = account.app == .claude
                ? ClaudeQuotaCache.latest(dataDir: dataDir, organization: owner.flatMap { organizations[$0] },
                                          excluding: Set(organizations.filter { $0.key != owner }.values), after: cacheAfter)
                : QuotaCache.latest(rollouts: Array(rollouts))
            DispatchQueue.main.async {
                guard let self, self.accounts.contains(where: { $0.id == account.id && $0.profilePath == account.profilePath }) else { return }
                if account.app == .claude {
                    let current = self.matchingClaudeQuota(account.id, owner: owner)
                    if let cache, owner != nil,
                       cache.observedAt > (self.claudeCacheAfter[account.id] ?? .distantPast),
                       cache.observedAt > (current?.observedAt ?? .distantPast) {
                        var display = QuotaDisplay.claude(cache, owner: owner)
                        display.liveFailure = current?.liveFailure
                        self.setQuota(display, for: account.id)
                    } else if current == nil { self.setQuota(.claude(nil, owner: owner), for: account.id) }
                } else {
                    let display = QuotaDisplay.withCache(self.quotas[account.id], cache)
                    self.setQuota(display ?? (live ? .empty : nil), for: account.id)
                }
            }
            guard live else { return }
            if account.app == .claude {
                let result = query(dataDir, manual)
                let currentOwner = ClaudeQuota.signedInAccount(dataDir: dataDir)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.refreshingQuotas.remove(account.id)
                    guard self.accounts.contains(where: { $0.id == account.id && $0.profilePath == account.profilePath }) else { return }
                    if case .failure(.rateLimited(let delay)) = result { self.quotaRetryAfter[account.id] = Date().addingTimeInterval(delay) }
                    else { self.quotaRetryAfter[account.id] = nil }
                    // A response may arrive after the owner has already switched.
                    let answer = try? result.get()
                    guard currentOwner == owner, answer == nil || answer?.account == currentOwner else {
                        // Retain the identity even without a reading: the owner can
                        // switch back before our next refresh, leaving newer history.
                        self.claudeCacheAfter[account.id] = Date()
                        var empty = QuotaDisplay.claude(nil, owner: currentOwner)
                        empty.liveFailure = "登录状态已变化，请刷新额度。"
                        self.setQuota(empty, for: account.id)
                        return
                    }
                    if let answer { self.claudeOrganizations[answer.account] = answer.organization }
                    let current = QuotaDisplay.claude(self.quotas[account.id], signedIn: owner) ?? .claude(nil, owner: owner)
                    self.setQuota(current.applyingClaude(result, now: Date()), for: account.id)
                }
            } else {
                let result = CodexQuota.live(account)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.refreshingQuotas.remove(account.id)
                    guard self.accounts.contains(where: { $0.id == account.id && $0.profilePath == account.profilePath }) else { return }
                    self.setQuota((self.quotas[account.id] ?? .empty).applying(result, now: Date()), for: account.id)
                }
            }
        }
    }

    private func matchingClaudeQuota(_ id: String, owner: String?) -> QuotaDisplay? {
        if let previous = quotas[id], previous.owner != owner { claudeCacheAfter[id] = Date() }
        return QuotaDisplay.claude(quotas[id], signedIn: owner)
    }

    private func setQuota(_ display: QuotaDisplay?, for id: String) {
        if quotas[id] != display { quotas[id] = display }
    }

    // MARK: Polling

    func poll() {
        pollDsh()
        guard !reading else { return }
        reading = true
        let accounts = self.accounts
        let codex = accounts.filter { $0.app == .codex }.map { ($0.id, reader(for: $0)) }
        let claude = accounts.filter { $0.app == .claude }.map { ($0.id, claudeReader(for: $0), claudeCodeReader(for: $0)) }
        let providers = accounts.filter { $0.localProvider != nil && $0.dshWeb == nil }.map { ($0.id, localReader(for: $0)) }
        worker.async { [weak self] in
            let processes = ProcessMatcher.snapshot() ?? []
            let running = Set(accounts.filter {
                guard $0.dshWeb == nil else { return false }
                return $0.localProvider != nil ? LocalProviderLauncher.isRunning($0, processes: processes)
                    : ($0.app.hasQuota && ProcessMatcher.owner(of: $0.profilePath, in: processes) != nil)
            }.map(\.id))
            var snapshots: [String: CodexSnapshot] = [:]
            for (id, reader) in codex { snapshots[id] = reader.read(appRunning: running.contains(id)) }
            var sessions: [String: [ClaudeSession]] = [:]
            for (id, reader, codeReader) in claude {
                let desktop = reader.recent(appRunning: running.contains(id))
                let desktopIDs = Set(desktop.map(\.id))
                let code = (codeReader?.recent() ?? []).filter { !desktopIDs.contains($0.id) }
                sessions[id] = Array((desktop + code).sorted { $0.updatedAt > $1.updatedAt }.prefix(30))
            }
            let local = Dictionary(uniqueKeysWithValues: providers.map { ($0.0, $0.1.recent()) })
            DispatchQueue.main.async {
                if let self {
                    let valid = local.filter { key, _ in accounts.first { $0.id == key } == self.accounts.first { $0.id == key } }
                    if self.localSessions != valid { self.localSessions = valid }
                }
                self?.apply(snapshots: snapshots, running: running, sessions: sessions, readAccounts: accounts) }
        }
    }

    /// Internal so tests can feed a poll result without real client data.
    func apply(snapshots: [String: CodexSnapshot], running: Set<String>, sessions: [String: [ClaudeSession]], readAccounts: [Account]) {
        reading = false
        // A profile relocated while this read was in flight must not receive its old sessions.
        let live = Set(accounts.filter { account in
            readAccounts.contains { $0.id == account.id && $0.profilePath == account.profilePath && $0.sessionRoot == account.sessionRoot }
        }.map(\.id))
        let snapshots = snapshots.filter { live.contains($0.key) }
        if self.snapshots != snapshots { self.snapshots = snapshots }
        let running = running.intersection(live).union(accounts.filter {
            $0.dshWeb != nil && dshSnapshots[$0.id]?.running == true
        }.map(\.id))
        if runningIDs != running { runningIDs = running }
        let sessions = sessions.filter { live.contains($0.key) }
        if claudeSessions != sessions { claudeSessions = sessions }
        trackers = trackers.filter { live.contains($0.key) }
        if quotas.keys.contains(where: { !live.contains($0) }) { quotas = quotas.filter { live.contains($0.key) } }
        var changes: [(account: Account, row: SessionRow)] = []
        for account in accounts where live.contains(account.id) {
            let rows: [SessionRow]
            switch account.app {
            case .codex:
                // An unreadable database says nothing about the tasks; keep the last statuses until it reads again.
                guard let snapshot = snapshots[account.id], snapshot.available else { continue }
                rows = snapshot.tasks.map { SessionRow(kind: .codex($0)) }
            case .claude:
                guard let list = sessions[account.id] else { continue }
                rows = list.map { SessionRow(kind: .claude($0)) }
            default:
                continue
            }
            let found = trackers[account.id, default: SessionChangeTracker()].update(rows.map { ($0.id, $0.status) })
            changes += found.compactMap { change in rows.first { $0.id == change.id }.map { (account, $0) } }
        }
        let completed = changes.lazy.compactMap { change -> CodexTask? in
            guard case .codex(let task) = change.row.kind, task.status == .completed else { return nil }
            return task
        }.first
        publishPetTasks(completed: completed)
        if notifySessionChanges {
            // Claude Code history and `codex exec` runs are left out: Claude notifies for its Code sessions itself,
            // and delegate runs are what the subagent panel shows.
            notifySessions(changes.filter { !$0.row.isClaudeCode && !$0.row.isExec })
        }
    }

    /// Web reads complete independently of file polling. A configuration change invalidates in-flight results.
    func applyDsh(_ snapshot: DshSnapshot, for account: Account) {
        guard isCurrentDsh(account) else { return }
        dshSnapshots[account.id] = snapshot
        if snapshot.running { runningIDs.insert(account.id) } else { runningIDs.remove(account.id) }
        var completed: CodexTask?
        if snapshot.running && !snapshot.cached {
            let found = trackers[account.id, default: SessionChangeTracker()].update(snapshot.sessions.map { ($0.id, $0.status) })
            let changes = found.compactMap { change -> (account: Account, row: SessionRow)? in
                snapshot.sessions.first { $0.id == change.id }.map { (account, SessionRow(kind: .dshWeb($0))) }
            }
            completed = changes.lazy.compactMap { change -> CodexTask? in
                guard case .dshWeb(let session) = change.row.kind, session.status == .completed else { return nil }
                return Self.petTask(session, account: account)
            }.first
            if notifySessionChanges { notifySessions(changes) }
        }
        publishPetTasks(completed: completed)
    }

    private static func petTask(_ session: DshSession, account: Account) -> CodexTask {
        CodexTask(id: "dsh:\(account.id):\(session.id)", title: session.title, status: session.status,
                  turnID: "", updatedAt: session.updatedAt, source: "DeepSeek Harness")
    }

    private func publishPetTasks(completed: CodexTask? = nil) {
        let web = accounts.filter { $0.dshWeb != nil }.flatMap { account -> [CodexTask] in
            guard let snapshot = dshSnapshots[account.id], snapshot.running, !snapshot.cached else { return [] }
            return snapshot.sessions.map { Self.petTask($0, account: account) }
        }
        onTasks?(snapshots.values.flatMap(\.tasks) + web, completed)
    }

    func resetDshState(_ accountID: String) {
        dshEpochs[accountID, default: 0] += 1
        dshSnapshots[accountID] = nil
        dshBalances[accountID] = nil
        dshErrors[accountID] = nil
        trackers[accountID] = nil
        providerUsage[accountID] = nil
        providerUsageErrors[accountID] = nil
        providerUsageCached.remove(accountID)
        localSessions[accountID] = nil
        runningIDs.remove(accountID)
        quotaThrottle.reset(accountID)
        publishPetTasks()
    }

    /// One notification per poll: a single change opens its conversation when clicked, several open the panel.
    private func notifySessions(_ changes: [(account: Account, row: SessionRow)]) {
        guard let first = changes.first else { return }
        let line = { (change: (account: Account, row: SessionRow)) in "\(change.account.name)：\(change.row.title.prefix(60))" }
        if changes.count == 1 {
            let title: String
            switch first.row.status {
            case .waiting: title = "对话在等你回应"
            case .failed: title = "对话遇到问题"
            default: title = "对话已完成"
            }
            notify(title: title, body: line(first), action: .openSession(accountID: first.account.id, sessionID: first.row.id),
                   fallback: false)
        } else {
            let lines = changes.prefix(3).map { line($0) + " · " + $0.row.status.label }
                + (changes.count > 3 ? ["另有 \(changes.count - 3) 个"] : [])
            notify(title: "\(changes.count) 个对话有新状态", body: lines.joined(separator: "\n"), fallback: false)
        }
    }

    /// A clicked notification. Returns false when the panel should open instead.
    func perform(_ action: PerchNotice.Action) -> Bool {
        switch action {
        case .openSession(let accountID, let sessionID):
            guard let account = accounts.first(where: { $0.id == accountID }) else { return false }
            if let row = rows(for: account).first(where: { $0.id == sessionID }) { open(row, in: account) } else { launch(account) }
            return true
        }
    }

    private func reader(for account: Account) -> CodexReader {
        if let reader = readers[account.sessionRoot] { return reader }
        let reader = CodexReader(home: URL(fileURLWithPath: account.sessionRoot))
        readers[account.sessionRoot] = reader
        return reader
    }

    private func localReader(for account: Account) -> LocalProviderSessionReader {
        let key = account.app.rawValue + ":" + account.sessionRoot
        if let reader = localReaders[key] { return reader }
        let reader = LocalProviderSessionReader(account: account, home: store.home)
        localReaders[key] = reader
        return reader
    }

    private func claudeReader(for account: Account) -> ClaudeDesktopSessionReader {
        if let reader = claudeReaders[account.profilePath] { return reader }
        let reader = ClaudeDesktopSessionReader(profileRoot: URL(fileURLWithPath: account.profilePath))
        claudeReaders[account.profilePath] = reader
        return reader
    }

    /// The original machine-wide Code history remains visible under the default client slot.
    /// This is a display convention, not proof that Code and desktop use the same login.
    /// Never attach it to the first account or an isolated desktop profile.
    private func claudeCodeReader(for account: Account) -> ClaudeSessionReader? {
        let profile = URL(fileURLWithPath: account.profilePath).standardizedFileURL.resolvingSymlinksInPath()
        let defaultProfile = URL(fileURLWithPath: AppKind.claude.defaultProfilePath(home: store.home))
            .standardizedFileURL.resolvingSymlinksInPath()
        guard profile == defaultProfile else { return nil }
        let root = URL(fileURLWithPath: store.home).appendingPathComponent(".claude/projects")
        if let reader = claudeCodeReaders[root.path] { return reader }
        let reader = ClaudeSessionReader(projectsRoot: root)
        claudeCodeReaders[root.path] = reader
        return reader
    }

    /// Moves within one account and activity section, preserving the active/finished split.
    @discardableResult
    func moveSession(_ id: String, before target: String, in account: Account) -> Bool {
        guard accounts.contains(where: { $0.id == account.id }) else { return false }
        let rows = rows(for: account)
        guard let source = rows.first(where: { $0.id == id }), let destination = rows.first(where: { $0.id == target }),
              source.isActive == destination.isActive else { return false }
        do {
            let changed = try sessionOrder.move(id, before: target, accountID: account.id, currentIDs: rows.map(\.id))
            if changed { objectWillChange.send() }
            return changed
        } catch {
            message = "调整会话顺序失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: Actions

    func launch(_ account: Account, then: ((LaunchOutcome) -> Void)? = nil) {
        if account.dshWeb != nil { launchDsh(account, then: then); return }
        if launchCallbacks[account.id] != nil {
            if let then { launchCallbacks[account.id]?.append(then) }
            return
        }
        launchCallbacks[account.id] = then.map { [$0] } ?? []
        let launcher = self.launcher
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = launcher.launch(account)
            DispatchQueue.main.async {
                guard let self else { return }
                let callbacks = self.launchCallbacks.removeValue(forKey: account.id) ?? []
                if case .failed(let text) = outcome {
                    self.notify(title: "启动失败", body: text)
                } else {
                    do { try self.store.markLaunched(id: account.id, at: Date()) } catch {
                        self.notify(title: "记录启动时间失败", body: error.localizedDescription)
                    }
                    self.accounts = self.store.accounts
                }
                callbacks.forEach { $0(outcome) }
                self.poll()
            }
        }
    }

    /// Brings the account's client forward; opens the conversation link only when it cannot reach the wrong instance.
    /// Codex instances are counted from a fresh process list, so a Codex started outside Perch also counts.
    func open(_ row: SessionRow, in account: Account) {
        if case .dshWeb = row.kind { launchDsh(account); return }
        launch(account) { outcome in
            if case .local = row.kind {
                if case .failed = outcome {} else { self.message = "已打开客户端，请在客户端选择会话。" }
                return
            }
            guard case .activated = outcome else { return }
            switch row.kind {
            case .codex(let task):
                DispatchQueue.global(qos: .userInitiated).async {
                    let action = Self.runningCodexInstances().map {
                        SessionRouting.codex(threadID: task.id, runningCodexInstances: $0)
                    } ?? .activateOnly
                    DispatchQueue.main.async {
                        if case .openURL(let url) = action { NSWorkspace.shared.open(url) }
                        else { self.message = "已调出所属账号；多个 Codex 实例运行时，请在客户端选择会话。" }
                    }
                }
                return
            case .local:
                self.message = "已打开客户端，请在客户端选择会话。"
            case .claude:
                self.message = row.isClaudeCode
                    ? "已调出 Claude；这是本机 Code 历史，目前不支持可靠直达桌面会话。"
                    : "已调出所属 Claude；请在客户端选择会话。"
            case .dshWeb:
                break
            }
        }
    }

    /// Main Codex/ChatGPT processes currently running, or nil when the process list is unavailable.
    private static func runningCodexInstances() -> Int? {
        ProcessMatcher.snapshot()?.filter { process in
            !process.args.contains(" --type=") && !process.args.contains("crashpad_handler")
                && (process.args.contains("/ChatGPT.app/Contents/MacOS/") || process.args.contains("/Codex.app/Contents/MacOS/"))
        }.count
    }

    /// Pet double-click: the Codex account with an active task, else the first Codex account, else any account.
    func openBusiestAccount() {
        let codex = accounts.filter { $0.app == .codex }
        let busy = codex.first { account in
            snapshots[account.id]?.tasks.contains { $0.status == .running || $0.status == .waiting } == true
        }
        let busyProvider = accounts.first { account in rows(for: account).contains { $0.isActive } }
        if let account = busy ?? busyProvider ?? codex.first ?? accounts.first { launch(account) }
    }

    func copy(_ path: String) {
        pasteboard.clearContents()
        pasteboard.setString(Self.resolved(path), forType: .string)
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Self.resolved(path))])
    }

    /// Codex may record paths under the short /tmp alias; show the real location.
    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    // MARK: Account management

    @discardableResult
    func create(name: String, app: AppKind) -> Bool {
        do {
            let account = try store.create(name: name, app: app)
            accounts = store.accounts
            launch(account)
            return true
        } catch {
            message = "新建失败：\(error.localizedDescription)"
            return false
        }
    }

    func rename(_ account: Account) {
        let alert = NSAlert()
        alert.messageText = "给“\(account.name)”改名"
        let field = NSTextField(string: account.name)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "改名")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.rename(id: account.id, to: field.stringValue)
            accounts = store.accounts
        } catch {
            message = "改名失败：\(error.localizedDescription)"
        }
    }

    func delete(_ account: Account) {
        let alert = NSAlert()
        alert.messageText = "删除账号“\(account.name)”？"
        let box = NSButton(checkboxWithTitle: "同时把数据目录移到废纸篓", target: nil, action: nil)
        if account.dshWeb != nil {
            alert.informativeText = "只移除 Perch 中的记录。dsh 服务继续运行，数据目录与原客户端配置不受影响。需要停止服务时，请先使用账号菜单里的停止操作。"
        } else if store.isDefaultData(account) || account.localProvider != nil {
            // The Dock instance's data is never offered for the Trash.
            alert.informativeText = "只删除 Perch 里的账号。直接打开 \(account.app.displayName) 时使用的数据不受影响。"
        } else {
            alert.informativeText = "只删除 Perch 里的账号槽，客户端数据目录默认保留。"
            alert.accessoryView = box
        }
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.delete(id: account.id, moveDataToTrash: box.state == .on)
        } catch {
            message = "删除失败：\(error.localizedDescription)"
        }
        accounts = store.accounts
        snapshots[account.id] = nil
        claudeCacheAfter[account.id] = nil
        providerUsage[account.id] = nil
        providerUsageErrors[account.id] = nil
        providerUsageCached.remove(account.id)
        providerUsageCache.remove(accountID: account.id)
        if account.dshWeb != nil { resetDshState(account.id) }
        refreshDiscovered()
    }

    func relocate(_ account: Account) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.prompt = "使用这个目录"
        panel.message = "选择“\(account.name)”的客户端数据目录（--user-data-dir）"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.relocate(id: account.id, profilePath: url.path)
            accounts = store.accounts
            quotas[account.id] = nil
            claudeCacheAfter[account.id] = nil
            trackers[account.id] = nil   // the new folder's conversations are a new baseline
            quotaThrottle.reset(account.id)
            quotaRetryAfter[account.id] = nil
            poll()
        } catch {
            message = "重新定位失败：\(error.localizedDescription)"
        }
    }

    // MARK: Groups

    var groups: [AccountGroups.Group] { AccountGroups.ordered(accounts, order: appOrder) }

    func toggleCollapsed(_ app: AppKind) {
        if collapsedApps.contains(app) { collapsedApps.remove(app) } else { collapsedApps.insert(app) }
        UserDefaults.standard.set(collapsedApps.map(\.rawValue).sorted(), forKey: "collapsedApps")
    }

    func moveGroup(_ app: AppKind, before target: AppKind?) {
        appOrder = AccountGroups.move(app, before: target, in: groups.map(\.app))
        UserDefaults.standard.set(appOrder.map(\.rawValue), forKey: "appOrder")
    }

    /// Reorders within one client group only; a drop onto another client's account is ignored.
    func moveAccount(_ id: String, before target: Account?) {
        guard let moving = accounts.first(where: { $0.id == id }) else { return }
        if let target, target.app != moving.app { return }
        // Dropping on the group's tail puts it after that group's last account.
        let next = target?.id ?? accounts.drop { $0.id != groups.first { $0.app == moving.app }?.accounts.last?.id }
            .dropFirst().first?.id
        do {
            try store.move(id: id, before: next)
            accounts = store.accounts
        } catch {
            message = "调整顺序失败：\(error.localizedDescription)"
        }
    }

    /// The installed client's own icon, as shown in Finder.
    func icon(for app: AppKind) -> NSImage? {
        if let cached = appIcons[app] { return cached }
        let names: [String]
        switch app {
        case .gemini, .geminiApp: names = ["Gemini.app"]
        case .antigravity: names = ["Antigravity.app"]
        case .deepseek: names = ["DSH Desktop.app"]
        default: names = []
        }
        let installed = AppLocator.locate(app) ?? AppLocator.searchRoots().flatMap { root in
            names.map { root.appendingPathComponent($0) }
        }.first { FileManager.default.fileExists(atPath: $0.path) }
        let image: NSImage
        if let installed {
            image = NSWorkspace.shared.icon(forFile: installed.path)
        } else if app == .antigravity,
                  let url = Bundle.main.url(forResource: "antigravity", withExtension: "png", subdirectory: "providers"),
                  let logo = NSImage(contentsOf: url) {
            image = logo
        } else {
            let symbol: String
            switch app {
            case .gemini, .geminiApp: symbol = "sparkles"
            case .antigravity: symbol = "a.circle.fill"
            case .deepseek: symbol = "d.circle.fill"
            default: symbol = "app"
            }
            guard let fallback = NSImage(systemSymbolName: symbol, accessibilityDescription: app.displayName) else { return nil }
            image = fallback
        }
        appIcons[app] = image
        return image
    }

    // MARK: View helpers

    func title(for account: Account) -> String {
        account.name
    }

    func dataMissing(_ account: Account) -> Bool {
        if account.dshWeb?.mode == .external { return false }
        return !FileManager.default.fileExists(atPath: account.profilePath)
    }

    // Resolve each row in its account. Two clients can report the same session ID.
    struct WaitingSection {
        let account: Account
        let rows: [SessionRow]
    }

    var waitingSections: [WaitingSection] {
        groups.flatMap(\.accounts).compactMap { account in
            let waiting = unorderedRows(for: account).filter { $0.status == .waiting }
            guard !waiting.isEmpty else { return nil }
            // Ranks depend only on ID. Filtering first preserves the relative order of ties.
            let ordered = waiting.count == 1 ? waiting
                : sessionOrder.ordered(waiting, accountID: account.id, id: { $0.id })
            return WaitingSection(account: account, rows: ordered)
        }
    }

    // A poll or profile change can invalidate a menu item while the menu is open.
    func waitingSession(_ id: String, in previous: Account) -> (account: Account, row: SessionRow)? {
        guard let account = accounts.first(where: { $0.id == previous.id }),
              account.app == previous.app, account.profilePath == previous.profilePath,
              account.sessionRoot == previous.sessionRoot,
              let row = unorderedRows(for: account).first(where: { $0.id == id && $0.status == .waiting })
        else { return nil }
        return (account, row)
    }

    func rows(for account: Account) -> [SessionRow] {
        sessionOrder.ordered(unorderedRows(for: account), accountID: account.id, id: { $0.id })
    }

    private func unorderedRows(for account: Account) -> [SessionRow] {
        if account.dshWeb != nil {
            return (dshSnapshots[account.id]?.sessions ?? []).map { SessionRow(kind: .dshWeb($0)) }
        }
        switch account.app {
        case .codex: return (snapshots[account.id]?.tasks ?? []).map { SessionRow(kind: .codex($0)) }
        case .claude: return (claudeSessions[account.id] ?? []).map { SessionRow(kind: .claude($0)) }
        default: return (localSessions[account.id] ?? []).map { SessionRow(kind: .local($0)) }
        }
    }

    func emptyText(for account: Account) -> String {
        if account.dshWeb != nil { return dshSnapshots[account.id]?.detail ?? "打开网页启动或恢复连接；也可在配置中连接已有实例。" }
        switch account.app {
        case .codex:
            guard let snapshot = snapshots[account.id] else { return "正在读取…" }
            return snapshot.available ? "还没有对话" : snapshot.detail
        case .claude:
            return claudeSessions[account.id] == nil ? "正在读取…" : "还没有本地会话"
        case .gemini, .antigravity, .deepseek: return "还没有本地会话"
        case .geminiApp: return "Gemini 内的 Antigravity；与 CLI 分别保留启动入口"
        }
    }

}
