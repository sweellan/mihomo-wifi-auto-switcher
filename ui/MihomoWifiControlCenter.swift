import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let controlBin = ProcessInfo.processInfo.environment["MIHOMO_WIFI_CONTROL_BIN"] ?? ""
    private let configPath = ProcessInfo.processInfo.environment["MIHOMO_WIFI_SWITCHER_CONFIG"] ?? ""
    private var lastStatusText = ""
    private var timer: Timer?
    private var busy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.title = "Mihomo …"
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    private func run(_ command: String, live: Bool = false) -> (Bool, String) {
        guard !controlBin.isEmpty, !configPath.isEmpty else {
            return (false, "Control executable or config path is missing.")
        }
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        var arguments = [controlBin, command]
        if live { arguments.append("--live") }
        arguments.append(contentsOf: ["--reason", "menu-bar", "--config", configPath])
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
            process.waitUntilExit()
            let pipe = process.terminationStatus == 0 ? stdout : stderr
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus == 0, text)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func string(_ dictionary: [String: Any]?, _ key: String) -> String? {
        dictionary?[key] as? String
    }

    private func bool(_ dictionary: [String: Any]?, _ key: String) -> Bool? {
        dictionary?[key] as? Bool
    }

    private func int(_ dictionary: [String: Any]?, _ key: String) -> Int? {
        dictionary?[key] as? Int
    }

    private func double(_ dictionary: [String: Any]?, _ key: String) -> Double? {
        if let value = dictionary?[key] as? Double { return value }
        if let value = dictionary?[key] as? Int { return Double(value) }
        return nil
    }

    @objc private func refresh() {
        guard !busy else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let result = self.run("status")
            DispatchQueue.main.async {
                if result.0 {
                    self.render(result.1)
                } else {
                    self.renderFailure(result.1)
                }
            }
        }
    }

    private func render(_ text: String) {
        lastStatusText = text
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            renderFailure("Status JSON could not be parsed.")
            return
        }
        let operatorState = root["operator"] as? [String: Any]
        let authority = root["authority"] as? [String: Any]
        let route = (root["route"] as? [String: Any]) ?? (authority?["route"] as? [String: Any]) ?? (operatorState?["route"] as? [String: Any])
        let networkAccess = (root["network_access"] as? [String: Any]) ?? (authority?["network_access"] as? [String: Any])
        let guidance = root["guidance"] as? [String: Any]
        let truth = root["truth"] as? [String: Any]
        let identity = root["network_identity"] as? [String: Any]
        let watch = root["watch"] as? [String: Any]
        let launchAgent = root["launch_agent"] as? [String: Any]
        let routeMode = string(route, "mode") ?? string(operatorState, "mode") ?? "unknown"
        let networkMode = string(networkAccess, "mode") ?? "disabled"
        let networkConfigured = bool(networkAccess, "configured") ?? false
        let adapter = networkAccess?["adapter"] as? [String: Any]
        let routeGuide = string(guidance, "route") ?? "Actual route status is shown below."
        let networkGuide = string(guidance, "network_access") ?? "No network-access guidance is available."
        let consistent = bool(truth, "policy_consistent")
        let routeCircuitOpen = bool(watch, "circuit_open") ?? false
        let networkCircuitOpen = bool(networkAccess?["watch"] as? [String: Any], "circuit_open") ?? false
        let adapterConsistent = bool(adapter, "consistent")
        let adapterReadable = bool(adapter, "readable")
        let routeManual = routeMode == "manual"
        let networkManual = networkConfigured && networkMode == "manual"
        if routeManual || networkManual {
            statusItem.button?.title = (routeCircuitOpen || networkCircuitOpen) ? "Mihomo ⏸⚠︎" : "Mihomo ⏸"
        } else if consistent == false || (networkMode == "auto" && (adapterConsistent == false || adapterReadable == false)) {
            statusItem.button?.title = "Mihomo ⚠︎"
        } else {
            statusItem.button?.title = "Mihomo ✓"
        }

        let menu = NSMenu()
        menu.addItem(disabledItem("Mihomo routing — profile and node"))
        let routeModeText: String
        switch routeMode {
        case "manual": routeModeText = "Manual hold (safe for a manual Clash/Mihomo selection)"
        case "auto": routeModeText = "Automatic Wi-Fi policy"
        case "resuming": routeModeText = "Resuming with live readback"
        default: routeModeText = "Unknown"
        }
        menu.addItem(disabledItem("Mode: \(routeModeText)"))
        menu.addItem(disabledItem("Guide: \(routeGuide)"))
        menu.addItem(disabledItem("Network class: \(string(identity, "classification") ?? "unresolved")"))
        menu.addItem(disabledItem("Actual profile: \(string(truth, "actual_profile") ?? "unavailable")"))
        menu.addItem(disabledItem("Actual provider: \(string(truth, "actual_provider_id") ?? "primary / unavailable")"))
        menu.addItem(disabledItem("Actual region: \(string(truth, "actual_region") ?? "primary / unavailable")"))
        menu.addItem(disabledItem("Actual branch: \(string(truth, "actual_branch") ?? "unavailable")"))
        menu.addItem(disabledItem("Actual node: \(string(truth, "actual_node") ?? "unavailable")"))
        if let quota = truth?["quota"] as? [String: Any] {
            menu.addItem(disabledItem("Quota preference: \(string(quota, "preferred_provider_id") ?? "unavailable")"))
            if let providers = quota["providers"] as? [[String: Any]] {
                for provider in providers {
                    let id = string(provider, "id") ?? "provider"
                    let quotaInfo = provider["quota"] as? [String: Any]
                    let remaining = double(quotaInfo, "remaining_gib")
                    let fresh = bool(quotaInfo, "fresh") ?? false
                    let value = remaining.map { String(format: "%.2f GiB", $0) } ?? "unknown"
                    menu.addItem(disabledItem("Quota \(id): \(value) / \(fresh ? "fresh" : "stale or unknown")"))
                }
            }
        }
        menu.addItem(disabledItem("Truth: \(string(truth, "source") ?? "unavailable") / \(string(truth, "confidence") ?? "unavailable")"))
        if let failures = int(watch, "consecutive_failures"), failures > 0 {
            menu.addItem(disabledItem("Routing failures: \(failures)"))
        }
        if let error = string(watch, "last_error") {
            menu.addItem(disabledItem("Routing last error: \(error)"))
        }

        if routeMode == "manual" {
            let resume = NSMenuItem(title: "Resume Mihomo routing automation…", action: #selector(confirmResumeRoute), keyEquivalent: "")
            resume.target = self
            resume.isEnabled = !busy
            menu.addItem(resume)
        } else if routeMode == "auto" {
            let pause = NSMenuItem(title: "Pause Mihomo routing", action: #selector(pauseRoute), keyEquivalent: "")
            pause.target = self
            pause.isEnabled = !busy
            menu.addItem(pause)
        }
        let applyRoute = NSMenuItem(title: "Apply Wi-Fi routing once…", action: #selector(confirmApplyRouteOnce), keyEquivalent: "")
        applyRoute.target = self
        applyRoute.isEnabled = !busy
        menu.addItem(applyRoute)

        menu.addItem(disabledItem("─ ─ ─ Network access adapter — optional ─ ─ ─"))
        let networkModeText: String
        switch networkMode {
        case "disabled": networkModeText = networkConfigured ? "Disabled until explicitly resumed" : "Not configured"
        case "manual": networkModeText = "Manual hold (adapter calls stopped)"
        case "auto": networkModeText = "Automatic adapter reconciliation"
        case "resuming": networkModeText = "Resuming with live readback"
        default: networkModeText = "Unknown"
        }
        menu.addItem(disabledItem("Mode: \(networkModeText)"))
        menu.addItem(disabledItem("Guide: \(networkGuide)"))
        if let summary = string(adapter, "summary") {
            menu.addItem(disabledItem("Adapter: \(summary)"))
        }
        if networkConfigured {
            let readable = adapterReadable.map { $0 ? "readable" : "unreadable" } ?? "unknown"
            let actionable = bool(adapter, "actionable").map { $0 ? "actionable" : "not actionable" } ?? "unknown"
            let consistency = adapterConsistent.map { $0 ? "consistent" : "needs reconciliation" } ?? "unknown"
            menu.addItem(disabledItem("Adapter readback: \(readable) / \(actionable) / \(consistency)"))
            if let failures = int(networkAccess?["watch"] as? [String: Any], "consecutive_failures"), failures > 0 {
                menu.addItem(disabledItem("Adapter failures: \(failures)"))
            }
            if let error = string(networkAccess?["watch"] as? [String: Any], "last_error") {
                menu.addItem(disabledItem("Adapter last error: \(error)"))
            }
        } else {
            menu.addItem(disabledItem("To enable: configure a local adapter in config.json, then explicitly resume this layer."))
        }
        if networkConfigured && (networkMode == "manual" || networkMode == "disabled") {
            let title = networkMode == "disabled" ? "Enable and resume network-access adapter…" : "Resume network-access adapter…"
            let resume = NSMenuItem(title: title, action: #selector(confirmResumeNetwork), keyEquivalent: "")
            resume.target = self
            resume.isEnabled = !busy
            menu.addItem(resume)
        } else if networkMode == "auto" {
            let pause = NSMenuItem(title: "Pause network-access adapter", action: #selector(pauseNetwork), keyEquivalent: "")
            pause.target = self
            pause.isEnabled = !busy
            menu.addItem(pause)
        }
        if networkConfigured {
            let applyNetwork = NSMenuItem(title: "Apply network-access adapter once…", action: #selector(confirmApplyNetworkOnce), keyEquivalent: "")
            applyNetwork.target = self
            applyNetwork.isEnabled = !busy
            menu.addItem(applyNetwork)
        }

        menu.addItem(disabledItem("─ ─ ─ Global safety control ─ ─ ─"))
        if (bool(launchAgent, "loaded") ?? false) == false {
            menu.addItem(disabledItem("Background watcher: stopped. Global resume starts it and attempts each layer independently."))
            let resumeAll = NSMenuItem(title: "Resume all configured layers and watcher…", action: #selector(confirmResumeAll), keyEquivalent: "")
            resumeAll.target = self
            resumeAll.isEnabled = !busy
            menu.addItem(resumeAll)
        } else {
            menu.addItem(disabledItem("Background watcher: running. Layer controls above remain independent."))
            let pauseAll = NSMenuItem(title: "Pause all layers and background watcher…", action: #selector(confirmPauseAll), keyEquivalent: "")
            pauseAll.target = self
            pauseAll.isEnabled = !busy
            menu.addItem(pauseAll)
        }
        let refreshItem = NSMenuItem(title: "Refresh actual status", action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        let copyItem = NSMenuItem(title: "Copy actual status", action: #selector(copyStatus), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit control center and pause all automation…", action: #selector(confirmQuit), keyEquivalent: "q")
        quitItem.target = self
        quitItem.isEnabled = !busy
        menu.addItem(quitItem)
        menu.addItem(disabledItem("Reopen from Spotlight: Mihomo Wi-Fi Control Center"))
        statusItem.menu = menu
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func renderFailure(_ message: String) {
        statusItem.button?.title = "Mihomo ?"
        let menu = NSMenu()
        menu.addItem(disabledItem(message.isEmpty ? "Actual status unavailable" : message))
        let refreshItem = NSMenuItem(title: "Retry", action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        statusItem.menu = menu
    }

    private func perform(_ command: String, live: Bool = false, terminateAfterSuccess: Bool = false) {
        guard !busy else { return }
        busy = true
        statusItem.button?.title = "Mihomo …"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = self.run(command, live: live)
            DispatchQueue.main.async {
                self.busy = false
                if result.0 {
                    if terminateAfterSuccess {
                        NSApp.terminate(nil)
                    } else {
                        self.refresh()
                    }
                } else {
                    self.renderFailure(result.1)
                }
            }
        }
    }

    @objc private func pauseRoute() {
        perform("pause-route")
    }

    @objc private func confirmResumeRoute() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Resume Mihomo routing automation?"
        alert.informativeText = "Wi-Fi policy may replace your current profile or node selection. A failed live readback returns only the routing layer to manual hold."
        alert.addButton(withTitle: "Resume routing")
        alert.addButton(withTitle: "Keep routing manual")
        if alert.runModal() == .alertFirstButtonReturn {
            perform("resume-route", live: true)
        }
    }

    @objc private func confirmApplyRouteOnce() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Apply the Wi-Fi routing policy once?"
        alert.informativeText = "This performs one live Mihomo profile/node reconciliation but keeps the routing layer in its current automatic or manual mode."
        alert.addButton(withTitle: "Apply once")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            perform("apply-route-once", live: true)
        }
    }

    @objc private func pauseNetwork() {
        perform("pause-network")
    }

    @objc private func confirmResumeNetwork() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Resume network-access adapter automation?"
        alert.informativeText = "The configured local adapter may change a separate network-access setting. It must pass a live status readback before automatic calls are enabled."
        alert.addButton(withTitle: "Resume adapter")
        alert.addButton(withTitle: "Keep adapter manual")
        if alert.runModal() == .alertFirstButtonReturn {
            perform("resume-network", live: true)
        }
    }

    @objc private func confirmApplyNetworkOnce() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Apply the network-access adapter once?"
        alert.informativeText = "This invokes the configured local adapter with --live and requires a fresh consistent readback. Its automatic/manual mode will not change."
        alert.addButton(withTitle: "Apply adapter once")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            perform("apply-network-once", live: true)
        }
    }

    @objc private func confirmPauseAll() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Pause both automation layers and the watcher?"
        alert.informativeText = "This puts Mihomo routing and the optional network-access adapter into persistent manual hold, then stops the background watcher."
        alert.addButton(withTitle: "Pause all")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            perform("pause")
        }
    }

    @objc private func confirmResumeAll() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Resume all configured layers and the watcher?"
        alert.informativeText = "This starts the background watcher and attempts live readback for each layer independently. A failed layer stays manual; any successfully resumed layer remains automatic."
        alert.addButton(withTitle: "Resume all")
        alert.addButton(withTitle: "Keep manual control")
        if alert.runModal() == .alertFirstButtonReturn {
            perform("resume", live: true)
        }
    }

    @objc private func confirmQuit() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit the control center and pause all automation?"
        alert.informativeText = "This puts both layers in persistent manual hold, disables the background watcher, and hides this menu. Reopening the menu will not resume either layer."
        alert.addButton(withTitle: "Pause and quit")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            perform("quit", terminateAfterSuccess: true)
        }
    }

    @objc private func copyStatus() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastStatusText, forType: .string)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
