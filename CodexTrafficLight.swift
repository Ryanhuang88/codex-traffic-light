import AppKit
import ApplicationServices
import Darwin
import Foundation

enum CodexLightState: String {
    case idle = "空闲"
    case running = "Codex 运行中"
    case needsConfirmation = "等待确认"
    case unavailable = "无法读取 iTerm"

    var color: NSColor {
        switch self {
        case .idle:
            return NSColor.systemGreen
        case .running:
            return NSColor.systemYellow
        case .needsConfirmation:
            return NSColor.systemRed
        case .unavailable:
            return NSColor.systemGray
        }
    }

    var summary: String {
        switch self {
        case .idle:
            return "未发现运行中或待确认的 Codex 任务"
        case .running:
            return "发现 Codex 正在运行"
        case .needsConfirmation:
            return "Codex 正在等待你确认操作"
        case .unavailable:
            return "尚未授予权限，或读取 iTerm 失败"
        }
    }
}

struct CodexSession {
    let window: String
    let tab: String
    let session: String
    let text: String

    var title: String {
        let parts = [window, tab, session].filter { !$0.isEmpty }
        return parts.isEmpty ? "iTerm session" : parts.joined(separator: " / ")
    }
}

struct CodexScanResult {
    let state: CodexLightState
    let sessions: [CodexSession]
    let matchedSessions: [CodexSession]
    let error: String?
    let scannedAt: Date
}

let appLogURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/CodexTrafficLight/app.log")

func bridgeScriptSourceURL() -> URL? {
    if let bundledURL = Bundle.main.url(forResource: "CodexTrafficBridge", withExtension: "py") {
        return bundledURL
    }

    let currentDirectoryURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let localURL = currentDirectoryURL.appendingPathComponent("CodexTrafficBridge.py")
    if FileManager.default.fileExists(atPath: localURL.path) {
        return localURL
    }

    let executableURL = URL(fileURLWithPath: CommandLine.arguments.first ?? "")
    let executableSiblingURL = executableURL
        .deletingLastPathComponent()
        .appendingPathComponent("CodexTrafficBridge.py")
    if FileManager.default.fileExists(atPath: executableSiblingURL.path) {
        return executableSiblingURL
    }

    return nil
}

func writeAppLog(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    do {
        try FileManager.default.createDirectory(
            at: appLogURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: appLogURL.path),
           let handle = try? FileHandle(forWritingTo: appLogURL) {
            try handle.seekToEnd()
            if let data = line.data(using: .utf8) {
                try handle.write(contentsOf: data)
            }
            try handle.close()
        } else {
            try line.write(to: appLogURL, atomically: true, encoding: .utf8)
        }
    } catch {
        // Logging must never affect the menu bar indicator.
    }
}

func capturedStdout(executablePath: String, arguments: [String]) -> (output: String, status: Int32)? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executablePath)
    process.arguments = arguments

    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice

    do {
        try process.run()
    } catch {
        return nil
    }

    // Drain stdout before waiting. Some process lists contain very long command
    // lines; waiting first can deadlock when the pipe buffer fills.
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    guard let output = String(data: data, encoding: .utf8) else {
        return nil
    }
    return (output, process.terminationStatus)
}

final class CodexDetector {
    private let confirmPatterns = [
        "would you like to run the following command",
        "would you like to make the following edits",
        "would you like to make the following changes",
        "would you like to apply this patch",
        "would you like to grant",
        "would you like to allow",
        "do you want to allow",
        "do you want to run",
        "do you want to proceed",
        "allow codex to run",
        "allow this command",
        "allow command",
        "allow codex",
        "approval requested",
        "needs your approval",
        "requires approval",
        "needs approval",
        "requesting approval",
        "approval required",
        "approval needed",
        "waiting for approval",
        "approval requested by",
        "main needs approval",
        "parent needs approval",
        "approve this command",
        "run command outside the sandbox",
        "yes, proceed",
        "yes, just this once",
        "yes, and don't ask again",
        "no, continue without running it",
        "no, and tell codex what to do differently",
        "是否允许执行",
        "是否批准",
        "批准执行",
        "需要你确认",
        "等待你确认",
        "允许执行这个命令"
    ]

    private let codexPatterns = [
        "codex",
        "openai codex",
        "gpt-5",
        "approval mode",
        "sandbox",
        "worktree",
        "token budget",
        "exec_command",
        "apply_patch"
    ]

    private let activePatterns = [
        "pursuing goal",
        "esc to interrupt",
        "running command",
        "running tool"
    ]

    private let resetAfterConfirmPatterns = [
        "\n›",
        "\n• working",
        "\n◦ working",
        "working(",
        "working (",
        "pursuing goal",
        "goal achieved",
        "goal blocked",
        "worked for"
    ]

    func scan() -> CodexScanResult {
        let now = Date()
        if let bridged = scanBridgeStatus(now: now) {
            return bridged
        }

        let axResult = scanItermByAccessibility()
        if let sessions = axResult.sessions {
            return buildResult(from: sessions, error: axResult.error, scannedAt: now)
        }
        let axError = axResult.error

        let script = """
        set outText to ""
        tell application "System Events"
            set itermRunning to (exists process "iTerm2") or (exists process "iTerm")
        end tell
        if itermRunning is false then
            return "ITERM_NOT_RUNNING"
        end if

        tell application "/Applications/iTerm.app"
            repeat with wIndex from 1 to count of windows
                set theWindow to window wIndex
                set windowName to "Window " & wIndex
                try
                    set windowName to name of theWindow
                end try

                repeat with tIndex from 1 to count of tabs of theWindow
                    set theTab to tab tIndex of theWindow
                    set tabName to "Tab " & tIndex
                    try
                        set tabName to name of theTab
                    end try

                    repeat with sIndex from 1 to count of sessions of theTab
                        set theSession to session sIndex of theTab
                        set sessionName to "Session " & sIndex
                        try
                            set sessionName to name of theSession
                        end try

                        set sessionText to ""
                        try
                            set sessionText to contents of theSession
                        end try

                        set outText to outText & "<<<CODEX_TRAFFIC_LIGHT_SESSION>>>" & linefeed
                        set outText to outText & "window=" & windowName & linefeed
                        set outText to outText & "tab=" & tabName & linefeed
                        set outText to outText & "session=" & sessionName & linefeed
                        set outText to outText & "text=" & sessionText & linefeed
                    end repeat
                end repeat
            end repeat
        end tell
        return outText
        """

        let output: String
        do {
            output = try runAppleScript(script)
        } catch {
            let fallbackSessions = scanLocalCodexProcesses()
            if !fallbackSessions.isEmpty {
                return CodexScanResult(
                    state: .running,
                    sessions: fallbackSessions,
                    matchedSessions: fallbackSessions,
                    error: "iTerm 内容读取失败，仅使用本机 Codex 进程兜底：\(error.localizedDescription)",
                    scannedAt: now
                )
            }
            return CodexScanResult(
                state: .unavailable,
                sessions: [],
                matchedSessions: [],
                error: [bridgeDiagnostic(now: now), axError, "AppleScript：\(error.localizedDescription)"]
                    .compactMap { $0 }
                    .joined(separator: "\n"),
                scannedAt: now
            )
        }

        if output.trimmingCharacters(in: .whitespacesAndNewlines) == "ITERM_NOT_RUNNING" {
            return CodexScanResult(state: .idle, sessions: [], matchedSessions: [], error: nil, scannedAt: now)
        }

        let sessions = parseSessions(output)
        return buildResult(from: sessions, error: nil, scannedAt: now)
    }

