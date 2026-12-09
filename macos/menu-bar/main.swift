import AppKit
import ServiceManagement

@MainActor
final class CodexlessMenu: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum ServiceAction: Sendable {
        case start, stop

        var name: String { self == .start ? "Start" : "Stop" }
        var progress: String { self == .start ? "Starting…" : "Stopping…" }
        func completed(using snapshot: MenuStatus?, processRunning: Bool?) -> Bool {
            self == .start ? snapshot != nil : processRunning == false
        }

        func run() throws {
            switch self {
            case .start: try CodexlessServices.start()
            case .stop: try CodexlessServices.stop()
            }
        }
    }

    private struct PendingAction {
        let action: ServiceAction
        let deadline = Date().addingTimeInterval(90)
        var sent = false
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let client = StatusClient(socket: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/codexless/menu/status.sock"))
    private let service = NSMenuItem()
    private let agents = NSMenuItem()
    private let approval = NSMenuItem()
    private let requests = NSMenuItem()
    private let commands = NSMenuItem()
    private let lastRequest = NSMenuItem()
    private let power = NSMenuItem(title: "", action: #selector(toggleCodexless), keyEquivalent: "")
    private let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let relativeTime = RelativeDateTimeFormatter()
    private var snapshot: MenuStatus?
    private var processRunning: Bool?
    private var refreshing = false
    private var checkingStop = false
    private var pending: PendingAction?
    private var failedAction: ServiceAction?
    private var stopped = false

    private var nextAction: ServiceAction {
        processRunning != true && pending == nil ? .start : .stop
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        for row in [service, agents, approval, requests, commands, lastRequest] {
            row.isEnabled = false
            menu.addItem(row)
        }
        menu.addItem(.separator())
        power.target = self
        menu.addItem(power)
        let refresh = NSMenuItem(title: "Refresh", action: #selector(refreshStatus), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        login.target = self
        menu.addItem(login)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Codexless Menu", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        item.menu = menu

        render(initial: true)
        refreshStatus()
        let timer = Timer(timeInterval: 5, target: self, selector: #selector(poll(_:)), userInfo: nil, repeats: true)
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
    }

    func menuWillOpen(_ menu: NSMenu) {
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        refreshStatus()
    }

    @objc private func refreshStatus() {
        guard !refreshing else { return }
        refreshing = true
        client.read { [weak self] status in
            guard let self else { return }
            if let status {
                applyStatus(status, processRunning: true)
            } else {
                Task { [weak self] in
                    let running = try? await Task.detached { try CodexlessServices.isHTTPRunning() }.value
                    self?.applyStatus(nil, processRunning: running)
                }
            }
        }
    }

    private func applyStatus(_ status: MenuStatus?, processRunning: Bool?) {
        refreshing = false
        snapshot = status
        self.processRunning = processRunning
        updatePendingAction()
        render()
    }

    private func updatePendingAction() {
        if processRunning == true { stopped = false }
        if failedAction?.completed(using: snapshot, processRunning: processRunning) == true { failedAction = nil }
        guard let pending, pending.sent else { return }
        if pending.action.completed(using: snapshot, processRunning: processRunning) {
            self.pending = nil
            stopped = pending.action == .stop
        } else if pending.deadline <= Date() {
            self.pending = nil
            failedAction = pending.action == .start && processRunning == true ? nil : pending.action
        }
    }

    @objc private func poll(_ timer: Timer) {
        refreshStatus()
    }

    private func render(initial: Bool = false) {
        let state: String
        let symbol: String
        if let pending {
            state = pending.action.progress
            symbol = "circle.dotted"
        } else if let failedAction {
            state = "\(failedAction.name) failed"
            symbol = "exclamationmark.circle"
        } else if let snapshot {
            state = "Online"
            symbol = snapshot.awaitingApproval > 0 ? "exclamationmark.circle"
                : snapshot.isBusy ? "bolt.circle.fill" : "circle.fill"
        } else if initial {
            state = "Checking…"
            symbol = "circle.dotted"
        } else if processRunning != false {
            state = "Status unavailable"
            symbol = "exclamationmark.circle"
        } else {
            state = stopped ? "Stopped" : "Disconnected"
            symbol = "slash.circle"
        }
        let action = nextAction
        power.title = "\(action.name) Codexless"
        power.image = NSImage(systemSymbolName: action == .start ? "play.fill" : "stop.fill", accessibilityDescription: nil)
        power.isEnabled = !checkingStop && (pending == nil
            ? processRunning != nil
            : pending?.action == .start && pending?.sent == true)
        service.title = "Codexless  •  \(state)"
        agents.title = snapshot.map { "Agents running  \($0.runningAgents)" } ?? "Agents running  —"
        approval.title = snapshot.map { "Awaiting approval  \($0.awaitingApproval)" } ?? "Awaiting approval  —"
        requests.title = snapshot.map { "MCP requests active  \($0.requests)" } ?? "MCP requests active  —"
        let jobCount = snapshot?.commandJobs ?? 0
        commands.title = "Background jobs  \(jobCount)"
        commands.isHidden = jobCount == 0
        if let time = snapshot?.lastRequestAt {
            let date = Date(timeIntervalSince1970: time / 1_000)
            lastRequest.title = "Last MCP request  \(relativeTime.localizedString(for: date, relativeTo: Date()))"
        } else {
            lastRequest.title = snapshot == nil ? "Last MCP request  —" : "No MCP requests since launch"
        }
        let button = item.button
        button?.title = "Codexless"
        button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button?.imagePosition = .imageLeading
        let summary = "Codexless \(state), \(snapshot.map { $0.isBusy ? "activity detected" : "idle" } ?? "activity unavailable")"
        button?.setAccessibilityLabel(summary)
        button?.toolTip = summary
    }

    @objc private func toggleCodexless() {
        guard power.isEnabled else { return }
        if nextAction == .start {
            perform(.start)
        } else {
            checkingStop = true
            render()
            client.read { [weak self] status in self?.confirmStop(using: status) }
        }
    }

    private func confirmStop(using status: MenuStatus?) {
        checkingStop = false
        let activityUnavailable = status == nil && processRunning == true && pending == nil
        if status?.isBusy == true || activityUnavailable {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Stop Codexless?"
            alert.informativeText = activityUnavailable
                ? "Live activity is unavailable. Stopping may interrupt work."
                : "Stopping now may interrupt active agents, requests, or background jobs."
            alert.addButton(withTitle: "Keep Running")
            alert.addButton(withTitle: "Stop Codexless").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else {
                render()
                return
            }
        }
        perform(.stop)
    }

    private func perform(_ action: ServiceAction) {
        pending = PendingAction(action: action)
        failedAction = nil
        stopped = false
        render()

        Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.detached { try action.run() }.value
                pending?.sent = true
            } catch {
                pending = nil
                failedAction = action
                showError("Couldn’t \(action.name.lowercased()) Codexless", error)
            }
            render()
            refreshStatus()
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                try service.register()
            }
        } catch {
            showError("Couldn’t update Open at Login", error)
        }
        login.state = service.status == .enabled ? .on : .off
    }

    private func showError(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}

let application = NSApplication.shared
let delegate = CodexlessMenu()
application.setActivationPolicy(.accessory)
application.delegate = delegate
application.run()
