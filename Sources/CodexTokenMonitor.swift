import Cocoa
import Foundation

struct ThreadSnapshot {
    let id: String
    let title: String
    let model: String
    let reasoningEffort: String
    let tokensUsed: Int
    let updatedAt: String
}

struct GoalSnapshot {
    let status: String
    let tokenBudget: Int?
    let tokensUsed: Int
    let remaining: Int?
    let objective: String
    let updatedAt: String
}

struct MonitorSettings: Codable {
    var tokenLimit: Int?
    var refreshSeconds: Double?
}

struct QuotaStatus: Codable {
    struct Account: Codable {
        let type: String?
        let email: String?
        let planType: String?
    }

    struct Window: Codable {
        let label: String?
        let usedPercent: Double?
        let remainingPercent: Double?
        let windowDurationMins: Int?
        let resetsAt: Int?
        let resetsAtLocal: String?
    }

    let ok: Bool
    let error: String?
    let fetchedAt: String?
    let account: Account?
    let planType: String?
    let limitId: String?
    let rateLimitReachedType: String?
    let primary: Window?
    let secondary: Window?
}

final class CodexStore {
    private let home = FileManager.default.homeDirectoryForCurrentUser.path

    var stateDb: String {
        "\(home)/.codex/state_5.sqlite"
    }

    var goalsDb: String {
        "\(home)/.codex/goals_1.sqlite"
    }

    var configPath: String {
        "\(home)/.codex/token-monitor.json"
    }

    func loadSettings() -> MonitorSettings {
        let url = URL(fileURLWithPath: configPath)
        guard let data = try? Data(contentsOf: url) else {
            return MonitorSettings(tokenLimit: 3000000, refreshSeconds: 15)
        }
        return (try? JSONDecoder().decode(MonitorSettings.self, from: data))
            ?? MonitorSettings(tokenLimit: 3000000, refreshSeconds: 15)
    }

    func ensureSettingsFile() {
        let url = URL(fileURLWithPath: configPath)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let settings = MonitorSettings(tokenLimit: 3000000, refreshSeconds: 15)
        guard let data = try? JSONEncoder.pretty.encode(settings) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    func latestThread() -> ThreadSnapshot? {
        let sql = """
        select id,
               replace(replace(coalesce(title,''), char(10), ' '), '|', '/'),
               coalesce(model,''),
               coalesce(reasoning_effort,''),
               tokens_used,
               datetime(updated_at_ms/1000,'unixepoch','localtime')
        from threads
        order by updated_at_ms desc
        limit 1;
        """
        guard let row = runSqlite(dbPath: stateDb, sql: sql).first else { return nil }
        let parts = row.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 6 else { return nil }
        return ThreadSnapshot(
            id: parts[0],
            title: parts[1],
            model: parts[2],
            reasoningEffort: parts[3],
            tokensUsed: Int(parts[4]) ?? 0,
            updatedAt: parts[5]
        )
    }

    func latestGoal() -> GoalSnapshot? {
        guard FileManager.default.fileExists(atPath: goalsDb) else { return nil }
        let sql = """
        select status,
               coalesce(token_budget, ''),
               tokens_used,
               case when token_budget is null then '' else token_budget - tokens_used end,
               replace(replace(coalesce(objective,''), char(10), ' '), '|', '/'),
               datetime(updated_at_ms/1000,'unixepoch','localtime')
        from thread_goals
        order by updated_at_ms desc
        limit 1;
        """
        guard let row = runSqlite(dbPath: goalsDb, sql: sql).first else { return nil }
        let parts = row.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 6 else { return nil }
        return GoalSnapshot(
            status: parts[0],
            tokenBudget: Int(parts[1]),
            tokensUsed: Int(parts[2]) ?? 0,
            remaining: Int(parts[3]),
            objective: parts[4],
            updatedAt: parts[5]
        )
    }

    private func runSqlite(dbPath: String, sql: String) -> [String] {
        guard FileManager.default.fileExists(atPath: dbPath) else { return [] }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-readonly", "-separator", "|", dbPath, sql]
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init) ?? []
    }
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let store = CodexStore()
    private let demoMode = CommandLine.arguments.contains("--demo")
    private var refreshingQuota = false
    private var timer: Timer?
    private var lastThread: ThreadSnapshot?
    private var lastGoal: GoalSnapshot?
    private var quotaStatus: QuotaStatus?
    private var settings = MonitorSettings(tokenLimit: 3000000, refreshSeconds: 15)
    private var window: NSWindow?
    private let textView = NSTextView()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if !demoMode { store.ensureSettingsFile() }
        configureMenu()
        configureWindow()
        refresh()
        showWindow()
        timer = Timer.scheduledTimer(withTimeInterval: settings.refreshSeconds ?? 15, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    private func configureMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Refresh", action: #selector(refreshAction), keyEquivalent: "r"))
        menu.addItem(NSMenuItem(title: "Show Details", action: #selector(showDetails), keyEquivalent: "d"))
        menu.addItem(NSMenuItem(title: "Open Monitor Settings", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Open Codex Config", action: #selector(openCodexConfig), keyEquivalent: "c"))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))
        statusItem.menu = menu
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    }

    private func configureWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 390),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Codex Token Monitor"
        window.center()

        let container = NSView(frame: window.contentView?.bounds ?? .zero)
        container.autoresizingMask = [.width, .height]

        let title = NSTextField(labelWithString: "Codex Token Monitor")
        title.font = NSFont.systemFont(ofSize: 24, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(
            labelWithString: demoMode ? "Demo · fictional quota data" : "Local Codex usage and quota"
        )
        subtitle.font = NSFont.systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        let refreshButton = NSButton(title: "Refresh", target: self, action: #selector(refreshAction))
        refreshButton.bezelStyle = .rounded
        refreshButton.translatesAutoresizingMaskIntoConstraints = false

        let settingsButton = NSButton(title: "Settings", target: self, action: #selector(openSettings))
        settingsButton.bezelStyle = .rounded
        settingsButton.isEnabled = !demoMode
        settingsButton.translatesAutoresizingMaskIntoConstraints = false

        textView.isEditable = false
        textView.isSelectable = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 12, height: 12)

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(title)
        container.addSubview(subtitle)
        container.addSubview(refreshButton)
        container.addSubview(settingsButton)
        container.addSubview(scroll)
        window.contentView = container

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22),
            title.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),

            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),

            settingsButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -22),
            settingsButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),

            refreshButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -8),
            refreshButton.centerYAnchor.constraint(equalTo: settingsButton.centerYAnchor),

            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -22),
            scroll.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 18),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -22)
        ])

        self.window = window
    }

    @objc private func refreshAction() {
        refresh()
    }

    private func refresh() {
        if demoMode {
            quotaStatus = loadDemoQuota()
            updateMenuTitle()
            updateWindowText()
            return
        }
        settings = store.loadSettings()
        lastThread = store.latestThread()
        lastGoal = store.latestGoal()
        runQuotaHelper()
    }

    private func loadDemoQuota() -> QuotaStatus? {
        guard let url = Bundle.main.url(forResource: "demo-quota", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(QuotaStatus.self, from: data)
    }

    private func runQuotaHelper() {
        guard !refreshingQuota else { return }
        refreshingQuota = true
        statusItem.button?.title = "Codex ..."
        textView.string = "Refreshing Codex usage quota..."

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let status = self.loadQuotaStatus()
            DispatchQueue.main.async {
                self.refreshingQuota = false
                self.quotaStatus = status
                self.updateMenuTitle()
                self.updateWindowText()
            }
        }
    }

    private func loadQuotaStatus() -> QuotaStatus? {
        guard let script = Bundle.main.path(forResource: "codex_quota_status", ofType: "py") else {
            return QuotaStatus(ok: false, error: "Missing bundled quota helper.", fetchedAt: nil, account: nil, planType: nil, limitId: nil, rateLimitReachedType: nil, primary: nil, secondary: nil)
        }

        let pythonCandidates = [
            ProcessInfo.processInfo.environment["CODEX_MONITOR_PYTHON"],
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3"
        ]
        guard let python = pythonCandidates.compactMap({ $0 }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return QuotaStatus(ok: false, error: "Could not find python3.", fetchedAt: nil, account: nil, planType: nil, limitId: nil, rateLimitReachedType: nil, primary: nil, secondary: nil)
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [script]
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return try JSONDecoder().decode(QuotaStatus.self, from: data)
        } catch {
            return QuotaStatus(ok: false, error: error.localizedDescription, fetchedAt: nil, account: nil, planType: nil, limitId: nil, rateLimitReachedType: nil, primary: nil, secondary: nil)
        }
    }

    private func updateMenuTitle() {
        guard let quotaStatus else {
            statusItem.button?.title = "Codex quota"
            return
        }
        guard quotaStatus.ok else {
            statusItem.button?.title = "Codex error"
            statusItem.button?.toolTip = quotaStatus.error
            return
        }
        let block = quotaStatus.primary?.remainingPercent.map { "\(formatPercent($0)) block" } ?? "block ?"
        let weekly = quotaStatus.secondary?.remainingPercent.map { "\(formatPercent($0)) week" } ?? "week ?"
        statusItem.button?.title = "\(block) / \(weekly)"
        statusItem.button?.toolTip = "Codex usage quota remaining"
    }

    private func updateWindowText() {
        textView.string = detailText()
    }

    private func configuredRemaining(for thread: ThreadSnapshot) -> Int? {
        guard let limit = settings.tokenLimit else { return nil }
        return limit - thread.tokensUsed
    }

    @objc private func showDetails() {
        refresh()
        showWindow()
    }

    private func showWindow() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func detailText() -> String {
        if let quota = quotaStatus {
            if !quota.ok {
                return "Could not read Codex usage quota.\n\n\(quota.error ?? "Unknown error")"
            }
            var lines = [
                "Codex Usage Quota",
                "",
                "Fetched: \(quota.fetchedAt ?? "unknown")",
                "Account: \(quota.account?.email ?? "unknown")",
                "Account type: \(quota.account?.type ?? "unknown")",
                "Plan: \(quota.account?.planType ?? quota.planType ?? "unknown")",
                "Limit: \(quota.limitId ?? "unknown")",
                ""
            ]
            if let primary = quota.primary {
                lines.append("Current block (\(windowText(primary.windowDurationMins)))")
                lines.append("Used: \(formatPercent(primary.usedPercent))")
                lines.append("Remaining: \(formatPercent(primary.remainingPercent))")
                lines.append("Resets: \(primary.resetsAtLocal ?? "unknown")")
                lines.append("")
            }
            if let secondary = quota.secondary {
                lines.append("Weekly allotment (\(windowText(secondary.windowDurationMins)))")
                lines.append("Used: \(formatPercent(secondary.usedPercent))")
                lines.append("Remaining: \(formatPercent(secondary.remainingPercent))")
                lines.append("Resets: \(secondary.resetsAtLocal ?? "unknown")")
                lines.append("")
            }
            if let reached = quota.rateLimitReachedType {
                lines.append("Rate limit state: \(reached)")
            }
            return lines.joined(separator: "\n")
        }

        if demoMode {
            return "Could not load the bundled demo quota."
        }
        guard let thread = lastThread else {
            return "No Codex thread data found at \(store.stateDb)."
        }
        let limitText: String
        if let limit = settings.tokenLimit, let remaining = configuredRemaining(for: thread) {
            if remaining >= 0 {
                limitText = "Configured limit: \(format(limit))\nRemaining: \(format(remaining))"
            } else {
                limitText = "Configured limit: \(format(limit))\nOver configured limit by: \(format(abs(remaining)))"
            }
        } else {
            limitText = "Configured limit: none\nRemaining: unavailable"
        }

        var lines = [
            "Latest thread: \(shorten(thread.title, maxLength: 120))",
            "Thread id: \(thread.id)",
            "Updated: \(thread.updatedAt)",
            "Model: \(thread.model.isEmpty ? "unknown" : thread.model)",
            "Reasoning: \(thread.reasoningEffort.isEmpty ? "unknown" : thread.reasoningEffort)",
            "Tokens used: \(format(thread.tokensUsed))",
            limitText
        ]

        if let goal = lastGoal {
            let budget = goal.tokenBudget.map(format) ?? "none"
            let remaining = goal.remaining.map(format) ?? "unavailable"
            lines.append("")
            lines.append("Latest goal status: \(goal.status)")
            lines.append("Goal budget: \(budget)")
            lines.append("Goal tokens used: \(format(goal.tokensUsed))")
            lines.append("Goal remaining: \(remaining)")
            lines.append("Goal updated: \(goal.updatedAt)")
        }

        lines.append("")
        lines.append("Edit \(store.configPath) to change tokenLimit.")
        return lines.joined(separator: "\n")
    }

    @objc private func openSettings() {
        guard !demoMode else { return }
        store.ensureSettingsFile()
        NSWorkspace.shared.open(URL(fileURLWithPath: store.configPath))
    }

    @objc private func openCodexConfig() {
        guard !demoMode else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "\(FileManager.default.homeDirectoryForCurrentUser.path)/.codex/config.toml"))
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func format(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private func formatPercent(_ value: Double?) -> String {
        guard let value else { return "unknown" }
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return "\(Int(rounded))%"
        }
        return "\(rounded)%"
    }

    private func windowText(_ mins: Int?) -> String {
        guard let mins else { return "unknown window" }
        if mins % 1440 == 0 {
            return "\(mins / 1440) days"
        }
        if mins % 60 == 0 {
            return "\(mins / 60) hours"
        }
        return "\(mins) minutes"
    }

    private func shorten(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 3)) + "..."
    }
}