    private func buildResult(from sessions: [CodexSession], error: String?, scannedAt: Date) -> CodexScanResult {
        let codexSessions = sessions.filter { isCodexSession($0.text) }
        let confirmationSessions = codexSessions.filter { isWaitingForConfirmation($0.text) }
        let runningSessions = codexSessions.filter { isRunningTask($0.text) }

        let state: CodexLightState
        if !confirmationSessions.isEmpty {
            state = .needsConfirmation
        } else if !runningSessions.isEmpty {
            state = .running
        } else {
            state = .idle
        }

        return CodexScanResult(
            state: state,
            sessions: sessions,
            matchedSessions: state == .needsConfirmation ? confirmationSessions : runningSessions,
            error: error,
            scannedAt: scannedAt
        )
    }

    func classifyForTest(_ text: String) -> CodexScanResult {
        let session = CodexSession(window: "Test", tab: "", session: "Fixture", text: text)
        return buildResult(from: [session], error: nil, scannedAt: Date())
    }

    private func scanBridgeStatus(now: Date) -> CodexScanResult? {
        let statusURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CodexTrafficLight/status.json")
        guard let data = try? Data(contentsOf: statusURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let updatedAt = object["updated_at"] as? TimeInterval else {
            return nil
        }

        guard now.timeIntervalSince1970 - updatedAt <= 30 else {
            return nil
        }

        let sessions = parseBridgeSessions(object["sessions"])
        let matchedSessions = parseBridgeSessions(object["matched_sessions"])
        let stateString = object["state"] as? String ?? "idle"
        let state: CodexLightState
        switch stateString {
        case "needsConfirmation":
            state = .needsConfirmation
        case "running":
            state = .running
        case "unavailable":
            state = .unavailable
        default:
            state = .idle
        }

        let rawError = (object["error"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let error = rawError?.isEmpty == false ? rawError : nil

        return CodexScanResult(
            state: state,
            sessions: sessions,
            matchedSessions: matchedSessions,
            error: error,
            scannedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    private func bridgeDiagnostic(now: Date) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let statusURL = home.appendingPathComponent("Library/Application Support/CodexTrafficLight/status.json")
        let menuBridgeURL = home.appendingPathComponent("Library/Application Support/iTerm2/Scripts/CodexTrafficBridge.py")
        let autoLaunchBridgeURL = home.appendingPathComponent("Library/Application Support/iTerm2/Scripts/AutoLaunch/CodexTrafficBridge.py")
        let runtimeURL = home.appendingPathComponent("Library/Application Support/iTerm2/iterm2env")
        let bridgeInstalled = FileManager.default.fileExists(atPath: menuBridgeURL.path)
            || FileManager.default.fileExists(atPath: autoLaunchBridgeURL.path)
        let runtimeInstalled = FileManager.default.fileExists(atPath: runtimeURL.path)

        if let data = try? Data(contentsOf: statusURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let updatedAt = object["updated_at"] as? TimeInterval {
            let age = now.timeIntervalSince1970 - updatedAt
            if age > 30 {
                return String(
                    format: "桥接状态文件已过期 %.1fs。%@",
                    age,
                    bridgeInstalled ? bridgeNextStep(runtimeInstalled: runtimeInstalled) : "请先点击“安装桥接”。"
                )
            }
        }

        if bridgeInstalled {
            return "桥接脚本已安装，但还没有新鲜状态文件。\(bridgeNextStep(runtimeInstalled: runtimeInstalled))"
        }
        return "桥接脚本未安装。可点击“安装桥接”后重启 iTerm。"
    }

    private func bridgeNextStep(runtimeInstalled: Bool) -> String {
        if runtimeInstalled {
            return "请在 iTerm 菜单运行 Scripts -> CodexTrafficBridge，或重启 iTerm。若仍失败，请看 Scripts -> Manage -> Console。"
        }
        return "当前未发现 iTerm Python runtime。请在 iTerm 菜单打开 Scripts -> Manage -> Console 查看脚本错误，并执行 Scripts -> Manage -> Check for updated runtime 后再运行 Scripts -> CodexTrafficBridge。"
    }

    private func parseBridgeSessions(_ value: Any?) -> [CodexSession] {
        guard let rows = value as? [[String: Any]] else { return [] }
        return rows.map { row in
            CodexSession(
                window: row["window"] as? String ?? "",
                tab: row["tab"] as? String ?? "",
                session: row["session"] as? String ?? "",
                text: row["text"] as? String ?? ""
            )
        }
    }

    private func scanItermByAccessibility() -> (sessions: [CodexSession]?, error: String?) {
        let trusted = AXIsProcessTrusted()
        guard trusted else {
            return (nil, "尚未授予辅助功能权限。请在 系统设置 -> 隐私与安全性 -> 辅助功能 中允许 Codex Traffic Light。")
        }

        let itermApps = NSWorkspace.shared.runningApplications.filter { app in
            app.bundleIdentifier == "com.googlecode.iterm2"
                || app.localizedName == "iTerm"
                || app.localizedName == "iTerm2"
        }
        var processIDs = itermApps.map(\.processIdentifier)
        if processIDs.isEmpty {
            processIDs = runningItermProcessIDsFromPS()
        }
        guard !processIDs.isEmpty else {
            return ([], nil)
        }

        var sessions: [CodexSession] = []
        var errors: [String] = []

        for pid in processIDs {
            let appElement = AXUIElementCreateApplication(pid)
            guard let windows = copyAttributeArray(appElement, kAXWindowsAttribute as String) else {
                errors.append("无法通过辅助功能读取 iTerm 窗口。")
                continue
            }

            for (windowIndex, windowElement) in windows.enumerated() {
                let windowTitle = copyAttributeString(windowElement, kAXTitleAttribute as String)
                let texts = collectTextElements(from: windowElement)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .uniqued()
                for (textIndex, text) in texts.enumerated() where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sessions.append(
                        CodexSession(
                            window: windowTitle.isEmpty ? "Window \(windowIndex + 1)" : windowTitle,
                            tab: "",
                            session: "Text \(textIndex + 1)",
                            text: text
                        )
                    )
                }
            }
        }

        return (sessions, errors.isEmpty ? nil : errors.joined(separator: "\n"))
    }

    private func runningItermProcessIDsFromPS() -> [pid_t] {
        guard let result = capturedStdout(executablePath: "/bin/ps", arguments: ["axco", "pid=,comm="]),
              result.status == 0 else {
            return []
        }

        return result.output.components(separatedBy: .newlines).compactMap { line -> pid_t? in
            let lowered = line.lowercased()
            guard lowered.contains("iterm2") else {
                return nil
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let pidString = trimmed.split(separator: " ").first,
                  let pid = Int32(pidString) else {
                return nil
            }
            return pid
        }
    }

    private func collectTextElements(from element: AXUIElement, depth: Int = 0) -> [String] {
        guard depth < 10 else { return [] }

        var values: [String] = []
        let role = copyAttributeString(element, kAXRoleAttribute as String)

        let textAttributes = [
            kAXValueAttribute as String,
            kAXTitleAttribute as String,
            kAXDescriptionAttribute as String,
            kAXHelpAttribute as String
        ]

        if role == kAXTextAreaRole as String
            || role == kAXStaticTextRole as String
            || role == kAXTextFieldRole as String
            || role == kAXGroupRole as String
            || role == kAXScrollAreaRole as String
            || role == kAXUnknownRole as String {
            for attribute in textAttributes {
                let value = copyAttributeString(element, attribute)
                if isUsefulTerminalText(value) {
                    values.append(value)
                }
            }
        }

        if let children = copyAttributeArray(element, kAXChildrenAttribute as String) {
            for child in children {
                values.append(contentsOf: collectTextElements(from: child, depth: depth + 1))
            }
        }

        return values
    }

    private func isUsefulTerminalText(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return false }
        let lowered = trimmed.lowercased()
        if ["window", "tab", "close", "minimize", "zoom"].contains(lowered) {
            return false
        }
        return true
    }

    private func copyAttributeArray(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success, let array = value as? [AXUIElement] else {
            return nil
        }
        return array
    }

    private func copyAttributeString(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success, let value else {
            return ""
        }
        if let string = value as? String {
            return string
        }
        if let attributed = value as? NSAttributedString {
            return attributed.string
        }
        return "\(value)"
    }

    private func containsAny(_ text: String, patterns: [String]) -> Bool {
        let lowered = text.lowercased()
        return patterns.contains { lowered.contains($0.lowercased()) }
    }

    private func recentText(_ text: String, maxLines: Int = 35) -> String {
        let cleaned = text.replacingOccurrences(of: "\u{0}", with: "")
        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    private func isCodexSession(_ text: String) -> Bool {
        containsAny(recentText(text, maxLines: 45), patterns: codexPatterns)
    }

    private func isWaitingForConfirmation(_ text: String) -> Bool {
        let recent = recentText(text)
        let lowered = recent.lowercased()
        var lastMatch: String.Index?
        for pattern in confirmPatterns {
            if let range = lowered.range(of: pattern.lowercased(), options: [.backwards]) {
                if lastMatch == nil || range.lowerBound > lastMatch! {
                    lastMatch = range.lowerBound
                }
            }
        }
        guard let lastMatch else {
            return isApprovalChoiceScreen(lowered)
        }
        let afterConfirmation = String(lowered[lastMatch...])
        return !containsAny(afterConfirmation, patterns: resetAfterConfirmPatterns)
    }

    private func isApprovalChoiceScreen(_ lowered: String) -> Bool {
        let optionPairs = [
            ("yes, proceed", "no, and tell codex what to do differently"),
            ("yes, just this once", "no, and tell codex what to do differently"),
            ("yes, and don't ask again", "no, and tell codex what to do differently"),
            ("yes, and don't ask again", "no, continue without running it"),
            ("approve", "reject"),
            ("批准", "拒绝"),
            ("允许", "拒绝")
        ]

        guard let matchedPair = optionPairs.first(where: { lowered.contains($0.0) && lowered.contains($0.1) }) else {
            return false
        }

        if matchedPair.0 == "approve" && matchedPair.1 == "reject"
            || matchedPair.0 == "批准" && matchedPair.1 == "拒绝"
            || matchedPair.0 == "允许" && matchedPair.1 == "拒绝" {
            let hasPromptContext = lowered.contains("allow codex to run")
                || lowered.contains("would you like to")
                || lowered.contains("approval requested")
                || lowered.contains("command")
                || lowered.contains("命令")
                || lowered.contains("操作")
            guard hasPromptContext else {
                return false
            }
        }

        var lastChoice: String.Index?
        for marker in [
            "yes, proceed",
            "yes, just this once",
            "yes, and don't ask again",
            "no, continue without running it",
            "no, and tell codex what to do differently",
            "approve",
            "allow",
            "批准",
            "允许",
            "reject",
            "deny",
            "拒绝"
        ] {
            if let range = lowered.range(of: marker, options: [.backwards]) {
                if lastChoice == nil || range.lowerBound > lastChoice! {
                    lastChoice = range.lowerBound
                }
            }
        }
        guard let lastChoice else {
            return false
        }
        let afterChoice = String(lowered[lastChoice...])
        return !containsAny(afterChoice, patterns: resetAfterConfirmPatterns)
    }

    private func isRunningTask(_ text: String) -> Bool {
        let recent = recentText(text)
        if recent.range(of: #"(?i)\bworking\s*\("#, options: .regularExpression) != nil {
            return true
        }
        return containsAny(recent, patterns: activePatterns)
    }

    private func runAppleScript(_ source: String) throws -> String {
        var errorInfo: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            throw NSError(domain: "CodexTrafficLight", code: 1, userInfo: [NSLocalizedDescriptionKey: "AppleScript 编译失败"])
        }
        let descriptor = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "\(errorInfo)"
            throw NSError(domain: "CodexTrafficLight", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return descriptor.stringValue ?? ""
    }

    private func scanLocalCodexProcesses() -> [CodexSession] {
        guard let result = capturedStdout(executablePath: "/bin/ps", arguments: ["axco", "pid=,comm="]),
              result.status == 0 else {
            return []
        }

        return result.output
            .components(separatedBy: .newlines)
            .filter { line in
                let lowered = line.lowercased()
                guard lowered.contains("codex") else { return false }
                guard !lowered.contains("codextrafficlight") else { return false }
                guard !lowered.contains("codex_traffic_light") else { return false }
                return lowered.contains("/codex")
                    || lowered.contains(" codex ")
                    || lowered.hasSuffix(" codex")
                    || lowered.contains("codex resume")
            }
            .map { line in
                CodexSession(
                    window: "Local process",
                    tab: "",
                    session: "",
                    text: line.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
    }

    private func parseSessions(_ output: String) -> [CodexSession] {
        output
            .components(separatedBy: "<<<CODEX_TRAFFIC_LIGHT_SESSION>>>")
            .compactMap { block -> CodexSession? in
                let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }

                var window = ""
                var tab = ""
                var session = ""
                var textLines: [String] = []
                var inText = false

                for line in trimmed.components(separatedBy: .newlines) {
                    if inText {
                        textLines.append(line)
                    } else if line.hasPrefix("window=") {
                        window = String(line.dropFirst("window=".count))
                    } else if line.hasPrefix("tab=") {
                        tab = String(line.dropFirst("tab=".count))
                    } else if line.hasPrefix("session=") {
                        session = String(line.dropFirst("session=".count))
                    } else if line.hasPrefix("text=") {
                        inText = true
                        textLines.append(String(line.dropFirst("text=".count)))
                    }
                }

                return CodexSession(window: window, tab: tab, session: session, text: textLines.joined(separator: "\n"))
            }
    }
}

private extension Array where Element == String {
    func uniqued() -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in self {
            if seen.insert(item).inserted {
                result.append(item)
            }
        }
        return result
    }
}

final class MenuActionRow: NSControl {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let trailingLabel = NSTextField(labelWithString: "")
    private var trackingAreaRef: NSTrackingArea?
    private var hovering = false {
        didSet {
            layer?.backgroundColor = hovering
                ? NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                : NSColor.clear.cgColor
        }
    }

    init(title: String, symbolName: String, trailing: String = "", target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        setup(title: title, symbolName: symbolName, trailing: trailing)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup(title: String, symbolName: String, trailing: String) {
        wantsLayer = true
        layer?.cornerRadius = 6
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = title

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .secondaryLabelColor

        titleLabel.stringValue = title
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        trailingLabel.stringValue = trailing
        trailingLabel.translatesAutoresizingMaskIntoConstraints = false
        trailingLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        trailingLabel.textColor = .tertiaryLabelColor
        trailingLabel.alignment = .right
        trailingLabel.maximumNumberOfLines = 1
        trailingLabel.setContentHuggingPriority(.required, for: .horizontal)
        trailingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(trailingLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1.5),
            trailingLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingLabel.leadingAnchor, constant: -10),
            trailingLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            trailingLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1.5)
        ])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        trackingAreaRef = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
    }

    override func mouseDown(with event: NSEvent) {
        hovering = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else {
            hovering = false
            return
        }
        sendAction(action, to: target)
    }
}

final class TrafficPanelView: NSView {
    private let backgroundView = NSVisualEffectView()
    private let rootStack = NSStackView()
    private let statusDot = NSView()
    private let titleLabel = NSTextField(labelWithString: "空闲")
    private let subtitleLabel = NSTextField(labelWithString: "正在扫描 iTerm")
    private let scanMetaLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let detailPanel = NSStackView()
    private let sessionsPanel = NSStackView()
    private let sessionRowsStack = NSStackView()
    private let sessionsTitleLabel = NSTextField(labelWithString: "匹配会话")
    private let sessionsCountLabel = NSTextField(labelWithString: "")
    var onRefresh: (() -> Void)?
    private var actionMessage: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor

        setupViews()
        update(result: CodexScanResult(state: .idle, sessions: [], matchedSessions: [], error: nil, scannedAt: Date()), flashOn: true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.material = .hudWindow
        backgroundView.blendingMode = .behindWindow
        backgroundView.state = .active
        backgroundView.wantsLayer = true
        backgroundView.layer?.cornerRadius = 18
        backgroundView.layer?.masksToBounds = true
        addSubview(backgroundView)

        rootStack.orientation = .vertical
        rootStack.alignment = .width
        rootStack.spacing = 9
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.distribution = .fill
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 9
        statusDot.layer?.shadowOpacity = 0.22
        statusDot.layer?.shadowRadius = 5
        statusDot.layer?.shadowOffset = CGSize(width: 0, height: 0)
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 18),
            statusDot.heightAnchor.constraint(equalToConstant: 18)
        ])

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        titleLabel.alignment = .left
        subtitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.alignment = .left
        subtitleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)

        header.addArrangedSubview(statusDot)
        header.addArrangedSubview(textStack)
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.addArrangedSubview(headerSpacer)
        NSLayoutConstraint.activate([
            textStack.widthAnchor.constraint(equalTo: header.widthAnchor, constant: -38)
        ])

        scanMetaLabel.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        scanMetaLabel.textColor = .secondaryLabelColor
        scanMetaLabel.alignment = .left
        scanMetaLabel.lineBreakMode = .byTruncatingTail
        scanMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 4

        sessionsTitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        sessionsTitleLabel.textColor = .secondaryLabelColor
        sessionsTitleLabel.alignment = .left
        sessionsCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sessionsCountLabel.textColor = .tertiaryLabelColor
        sessionsCountLabel.alignment = .right
        sessionsTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sessionRowsStack.orientation = .vertical
        sessionRowsStack.alignment = .width
        sessionRowsStack.spacing = 6

        let topSeparator = separator()
        let bottomSeparator = separator()
        let actions = buttonRow()

        rootStack.addArrangedSubview(header)
        rootStack.addArrangedSubview(scanMetaLabel)
        rootStack.addArrangedSubview(topSeparator)

        detailPanel.orientation = .vertical
        detailPanel.alignment = .width
        detailPanel.translatesAutoresizingMaskIntoConstraints = false
        detailPanel.addArrangedSubview(detailLabel)
        rootStack.addArrangedSubview(detailPanel)

        sessionsPanel.orientation = .vertical
        sessionsPanel.alignment = .width
        sessionsPanel.spacing = 7
        sessionsPanel.translatesAutoresizingMaskIntoConstraints = false
        let sessionsHeader = NSStackView()
        sessionsHeader.orientation = .horizontal
        sessionsHeader.alignment = .centerY
        sessionsHeader.distribution = .fill
        sessionsHeader.translatesAutoresizingMaskIntoConstraints = false
        sessionsHeader.addArrangedSubview(sessionsTitleLabel)
        let sessionsSpacer = NSView()
        sessionsSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sessionsHeader.addArrangedSubview(sessionsSpacer)
        sessionsHeader.addArrangedSubview(sessionsCountLabel)
        sessionsPanel.addArrangedSubview(sessionsHeader)
        sessionsPanel.addArrangedSubview(sessionRowsStack)
        rootStack.addArrangedSubview(sessionsPanel)

        rootStack.addArrangedSubview(bottomSeparator)
        rootStack.addArrangedSubview(actions)

        NSLayoutConstraint.activate([
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            rootStack.widthAnchor.constraint(equalToConstant: PanelLayout.width - 32),
            rootStack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -12),
            header.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            scanMetaLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            topSeparator.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            detailPanel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: detailPanel.widthAnchor),
            sessionsPanel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            sessionsHeader.widthAnchor.constraint(equalTo: sessionsPanel.widthAnchor),
            sessionRowsStack.widthAnchor.constraint(equalTo: sessionsPanel.widthAnchor),
            bottomSeparator.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            actions.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])
    }

    func preferredContentSize(width: CGFloat, minHeight: CGFloat, maxHeight: CGFloat) -> NSSize {
        frame.size.width = width
        needsLayout = true
        layoutSubtreeIfNeeded()
        let measuredHeight = rootStack.fittingSize.height + 24
        let height = min(max(measuredHeight.rounded(.up), minHeight), maxHeight)
        return NSSize(width: width, height: height)
    }

    private func separator() -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.65).cgColor
        NSLayoutConstraint.activate([
            view.heightAnchor.constraint(equalToConstant: 1)
        ])
        return view
    }

    private func buttonRow() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false

        let rows: [NSView] = [
            menuRow(title: "刷新", symbolName: "arrow.clockwise", trailing: "⌘R", action: #selector(refreshNow)),
            menuRow(title: "安装 / 重启桥接", symbolName: "terminal", action: #selector(installBridge)),
            menuRow(title: "诊断", symbolName: "stethoscope", action: #selector(runDoctor)),
            thinSeparator(),
            menuRow(title: "辅助功能权限", symbolName: "hand.raised", action: #selector(openAccessibilitySettings)),
            menuRow(title: "自动化权限", symbolName: "gearshape", action: #selector(openAutomationSettings)),
            menuRow(title: "退出", symbolName: "xmark.rectangle", trailing: "⌘Q", action: #selector(quitApp))
        ]

        for row in rows {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func menuRow(title: String, symbolName: String, trailing: String = "", action: Selector) -> MenuActionRow {
        MenuActionRow(title: title, symbolName: symbolName, trailing: trailing, target: self, action: action)
    }

    private func thinSeparator() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let line = separator()
        container.addSubview(line)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 8),
            line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            line.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    private func clearSessionRows() {
        for view in sessionRowsStack.arrangedSubviews {
            sessionRowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func addSessionRow(title: String, preview: String, color: NSColor) {
        let row = makeSessionRow(title: title, preview: preview, color: color)
        sessionRowsStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: sessionRowsStack.widthAnchor).isActive = true
    }

    private func makeSessionRow(title: String, preview: String, color: NSColor) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.wantsLayer = true
        container.layer?.cornerRadius = 7
        container.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.42).cgColor

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .top
        row.distribution = .fill
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        let indicatorSlot = NSView()
        indicatorSlot.translatesAutoresizingMaskIntoConstraints = false
        let indicator = NSView()
        indicator.wantsLayer = true
        indicator.layer?.cornerRadius = 3
        indicator.layer?.backgroundColor = color.cgColor
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicatorSlot.addSubview(indicator)
        NSLayoutConstraint.activate([
            indicatorSlot.widthAnchor.constraint(equalToConstant: 8),
            indicatorSlot.heightAnchor.constraint(equalToConstant: 13),
            indicator.widthAnchor.constraint(equalToConstant: 6),
            indicator.heightAnchor.constraint(equalToConstant: 6),
            indicator.centerXAnchor.constraint(equalTo: indicatorSlot.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: indicatorSlot.centerYAnchor)
        ])

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        let titleField = NSTextField(labelWithString: title)
        titleField.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        titleField.textColor = .labelColor
        titleField.alignment = .left
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let previewField = NSTextField(labelWithString: preview)
        previewField.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        previewField.textColor = .secondaryLabelColor
        previewField.alignment = .left
        previewField.lineBreakMode = .byTruncatingTail
        previewField.maximumNumberOfLines = 2
        previewField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.addArrangedSubview(titleField)
        if !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            textStack.addArrangedSubview(previewField)
        }

        row.addArrangedSubview(indicatorSlot)
        row.addArrangedSubview(textStack)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -9),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -7)
        ])
        return container
    }

    @objc private func refreshNow() {
        onRefresh?()
    }

    @objc private func runDoctor() {
        actionMessage = doctorSummary()
        onRefresh?()
    }

    @objc private func installBridge() {
        do {
            guard let sourceURL = bridgeScriptSourceURL() else {
                actionMessage = "未找到 CodexTrafficBridge.py。请从源码目录运行，或先执行 ./build.sh 生成 App。"
                return
            }

            let home = FileManager.default.homeDirectoryForCurrentUser
            let scriptRoots = [
                home.appendingPathComponent("Library/Application Support/iTerm2/Scripts"),
                home.appendingPathComponent(".config/iterm2/AppSupport/Scripts")
            ]

            for scriptRoot in scriptRoots {
                let autoLaunchDir = scriptRoot.appendingPathComponent("AutoLaunch")
                let menuScriptURL = scriptRoot.appendingPathComponent("CodexTrafficBridge.py")
                let autoLaunchScriptURL = autoLaunchDir.appendingPathComponent("CodexTrafficBridge.py")

                try FileManager.default.createDirectory(at: autoLaunchDir, withIntermediateDirectories: true)
                try installBridgeCopy(from: sourceURL, to: menuScriptURL)
                try installBridgeCopy(from: sourceURL, to: autoLaunchScriptURL)
            }

            let launchResult = tryLaunchBridgeScript(named: "CodexTrafficBridge.py")
            if launchResult.success {
                actionMessage = "桥接脚本已安装，并已请求 iTerm 启动。几秒后点“重新扫描”。"
            } else {
                actionMessage = "桥接脚本已安装，但自动启动失败：\(launchResult.message)\n请在 iTerm 菜单 Scripts -> CodexTrafficBridge 中运行，或重启 iTerm。"
            }
        } catch {
            actionMessage = "桥接脚本安装失败：\(error.localizedDescription)"
        }
        onRefresh?()
    }

    private func installBridgeCopy(from sourceURL: URL, to targetURL: URL) throws {
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try FileManager.default.removeItem(at: targetURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: targetURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetURL.path)
    }

    private func tryLaunchBridgeScript(named scriptName: String) -> (success: Bool, message: String) {
        let launcherURL = URL(fileURLWithPath: "/Applications/iTerm.app/Contents/Resources/it2run")
        guard FileManager.default.fileExists(atPath: launcherURL.path) else {
            return (false, "找不到 iTerm it2run 启动器")
        }

        let process = Process()
        process.executableURL = launcherURL
        process.arguments = [scriptName]

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return (false, error.localizedDescription)
        }

        let output = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let error = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let message = (output + "\n" + error)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if process.terminationStatus == 0 {
            return (true, message.isEmpty ? "OK" : message)
        }
        return (false, message.isEmpty ? "退出码 \(process.terminationStatus)" : message)
    }

    private func doctorSummary() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fm = FileManager.default
        let menuScriptURL = home.appendingPathComponent("Library/Application Support/iTerm2/Scripts/CodexTrafficBridge.py")
        let autoLaunchScriptURL = home.appendingPathComponent("Library/Application Support/iTerm2/Scripts/AutoLaunch/CodexTrafficBridge.py")
        let runtimeURL = home.appendingPathComponent("Library/Application Support/iTerm2/iterm2env")
        let statusURL = home.appendingPathComponent("Library/Application Support/CodexTrafficLight/status.json")

        let bridgeOK = fm.fileExists(atPath: menuScriptURL.path)
            && fm.fileExists(atPath: autoLaunchScriptURL.path)
        let runtimeOK = fm.fileExists(atPath: runtimeURL.path)
        let accessibilityOK = AXIsProcessTrusted()

        var statusText = "缺失"
        var statusFresh = false
        if let data = try? Data(contentsOf: statusURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let updatedAt = object["updated_at"] as? TimeInterval {
            let age = Date().timeIntervalSince1970 - updatedAt
            statusFresh = age <= 30
            statusText = statusFresh ? String(format: "新鲜 %.1fs", age) : String(format: "过期 %.1fs", age)
        }

        let bridgeHealthy = bridgeOK && runtimeOK && statusFresh
        let accessibilityText: String
        if accessibilityOK {
            accessibilityText = "OK"
        } else if bridgeHealthy {
            accessibilityText = "未授权（桥接可用，非必需）"
        } else {
            accessibilityText = "未授权"
        }

        var nextSteps: [String] = []
        if !bridgeOK {
            nextSteps.append("点“安装桥接”")
        }
        if !runtimeOK {
            nextSteps.append("iTerm 执行 Scripts -> Manage -> Check for updated runtime")
        }
        if !accessibilityOK && !bridgeHealthy {
            nextSteps.append("打开辅助功能权限")
        }
        if runtimeOK && statusText == "缺失" {
            nextSteps.append("iTerm 执行 Scripts -> CodexTrafficBridge")
        }
        if nextSteps.isEmpty {
            nextSteps.append("点“重新扫描”验证状态")
        }

        return [
            "诊断：bridge=\(bridgeOK ? "OK" : "缺失") · runtime=\(runtimeOK ? "OK" : "缺失") · 辅助功能=\(accessibilityText) · 状态文件=\(statusText)",
            "下一步：\(nextSteps.joined(separator: "；"))"
        ].joined(separator: "\n")
    }

    @objc private func openAccessibilitySettings() {
        openSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    @objc private func openAutomationSettings() {
        openSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    private func openSettingsPane(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    func update(result: CodexScanResult, flashOn: Bool) {
        let color = displayColor(for: result.state, flashOn: flashOn)
        statusDot.layer?.backgroundColor = color.cgColor
        statusDot.layer?.shadowColor = color.cgColor

        titleLabel.stringValue = result.state.rawValue
        subtitleLabel.stringValue = result.state.summary

        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        scanMetaLabel.stringValue = "会话 \(result.sessions.count) · 命中 \(result.matchedSessions.count) · \(formatter.string(from: result.scannedAt))"

        var detailLines: [String] = []
        if let actionMessage, !actionMessage.isEmpty {
            detailLines.append(actionMessage)
        }
        if let error = result.error, !error.isEmpty {
            detailLines.append("错误：\(error)")
        }
        detailLabel.stringValue = detailLines.joined(separator: "\n")
        detailPanel.isHidden = detailLines.isEmpty

        clearSessionRows()
        if result.matchedSessions.isEmpty {
            sessionsTitleLabel.stringValue = "会话"
            sessionsCountLabel.stringValue = "\(result.sessions.count)"
            let text = result.sessions.isEmpty
                ? "没有可展示的 iTerm 会话。"
                : "扫描了 \(result.sessions.count) 个 iTerm 会话，未发现运行中或待确认的 Codex 任务。"
            addSessionRow(title: "没有运行中的 Codex 任务", preview: text, color: .tertiaryLabelColor)
        } else {
            sessionsTitleLabel.stringValue = "匹配会话"
            sessionsCountLabel.stringValue = "\(result.matchedSessions.count)/\(result.sessions.count)"
            for session in result.matchedSessions.prefix(4) {
                let display = sessionDisplayParts(session)
                addSessionRow(
                    title: display.title,
                    preview: display.preview,
                    color: color
                )
            }
            let hiddenCount = result.matchedSessions.count - min(result.matchedSessions.count, 4)
            if hiddenCount > 0 {
                addSessionRow(
                    title: "还有 \(hiddenCount) 个匹配会话",
                    preview: "已折叠显示，点击重新扫描可刷新列表。",
                    color: .tertiaryLabelColor
                )
            }
        }
    }

    private func sessionDisplayParts(_ session: CodexSession) -> (title: String, preview: String) {
        let lines = cleanedSessionLines(session.text)
        let prompt = lines.first { line in
            line.hasPrefix("›") || line.hasPrefix(">")
        }

        let title: String
        if let prompt {
            title = "\(compactSessionTitle(session)) \(String(prompt.prefix(80)))"
        } else {
            title = compactSessionTitle(session)
        }

        let preview = lines
            .filter { prompt == nil || $0 != prompt }
            .suffix(2)
            .joined(separator: " ")
        return (title, String(preview.prefix(120)))
    }

    private func cleanedSessionLines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { line in
            let cleaned = line.unicodeScalars.map { scalar -> String in
                CharacterSet.controlCharacters.contains(scalar) ? " " : String(scalar)
            }.joined()
            let collapsed = cleaned
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            return collapsed.isEmpty ? nil : collapsed
        }
    }

    private func compactSessionTitle(_ session: CodexSession) -> String {
        var parts = [session.window, session.tab]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let sessionName = session.session.trimmingCharacters(in: .whitespacesAndNewlines)
        if parts.isEmpty && !sessionName.isEmpty {
            parts.append(sessionName)
        } else if !sessionName.isEmpty && !looksLikeUUID(sessionName) {
            parts.append(sessionName)
        }
        return parts.isEmpty ? "iTerm session" : parts.joined(separator: " / ")
    }

    private func looksLikeUUID(_ value: String) -> Bool {
        value.count >= 32 && value.filter { $0 == "-" }.count >= 4
    }

    private func displayColor(for state: CodexLightState, flashOn: Bool) -> NSColor {
        if state == .needsConfirmation && !flashOn {
            return NSColor.systemRed.withAlphaComponent(0.08)
        }
        return state.color
    }
}

private enum PanelLayout {
    static let width: CGFloat = 380
    static let minHeight: CGFloat = 210
    static let maxHeight: CGFloat = 520
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let detector = CodexDetector()
    private let statusItem = NSStatusBar.system.statusItem(withLength: 15)
    private let popover = NSPopover()
    private let panelView = TrafficPanelView(
        frame: NSRect(x: 0, y: 0, width: PanelLayout.width, height: PanelLayout.minHeight)
    )
    private var scanTimer: Timer?
    private var flashTimer: Timer?
    private var lastResult = CodexScanResult(state: .idle, sessions: [], matchedSessions: [], error: nil, scannedAt: Date())
    private var flashOn = true
    private var lastLoggedState: CodexLightState?
    private var refreshInFlight = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupPopover()
        refresh()

        scanTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        flashTimer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] _ in
            self?.tickFlash()
        }
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.action = #selector(togglePopover(_:))
        button.target = self
        button.toolTip = "Codex 红绿灯"
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.title = ""
        button.attributedTitle = NSAttributedString(string: "")
        updateStatusTitle()
    }

    private func setupPopover() {
        let controller = NSViewController()
        controller.view = panelView
        panelView.onRefresh = { [weak self] in
            self?.refresh()
        }
        popover.contentViewController = controller
        popover.behavior = .transient
        updatePopoverSize()
    }

    private func refresh() {
        guard !refreshInFlight else { return }
        refreshInFlight = true

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let result = self.detector.scan()
            DispatchQueue.main.async {
                self.refreshInFlight = false
                if self.lastLoggedState != result.state {
                    self.lastLoggedState = result.state
                    writeAppLog("state=\(result.state.rawValue) sessions=\(result.sessions.count) matched=\(result.matchedSessions.count)")
                }
                self.lastResult = result
                self.updateStatusTitle()
                self.panelView.update(result: result, flashOn: self.flashOn)
                self.updatePopoverSize()
            }
        }
    }

    private func tickFlash() {
        flashOn.toggle()
        if lastResult.state == .needsConfirmation {
            updateStatusTitle()
            panelView.update(result: lastResult, flashOn: flashOn)
        }
    }

    private func updatePopoverSize() {
        let size = panelView.preferredContentSize(
            width: PanelLayout.width,
            minHeight: PanelLayout.minHeight,
            maxHeight: PanelLayout.maxHeight
        )
        guard abs(popover.contentSize.width - size.width) > 0.5
            || abs(popover.contentSize.height - size.height) > 0.5 else {
            return
        }
        popover.contentSize = size
    }

    private func updateStatusTitle() {
        guard let button = statusItem.button else { return }
        let color: NSColor
        let filled: Bool
        if lastResult.state == .needsConfirmation {
            color = flashOn ? NSColor.systemRed : NSColor.systemRed.withAlphaComponent(0.18)
            filled = flashOn
        } else {
            color = lastResult.state.color
            filled = true
        }
        button.image = makeStatusIcon(color: color, filled: filled)
        button.contentTintColor = nil
        button.setAccessibilityLabel("Codex 红绿灯：\(lastResult.state.rawValue)")
    }

    private func makeStatusIcon(color: NSColor, filled: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }

        NSGraphicsContext.current?.imageInterpolation = .high
        let dotSize: CGFloat = 15
        let dotRect = NSRect(
            x: (size.width - dotSize) / 2,
            y: (size.height - dotSize) / 2,
            width: dotSize,
            height: dotSize
        )
        let path = NSBezierPath(ovalIn: dotRect)
        if filled {
            color.setFill()
            path.fill()
        } else {
            color.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
        image.isTemplate = false
        return image
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}

