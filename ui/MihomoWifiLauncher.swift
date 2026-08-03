import AppKit
import Foundation

func showFailure(_ message: String) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Unable to open Mihomo Wi-Fi Control Center"
    alert.informativeText = message
    alert.runModal()
}

guard let resource = Bundle.main.path(forResource: "control-bin-path", ofType: nil),
      let controlBin = try? String(contentsOfFile: resource, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
      !controlBin.isEmpty else {
    showFailure("The launcher does not contain a control executable path.")
    exit(1)
}

guard let configResource = Bundle.main.path(forResource: "config-path", ofType: nil),
      let configPath = try? String(contentsOfFile: configResource, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
      !configPath.isEmpty else {
    showFailure("The launcher does not contain a switcher config path.")
    exit(1)
}

let process = Process()
let stderr = Pipe()
process.executableURL = URL(fileURLWithPath: "/bin/bash")
process.arguments = [controlBin, "open", "--reason", "spotlight-launcher", "--config", configPath]
process.standardOutput = Pipe()
process.standardError = stderr
do {
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        let data = stderr.fileHandleForReading.readDataToEndOfFile()
        let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Open command failed."
        showFailure(message)
    }
} catch {
    showFailure(error.localizedDescription)
}
