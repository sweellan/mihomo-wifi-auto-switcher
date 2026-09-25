import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let controlBin = ProcessInfo.processInfo.environment["MIHOMO_WIFI_CONTROL_BIN"] ?? ""
    private let configPath = ProcessInfo.processInfo.environment["MIHOMO_WIFI_SWITCHER_CONFIG"] ?? ""
    private let renderReceipt = ProcessInfo.processInfo.environment["MIHOMO_WIFI_RENDER_RECEIPT"] ?? ""
    private var lastStatusText = ""
    private var timer: Timer?
    private var busy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.title = "VPN …"
        writeRenderReceipt(state: "loading")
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
        let truth = root["truth"] as? [String: Any]
        let identity = root["network_identity"] as? [String: Any]
        let watch = root["watch"] as? [String: Any]
        let mode = string(operatorState, "mode") ?? "unknown"
        let consistent = bool(truth, "policy_consistent")
        let circuitOpen = bool(watch, "circuit_open") ?? false
        if mode == "manual" {
            statusItem.button?.title = circuitOpen ? "VPN ⏸⚠︎" : "VPN ⏸"
        } else if consistent == false {
            statusItem.button?.title = "VPN ⚠︎"
        } else {
            statusItem.button?.title = "VPN ✓"
        }

        let menu = NSMenu()
        let modeText = mode == "manual" ? "Manual hold (automation paused)" : "Automatic Wi-Fi policy"
        menu.addItem(disabledItem("Mode: \(modeText)"))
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
            menu.addItem(disabledItem("Consecutive failures: \(failures)"))
        }
        if let error = string(watch, "last_error") {
            menu.addItem(disabledItem("Last error: \(error)"))
        }
        menu.addItem(.separator())

        if mode == "manual" {
            let resume = NSMenuItem(title: "Resume automatic switching…", action: #selector(confirmResume), keyEquivalent: "")
            resume.target = self
            resume.isEnabled = !busy
            menu.addItem(resume)
        } else {
            let pause = NSMenuItem(title: "Pause automatic switching", action: #selector(pauseAutomation), keyEquivalent: "")
            pause.target = self
            pause.isEnabled = !busy
            menu.addItem(pause)
        }
        let refreshItem = NSMenuItem(title: "Refresh actual status", action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        let copyItem = NSMenuItem(title: "Copy actual status", action: #selector(copyStatus), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit control center and pause automation…", action: #selector(confirmQuit), keyEquivalent: "q")
        quitItem.target = self
        quitItem.isEnabled = !busy
        menu.addItem(quitItem)
        menu.addItem(disabledItem("Reopen from Spotlight: Mihomo Wi-Fi Control Center"))
        statusItem.menu = menu
        writeRenderReceipt(
            state: "rendered",
            details: [
                "operator_mode": mode,
                "actual_branch": string(truth, "actual_branch") ?? NSNull(),
                "actual_node": string(truth, "actual_node") ?? NSNull()
            ]
        )
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func renderFailure(_ message: String) {
        statusItem.button?.title = "VPN ?"
        let menu = NSMenu()
        menu.addItem(disabledItem(message.isEmpty ? "Actual status unavailable" : message))
        let refreshItem = NSMenuItem(title: "Retry", action: #selector(refresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        statusItem.menu = menu
        writeRenderReceipt(
            state: "error_rendered",
            details: ["message": message.isEmpty ? "Actual status unavailable" : message]
        )
    }

    private func writeRenderReceipt(state: String, details: [String: Any] = [:]) {
        guard !renderReceipt.isEmpty else { return }
        var payload = details
        payload["schema"] = "mihomo-wifi-control-center-render/v1"
        payload["rendered_at"] = ISO8601DateFormatter().string(from: Date())
        payload["state"] = state
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        let url = URL(fileURLWithPath: renderReceipt)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: renderReceipt
            )
        } catch {
            // The menu must remain usable even when optional local observability
            // cannot be persisted.
        }
    }

    private func perform(_ command: String, live: Bool = false, terminateAfterSuccess: Bool = false) {
        guard !busy else { return }
        busy = true
        statusItem.button?.title = "VPN …"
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

    @objc private func pauseAutomation() {
        perform("pause")
    }

    @objc private func confirmResume() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Resume automatic Wi-Fi switching?"
        alert.informativeText = "Automation may replace your current manual selection. A failed live apply will return to manual hold."
        alert.addButton(withTitle: "Resume automation")
        alert.addButton(withTitle: "Keep manual hold")
        if alert.runModal() == .alertFirstButtonReturn {
            perform("resume", live: true)
        }
    }

    @objc private func confirmQuit() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit the control center and pause automation?"
        alert.informativeText = "This enters persistent manual hold, disables the background watcher, and hides this menu. Reopening the menu will not resume automation."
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