if CommandLine.arguments.contains("--probe") {
    let result = CodexDetector().scan()
    print("state=\(result.state.rawValue)")
    print("sessions=\(result.sessions.count)")
    print("matched_sessions=\(result.matchedSessions.count)")
    if let error = result.error, !error.isEmpty {
        print("error=\(error)")
    }
    for session in result.matchedSessions.prefix(10) {
        let preview = session.text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(2)
            .joined(separator: " ")
        print("match=\(session.title) :: \(preview.prefix(200))")
    }
    if result.matchedSessions.isEmpty {
        for session in result.sessions.prefix(5) {
            let preview = session.text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .suffix(2)
                .joined(separator: " ")
            print("sample=\(session.title) :: \(preview.prefix(200))")
        }
    }
    exit(0)
}

if CommandLine.arguments.contains("--bridge-health") {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let menuScriptURL = home.appendingPathComponent("Library/Application Support/iTerm2/Scripts/CodexTrafficBridge.py")
    let autoLaunchScriptURL = home.appendingPathComponent("Library/Application Support/iTerm2/Scripts/AutoLaunch/CodexTrafficBridge.py")
    let runtimeURL = home.appendingPathComponent("Library/Application Support/iTerm2/iterm2env")
    let statusURL = home.appendingPathComponent("Library/Application Support/CodexTrafficLight/status.json")
    let bundledURL = Bundle.main.url(forResource: "CodexTrafficBridge", withExtension: "py")
    let sourceURL = bridgeScriptSourceURL()

    print("bundle_id=\(Bundle.main.bundleIdentifier ?? "unknown")")
    print("bundled_bridge=\(bundledURL?.path ?? "missing")")
    print("menu_bridge=\(menuScriptURL.path)")
    print("menu_bridge_exists=\(FileManager.default.fileExists(atPath: menuScriptURL.path))")
    print("autolaunch_bridge=\(autoLaunchScriptURL.path)")
    print("autolaunch_bridge_exists=\(FileManager.default.fileExists(atPath: autoLaunchScriptURL.path))")
    print("python_runtime=\(runtimeURL.path)")
    print("python_runtime_exists=\(FileManager.default.fileExists(atPath: runtimeURL.path))")

    if let sourceURL, let sourceData = try? Data(contentsOf: sourceURL) {
        let menuData = try? Data(contentsOf: menuScriptURL)
        let autoLaunchData = try? Data(contentsOf: autoLaunchScriptURL)
        print("menu_bridge_matches_source=\(menuData == sourceData)")
        print("autolaunch_bridge_matches_source=\(autoLaunchData == sourceData)")
    } else {
        print("menu_bridge_matches_source=false")
        print("autolaunch_bridge_matches_source=false")
    }

    print("status_file=\(statusURL.path)")
    guard let statusData = try? Data(contentsOf: statusURL) else {
        print("status_exists=false")
        if FileManager.default.fileExists(atPath: runtimeURL.path) {
            print("next_step=Run Scripts -> CodexTrafficBridge from iTerm, or restart iTerm for AutoLaunch. If it still fails, inspect Scripts -> Manage -> Console.")
        } else {
            print("next_step=iTerm Python runtime is missing. Open iTerm Scripts -> Manage -> Console, run Scripts -> Manage -> Check for updated runtime, then run Scripts -> CodexTrafficBridge.")
        }
        exit(0)
    }

    print("status_exists=true")
    if let object = try? JSONSerialization.jsonObject(with: statusData) as? [String: Any] {
        let now = Date().timeIntervalSince1970
        let updatedAt = object["updated_at"] as? TimeInterval
        let age = updatedAt.map { now - $0 }
        print("status_source=\(object["source"] as? String ?? "unknown")")
        print("status_state=\(object["state"] as? String ?? "unknown")")
        if let age {
            print(String(format: "status_age=%.1fs", age))
            print("status_fresh=\(age <= 30)")
        } else {
            print("status_age=unknown")
            print("status_fresh=false")
        }
        let sessions = object["sessions"] as? [[String: Any]] ?? []
        let matched = object["matched_sessions"] as? [[String: Any]] ?? []
        print("status_sessions=\(sessions.count)")
        print("status_matched_sessions=\(matched.count)")
    } else {
        print("status_parse_ok=false")
    }
    exit(0)
}

if CommandLine.arguments.contains("--doctor") {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let fm = FileManager.default
    let itermURL = URL(fileURLWithPath: "/Applications/iTerm.app")
    let menuScriptURL = home.appendingPathComponent("Library/Application Support/iTerm2/Scripts/CodexTrafficBridge.py")
    let autoLaunchScriptURL = home.appendingPathComponent("Library/Application Support/iTerm2/Scripts/AutoLaunch/CodexTrafficBridge.py")
    let runtimeURL = home.appendingPathComponent("Library/Application Support/iTerm2/iterm2env")
    let statusURL = home.appendingPathComponent("Library/Application Support/CodexTrafficLight/status.json")
    let sourceURL = bridgeScriptSourceURL()

    func mark(_ ok: Bool) -> String { ok ? "OK" : "MISSING" }
    func fileMatchesSource(_ targetURL: URL) -> Bool {
        guard let sourceURL,
              let sourceData = try? Data(contentsOf: sourceURL),
              let targetData = try? Data(contentsOf: targetURL) else {
            return false
        }
        return sourceData == targetData
    }
    func itermRunningFromPS() -> Bool? {
        guard let result = capturedStdout(executablePath: "/bin/ps", arguments: ["axco", "pid=,comm="]),
              result.status == 0 else {
            return nil
        }
        return result.output
            .lowercased()
            .contains("iterm2")
    }

    let workspaceSeesIterm = NSWorkspace.shared.runningApplications.contains { app in
        app.bundleIdentifier == "com.googlecode.iterm2"
            || app.localizedName == "iTerm"
            || app.localizedName == "iTerm2"
    }
    let psSeesIterm = itermRunningFromPS()
    let itermRunningDescription: String
    if workspaceSeesIterm || psSeesIterm == true {
        itermRunningDescription = "true"
    } else if psSeesIterm == nil {
        itermRunningDescription = "unknown"
    } else {
        itermRunningDescription = "false"
    }
    let axTrusted = AXIsProcessTrusted()
    let menuInstalled = fm.fileExists(atPath: menuScriptURL.path)
    let autoLaunchInstalled = fm.fileExists(atPath: autoLaunchScriptURL.path)
    let runtimeInstalled = fm.fileExists(atPath: runtimeURL.path)

    print("Codex Traffic Light Doctor")
    print("app_bundle_id=\(Bundle.main.bundleIdentifier ?? "unknown")")
    print("iterm_app=\(itermURL.path) [\(mark(fm.fileExists(atPath: itermURL.path)))]")
    print("iterm_running=\(itermRunningDescription)")
    print("iterm_visible_to_workspace=\(workspaceSeesIterm)")
    print("iterm_visible_to_ps=\(psSeesIterm.map { String($0) } ?? "unknown")")
    print("accessibility_trusted=\(axTrusted)")
    print("menu_bridge=\(menuScriptURL.path) [\(mark(menuInstalled))] matches_source=\(fileMatchesSource(menuScriptURL))")
    print("autolaunch_bridge=\(autoLaunchScriptURL.path) [\(mark(autoLaunchInstalled))] matches_source=\(fileMatchesSource(autoLaunchScriptURL))")
    print("python_runtime=\(runtimeURL.path) [\(mark(runtimeInstalled))]")
    print("status_file=\(statusURL.path) [\(mark(fm.fileExists(atPath: statusURL.path)))]")

    var statusFresh = false
    if let statusData = try? Data(contentsOf: statusURL),
       let object = try? JSONSerialization.jsonObject(with: statusData) as? [String: Any] {
        let updatedAt = object["updated_at"] as? TimeInterval
        let age = updatedAt.map { Date().timeIntervalSince1970 - $0 }
        print("status_source=\(object["source"] as? String ?? "unknown")")
        print("status_state=\(object["state"] as? String ?? "unknown")")
        if let age {
            statusFresh = age <= 30
            print(String(format: "status_age=%.1fs fresh=%@", age, statusFresh ? "true" : "false"))
        } else {
            print("status_age=unknown fresh=false")
        }
        if let error = object["error"] as? String, !error.isEmpty {
            print("status_error=\(error)")
        }
    }

    let bridgeHealthy = menuInstalled
        && autoLaunchInstalled
        && runtimeInstalled
        && statusFresh
        && fileMatchesSource(menuScriptURL)
        && fileMatchesSource(autoLaunchScriptURL)
    if !axTrusted && bridgeHealthy {
        print("accessibility_note=optional fallback; fresh iTerm bridge is active")
    }

    var nextSteps: [String] = []
    if !menuInstalled || !autoLaunchInstalled || !fileMatchesSource(menuScriptURL) || !fileMatchesSource(autoLaunchScriptURL) {
        nextSteps.append("Run ./install_iterm_bridge.sh or click 安装桥接 in the menu bar app.")
    }
    if !runtimeInstalled {
        nextSteps.append("In iTerm, run Scripts -> Manage -> Check for updated runtime, then Scripts -> CodexTrafficBridge.")
    } else if !fm.fileExists(atPath: statusURL.path) {
        nextSteps.append("In iTerm, run Scripts -> CodexTrafficBridge or restart iTerm for AutoLaunch.")
    }
    if !axTrusted && !bridgeHealthy {
        nextSteps.append("Grant Accessibility permission to CodexTrafficLight in System Settings -> Privacy & Security -> Accessibility.")
    }
    if nextSteps.isEmpty {
        nextSteps.append("Run --probe to verify current green/yellow/red state.")
    }

    print("next_steps:")
    for (index, step) in nextSteps.enumerated() {
        print("\(index + 1). \(step)")
    }
    exit(0)
}

if let demoIndex = CommandLine.arguments.firstIndex(of: "--demo-state") {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let statusDir = home.appendingPathComponent("Library/Application Support/CodexTrafficLight")
    let statusURL = statusDir.appendingPathComponent("status.json")
    let mode = CommandLine.arguments.indices.contains(demoIndex + 1)
        ? CommandLine.arguments[demoIndex + 1].lowercased()
        : ""

    if mode == "clear" {
        try? FileManager.default.removeItem(at: statusURL)
        print("demo_status=cleared")
        print("status_file=\(statusURL.path)")
        exit(0)
    }

    let state: String
    let text: String
    switch mode {
    case "idle":
        state = "idle"
        text = "regular shell prompt\nno active codex session"
    case "running":
        state = "running"
        text = "codex resume\nsandbox workspace-write\nworking on files..."
    case "confirm", "confirmation", "needsconfirmation":
        state = "needsConfirmation"
        text = "codex\nDo you want to allow this command?\ny/n"
    default:
        print("usage: --demo-state idle|running|confirm|clear")
        exit(2)
    }

    let session: [String: Any] = [
        "window": "Demo Window",
        "tab": "Demo Tab",
        "session": "Demo Session",
        "text": text
    ]
    let matchedSessions: [[String: Any]] = state == "idle" ? [] : [session]
    let payload: [String: Any] = [
        "updated_at": Date().timeIntervalSince1970,
        "source": "demo-state",
        "state": state,
        "sessions": [session],
        "matched_sessions": matchedSessions,
        "error": "demo state; run --demo-state clear to remove"
    ]

    do {
        try FileManager.default.createDirectory(at: statusDir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: statusURL, options: .atomic)
        print("demo_status=\(state)")
        print("status_file=\(statusURL.path)")
    } catch {
        print("demo_status_error=\(error.localizedDescription)")
        exit(1)
    }
    exit(0)
}

if CommandLine.arguments.contains("--self-test") {
    let detector = CodexDetector()
    let fixtures = [
        ("idle", "regular shell prompt"),
        ("idle", "codex\nGoal achieved (1h 11m)\n› Implement {feature}\ngpt-5.5 xhigh · ~"),
        ("idle", "codex\n用户说：任意一个 codex 需要我确认操作的时候闪红灯\nGoal achieved (1h 11m)"),
        ("idle", "codex\n用户说：Codex 在执行某些操作之前让我选 approve，或者拒绝并告诉 codex 下一步做什么\nGoal achieved (1h 11m)"),
        ("running", "codex resume\n• Working (15s • esc to interrupt)\ngpt-5.5 xhigh · ~"),
        ("running", "codex\n例如 Do you want to allow this command?\n─ Worked for 5m 56s\n› 还是不对\n• Working (18s • esc to interrupt)"),
        ("needsConfirmation", "codex\nDo you want to allow this command?"),
        ("needsConfirmation", "codex\nAllow Codex to run `sleep 1`?\nApprove\nReject"),
        ("needsConfirmation", "codex\nWould you like to run the following command?\nsleep 1\nYes, proceed\nNo, and tell Codex what to do differently")
    ]
    var failed = false
    for fixture in fixtures {
        let result = detector.classifyForTest(fixture.1)
        let actual: String
        switch result.state {
        case .idle:
            actual = "idle"
        case .running:
            actual = "running"
        case .needsConfirmation:
            actual = "needsConfirmation"
        case .unavailable:
            actual = "unavailable"
        }
        let ok = actual == fixture.0
        print("\(ok ? "PASS" : "FAIL") expected=\(fixture.0) actual=\(actual)")
        failed = failed || !ok
    }
    exit(failed ? 1 : 0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
