import AppKit

enum DebugLog {
    static let enabled = CommandLine.arguments.contains("--verbose")
    private static let lock = NSLock()
    private static let logURL = URL(fileURLWithPath: "/tmp/codex-touchbar.log")

    static func start() {
        guard enabled else { return }
        try? Data().write(to: logURL)
        write("verbose logging enabled; arguments=\(CommandLine.arguments)")
    }

    static func write(_ message: String) {
        guard enabled else { return }
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        print(line, terminator: "")
        lock.lock()
        defer { lock.unlock() }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8) ?? Data())
            try? handle.close()
        }
    }
}

enum SessionState: String, Sendable {
    case active = "Active"
    case idle = "Idle"
    case stopped = "Stopped"

    var symbol: String {
        switch self {
        case .active: "●"
        case .idle: "○"
        case .stopped: "■"
        }
    }
}

enum AgentProvider: String, Sendable {
    case codex = "Codex"
    case claude = "Claude"

    var icon: String {
        switch self {
        case .codex: "⌘"
        case .claude: "✦"
        }
    }

    var symbolName: String {
        switch self {
        case .codex: "terminal.fill"
        case .claude: "sparkles"
        }
    }

    @MainActor
    func image(size: CGFloat) -> NSImage? {
        let image = Bundle.main.url(forResource: self == .codex ? "codex-pixel" : "claude-pixel", withExtension: "png").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: symbolName, accessibilityDescription: rawValue)
        guard let image else { return nil }
        image.size = NSSize(width: size, height: size)
        return image
    }
}

struct CodexSession: Hashable, Sendable {
    let provider: AgentProvider
    let sessionID: String?
    let pid: Int32
    let command: String
    let directory: String
    let state: SessionState
    let started: String
    let displayTitle: String?
    let subagents: [SubagentInfo]

    var subagentSummary: String {
        subagents.isEmpty ? "" : " · \(subagents.count) agents"
    }

    var shortDirectory: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return directory.replacingOccurrences(of: home, with: "~")
    }

    var title: String {
        if let displayTitle, !displayTitle.isEmpty { return displayTitle }
        let leaf = URL(fileURLWithPath: directory).lastPathComponent
        return leaf.isEmpty ? "Codex session" : leaf
    }

    var identity: String {
        "\(provider.rawValue):\(sessionID ?? String(pid)):\(directory)"
    }
}

struct SubagentInfo: Hashable, Sendable {
    let pid: Int32
    let directory: String
    let state: SessionState
    let command: String

    var shortDirectory: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return directory.replacingOccurrences(of: home, with: "~")
    }
}

final class SessionStore: @unchecked Sendable {
    func sessions() -> [CodexSession] {
        let codex = codexSessions()
        let claude = ClaudeSessionStore.sessions()
        return (codex + claude).sorted { $0.identity < $1.identity }
    }

    private func codexSessions() -> [CodexSession] {
        DebugLog.write("session scan: launching ps")
        let busyDirectories = Self.busyDirectories()
        let appServerSessions = CodexAppServerStore.sessions()
        let appServerByDirectory = Dictionary(grouping: appServerSessions, by: { $0.directory })
        DebugLog.write("session scan: app-server returned \(appServerSessions.count) threads")
        DebugLog.write("session scan: active turn directories=\(busyDirectories.sorted())")
        guard let result = Self.runCommand("/bin/ps", arguments: ["-axo", "pid=,ppid=,state=,command="], timeout: 3) else {
            return []
        }
        let data = result.data
        DebugLog.write("session scan: ps exited=\(result.status), bytes=\(data.count)")
        guard let text = String(data: data, encoding: .utf8) else { return [] }

        let lines = text.split(separator: "\n")
        DebugLog.write("session scan: ps returned \(lines.count) lines")
        struct ProcessRecord {
            let pid: Int32
            let ppid: Int32
            let state: SessionState
            let command: String
            let directory: String
        }

        let candidates: [ProcessRecord] = lines.compactMap { line in
            let raw = String(line)
            let fields = raw.split(maxSplits: 3, whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count == 4, let pid = Int32(fields[0]), let ppid = Int32(fields[1]) else { return nil }
            let command = String(fields[3])
            guard command.localizedCaseInsensitiveContains("codex") else { return nil }
            guard !command.localizedCaseInsensitiveContains("codex-touchbar") else { return nil }
            guard !command.localizedCaseInsensitiveContains("app-server"),
                  !command.localizedCaseInsensitiveContains("code-mode-host"),
                  !command.localizedCaseInsensitiveContains("exec-server") else { return nil }
            DebugLog.write("session scan: candidate pid=\(pid) ppid=\(ppid) state=\(fields[2]) command=\(command)")

            let processState: SessionState
            switch fields[2].first {
            case "R": processState = .active
            case "T": processState = .stopped
            default: processState = .idle
            }
            let directory = Self.workingDirectory(for: pid) ?? "~"
            return ProcessRecord(pid: pid, ppid: ppid, state: processState, command: command, directory: directory)
        }

        let candidatePIDs = Set(candidates.map(\.pid))
        let roots = candidates.filter { !candidatePIDs.contains($0.ppid) }
        let rootPIDs = Set(roots.map(\.pid))
        var subagentsByRoot: [Int32: [SubagentInfo]] = [:]
        for candidate in candidates where !rootPIDs.contains(candidate.pid) {
            var parent = candidate.ppid
            var rootPID: Int32?
            while candidatePIDs.contains(parent) {
                if rootPIDs.contains(parent) {
                    rootPID = parent
                    break
                }
                parent = candidates.first(where: { $0.pid == parent })?.ppid ?? 0
            }
            if let rootPID {
                subagentsByRoot[rootPID, default: []].append(SubagentInfo(pid: candidate.pid, directory: candidate.directory, state: candidate.state, command: candidate.command))
            }
        }

        let found: [CodexSession] = roots.map { root in
            let subagents = subagentsByRoot[root.pid, default: []].sorted { $0.pid < $1.pid }
            let processState = root.state
            let pid = root.pid
            let directory = root.directory
            let serverSession = appServerByDirectory[directory]?.first
            let state = serverSession?.state ?? (busyDirectories.contains(directory) ? .active : processState)
            let source = serverSession == nil ? (busyDirectories.contains(directory) ? "turn-history" : "process") : "app-server"
            DebugLog.write("session scan: pid=\(pid) directory=\(directory) state=\(state.rawValue) source=\(source)")
            DebugLog.write("session scan: pid=\(pid) subagents=\(subagents.count)")
            return CodexSession(provider: .codex, sessionID: serverSession?.sessionID, pid: pid, command: root.command, directory: directory, state: state, started: "", displayTitle: serverSession?.displayTitle, subagents: subagents)
        }
        .sorted { $0.pid < $1.pid }
        DebugLog.write("session scan: found \(found.count) Codex candidates")
        return found
    }

    private static func busyDirectories() -> Set<String> {
        let codexDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let stateDatabase = codexDirectory.appendingPathComponent("state_5.sqlite").path
        let historyDatabase = codexDirectory.appendingPathComponent("thread_history_1.sqlite").path
        guard FileManager.default.fileExists(atPath: stateDatabase),
              FileManager.default.fileExists(atPath: historyDatabase) else {
            DebugLog.write("session scan: Codex turn databases unavailable")
            return []
        }

        let query = "ATTACH DATABASE '\(historyDatabase)' AS history; SELECT DISTINCT cwd FROM threads t JOIN history.thread_turns h ON h.thread_id = t.id WHERE h.status = 'inProgress' AND t.archived = 0 AND cwd IS NOT NULL;"
        guard let result = runCommand("/usr/bin/sqlite3", arguments: ["-readonly", "-noheader", stateDatabase, query], timeout: 2) else {
            DebugLog.write("session scan: active-turn database query failed")
            return []
        }
        let paths = String(data: result.data, encoding: .utf8)?.split(separator: "\n").map(String.init) ?? []
        DebugLog.write("session scan: active-turn database returned \(paths.count) directories")
        return Set(paths.filter { $0.hasPrefix("/") })
    }

    private static func workingDirectory(for pid: Int32) -> String? {
        DebugLog.write("session scan: launching lsof for pid=\(pid)")
        guard let result = runCommand("/usr/sbin/lsof", arguments: ["-a", "-p", String(pid), "-d", "cwd", "-Fn"], timeout: 2) else {
            return nil
        }
        let text = String(data: result.data, encoding: .utf8) ?? ""
        let directory = text.split(separator: "\n").first(where: { $0.hasPrefix("n") }).map { String($0.dropFirst()) }
        DebugLog.write("session scan: lsof pid=\(pid) directory=\(directory ?? "<unavailable>")")
        return directory
    }

    static func runCommand(_ executable: String, arguments: [String], timeout: TimeInterval) -> (status: Int32, data: Data)? {
        let outputURL = URL(fileURLWithPath: "/tmp/codex-touchbar-\(UUID().uuidString).out")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: outputURL) }

        guard let output = FileHandle(forWritingAtPath: outputURL.path) else {
            DebugLog.write("command failed: cannot open output file for \(executable)")
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output

        do {
            try process.run()
        } catch {
            output.closeFile()
            DebugLog.write("command failed to launch \(executable): \(error)")
            return nil
        }

        guard waitFor(process, timeout: timeout) else {
            DebugLog.write("command timed out: \(executable) \(arguments.joined(separator: " "))")
            process.terminate()
            output.closeFile()
            return nil
        }
        output.closeFile()
        let data = (try? Data(contentsOf: outputURL)) ?? Data()
        return (process.terminationStatus, data)
    }

    static func runCommandWithInput(_ executable: String, arguments: [String], input: Data, timeout: TimeInterval) -> (status: Int32, data: Data)? {
        let inputURL = URL(fileURLWithPath: "/tmp/codex-touchbar-\(UUID().uuidString).in")
        let outputURL = URL(fileURLWithPath: "/tmp/codex-touchbar-\(UUID().uuidString).out")
        FileManager.default.createFile(atPath: inputURL.path, contents: input)
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: inputURL)
            try? FileManager.default.removeItem(at: outputURL)
        }
        guard let inputHandle = FileHandle(forReadingAtPath: inputURL.path),
              let outputHandle = FileHandle(forWritingAtPath: outputURL.path) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = inputHandle
        process.standardOutput = outputHandle
        process.standardError = outputHandle
        do { try process.run() } catch { return nil }
        guard waitFor(process, timeout: timeout) else {
            process.terminate()
            inputHandle.closeFile()
            outputHandle.closeFile()
            return nil
        }
        inputHandle.closeFile()
        outputHandle.closeFile()
        return (process.terminationStatus, (try? Data(contentsOf: outputURL)) ?? Data())
    }

    private static func waitFor(_ process: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        return !process.isRunning
    }
}

@MainActor
private final class SessionWindowController: NSWindowController, NSTouchBarDelegate {
    private let store = SessionStore()
    private var sessions: [CodexSession] = []
    private var selectedIndex = 0
    private var refreshTimer: Timer?
    private var dogFrames: [NSImage] = []
    private var dogFrameIndex = 0
    private var dogTimer: Timer?
    private var presentedTouchBar: NSTouchBar?
    private let titleLabel = NSTextField(labelWithString: "No Codex sessions")
    private let detailLabel = NSTextField(labelWithString: "Start a Codex session to see it here")
    private let stateLabel = NSTextField(labelWithString: "")
    private let sessionListLabel = NSTextField(labelWithString: "")

    private let previousID = NSTouchBarItem.Identifier("com.hbahadorzadeh.codex-touchbar.previous")
    private let nextID = NSTouchBarItem.Identifier("com.hbahadorzadeh.codex-touchbar.next")
    private let dogID = NSTouchBarItem.Identifier("com.hbahadorzadeh.codex-touchbar.dog")
    private let sessionID = NSTouchBarItem.Identifier("com.hbahadorzadeh.codex-touchbar.session")
    private let stateID = NSTouchBarItem.Identifier("com.hbahadorzadeh.codex-touchbar.state")
    private let directoryID = NSTouchBarItem.Identifier("com.hbahadorzadeh.codex-touchbar.directory")

    func makeGlobalTouchBar() -> NSTouchBar {
        let bar = buildTouchBar()
        presentedTouchBar = bar
        return bar
    }

    override init(window: NSWindow?) {
        super.init(window: window)
        buildWindow()
        loadDogFrames()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        dogTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.advanceDog() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 190), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Shepherd"
        window.isReleasedWhenClosed = false
        window.center()

        let stack = NSStackView(views: [titleLabel, detailLabel, stateLabel, sessionListLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 28, left: 28, bottom: 28, right: 28)
        titleLabel.font = .systemFont(ofSize: 24, weight: .semibold)
        detailLabel.textColor = .secondaryLabelColor
        stateLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        sessionListLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        sessionListLabel.textColor = .secondaryLabelColor
        sessionListLabel.maximumNumberOfLines = 8
        window.contentView = stack
        window.touchBar = buildTouchBar()
        self.window = window
    }

    private func buildTouchBar() -> NSTouchBar {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [.flexibleSpace, dogID, previousID, sessionID, directoryID, stateID, nextID, .flexibleSpace]
        return bar
    }

    private func loadDogFrames() {
        dogFrames = (0..<4).compactMap { index in
            guard let url = Bundle.main.url(forResource: "shepherd-dog-\(index)", withExtension: "png"),
                  let image = NSImage(contentsOf: url) else { return nil }
            image.size = NSSize(width: 30, height: 30)
            return image
        }
    }

    private func advanceDog() {
        guard !dogFrames.isEmpty else { return }
        dogFrameIndex = (dogFrameIndex + 1) % dogFrames.count
        refreshTouchBarItems()
    }

    func refresh() {
        DebugLog.write("refresh requested")
        Task.detached { [store] in
            DebugLog.write("background session scan started")
            let foundSessions = store.sessions()
            DebugLog.write("background session scan completed: \(foundSessions.count) sessions")
            await MainActor.run { [weak self] in
                self?.applySessions(foundSessions)
            }
        }
    }

    private func applySessions(_ foundSessions: [CodexSession]) {
        let oldIdentity = sessions.indices.contains(selectedIndex) ? sessions[selectedIndex].identity : nil
        sessions = foundSessions
        if let oldIdentity, let index = sessions.firstIndex(where: { $0.identity == oldIdentity }) { selectedIndex = index }
        else { selectedIndex = min(selectedIndex, max(0, sessions.count - 1)) }
        updateContent()
    }

    private func updateContent() {
        guard sessions.indices.contains(selectedIndex) else {
            titleLabel.stringValue = "No Codex sessions"
            detailLabel.stringValue = "Start a Codex session to see it here"
            stateLabel.stringValue = ""
            sessionListLabel.stringValue = ""
            refreshTouchBarItems()
            return
        }
        let session = sessions[selectedIndex]
        titleLabel.attributedStringValue = providerTitle(for: session, fontSize: 24)
        detailLabel.stringValue = "Base: \(session.shortDirectory)"
        stateLabel.stringValue = "\(session.state.symbol)  \(session.state.rawValue)  •  \(session.command)"
        sessionListLabel.attributedStringValue = providerSessionList()
        refreshTouchBarItems()
    }

    private func refreshTouchBarItems() {
        if let windowTouchBar = window?.touchBar {
            updateTouchBarItems(windowTouchBar)
        }
        if let presentedTouchBar {
            updateTouchBarItems(presentedTouchBar)
        }
    }

    private func updateTouchBarItems(_ touchBar: NSTouchBar) {
        if let item = touchBar.item(forIdentifier: dogID) as? NSCustomTouchBarItem,
           let imageView = item.view as? NSImageView,
           dogFrames.indices.contains(dogFrameIndex) {
            imageView.image = dogFrames[dogFrameIndex]
        }
        if let item = touchBar.item(forIdentifier: sessionID) as? NSCustomTouchBarItem,
           let button = item.view as? NSButton {
            if let session = sessions.indices.contains(selectedIndex) ? sessions[selectedIndex] : nil {
                button.title = "\(session.provider.icon)  \(session.title)\(session.subagentSummary)"
                button.image = session.provider.image(size: 16)
                button.imagePosition = .imageLeading
                button.toolTip = "\(session.provider.rawValue) session"
            } else {
                button.title = "No sessions"
                button.image = nil
            }
        }
        if let item = touchBar.item(forIdentifier: directoryID) as? NSCustomTouchBarItem,
           let button = item.view as? NSButton {
            button.title = sessions.indices.contains(selectedIndex) ? sessions[selectedIndex].shortDirectory : ""
        }
        if let item = touchBar.item(forIdentifier: stateID) as? NSCustomTouchBarItem,
           let button = item.view as? NSButton {
            button.title = sessions.indices.contains(selectedIndex)
                ? "\(sessions[selectedIndex].state.symbol) \(sessions[selectedIndex].state.rawValue)"
                : "No sessions"
        }
    }

    private func providerTitle(for session: CodexSession, fontSize: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: "\(session.provider.icon)  "))
        if let image = session.provider.image(size: fontSize * 0.8) {
            let attachment = NSTextAttachment()
            attachment.image = image
            result.append(NSAttributedString(attachment: attachment))
            result.append(NSAttributedString(string: "  "))
        }
        result.append(NSAttributedString(string: "\(session.provider.rawValue)  ·  \(session.title)\(session.subagentSummary)"))
        result.addAttribute(.font, value: NSFont.systemFont(ofSize: fontSize, weight: .semibold), range: NSRange(location: 0, length: result.length))
        return result
    }

    private func providerSessionList() -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, item) in sessions.enumerated() {
            result.append(NSAttributedString(string: index == selectedIndex ? "› " : "  "))
            if let image = item.provider.image(size: 13) {
                let attachment = NSTextAttachment()
                attachment.image = image
                result.append(NSAttributedString(attachment: attachment))
                result.append(NSAttributedString(string: "  "))
            } else {
                result.append(NSAttributedString(string: "\(item.provider.icon)  "))
            }
            result.append(NSAttributedString(string: "\(item.provider.rawValue.padding(toLength: 6, withPad: " ", startingAt: 0)) \(item.shortDirectory)  \(item.state.rawValue)\(item.subagentSummary)"))
            for subagent in item.subagents {
                result.append(NSAttributedString(string: "\n      ↳ \(subagent.shortDirectory)  \(subagent.state.rawValue)"))
            }
            if index < sessions.count - 1 { result.append(NSAttributedString(string: "\n")) }
        }
        result.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), range: NSRange(location: 0, length: result.length))
        result.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: result.length))
        return result
    }

    func selectPrevious() { move(by: -1) }
    func selectNext() { move(by: 1) }

    private func move(by offset: Int) {
        guard !sessions.isEmpty else { return }
        selectedIndex = (selectedIndex + offset + sessions.count) % sessions.count
        updateContent()
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if identifier == dogID {
            let item = NSCustomTouchBarItem(identifier: identifier)
            if !dogFrames.isEmpty {
                let imageView = NSImageView(image: dogFrames[dogFrameIndex])
                imageView.imageScaling = .scaleProportionallyDown
                item.view = imageView
            } else {
                let label = NSTextField(labelWithString: "🐕")
                item.view = label
            }
            return item
        }
        if identifier == previousID { return buttonItem(identifier, title: "‹", action: #selector(previousPressed), toolTip: "Previous Codex session") }
        if identifier == nextID { return buttonItem(identifier, title: "›", action: #selector(nextPressed), toolTip: "Next Codex session") }
        if identifier == sessionID {
            let item = NSCustomTouchBarItem(identifier: identifier)
            let session = sessions.indices.contains(selectedIndex) ? sessions[selectedIndex] : nil
            let title = session.map { "\($0.provider.icon)  \($0.title)\($0.subagentSummary)" } ?? "No sessions"
            let button = NSButton(title: title, target: self, action: #selector(refreshPressed))
            if let session, let image = session.provider.image(size: 16) {
                button.image = image
                button.imagePosition = .imageLeading
                button.toolTip = "\(session.provider.rawValue) session"
            }
            button.bezelStyle = .texturedRounded
            item.view = button
            return item
        }
        if identifier == directoryID {
            let item = NSCustomTouchBarItem(identifier: identifier)
            let directory = sessions.indices.contains(selectedIndex) ? sessions[selectedIndex].shortDirectory : ""
            let button = NSButton(title: directory, target: nil, action: nil)
            button.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            button.alignment = .center
            button.isBordered = false
            button.frame = NSRect(x: 0, y: 0, width: 180, height: 30)
            item.view = button
            return item
        }
        if identifier == stateID {
            let item = NSCustomTouchBarItem(identifier: identifier)
            let state = sessions.indices.contains(selectedIndex) ? sessions[selectedIndex].state : nil
            let button = NSButton(title: state.map { "\($0.symbol) \($0.rawValue)" } ?? "No sessions", target: nil, action: nil)
            button.alignment = .center
            button.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
            button.isBordered = false
            button.frame = NSRect(x: 0, y: 0, width: 90, height: 30)
            item.view = button
            return item
        }
        return nil
    }

    private func buttonItem(_ identifier: NSTouchBarItem.Identifier, title: String, action: Selector, toolTip: String) -> NSTouchBarItem {
        let item = NSCustomTouchBarItem(identifier: identifier)
        let button = NSButton(title: title, target: self, action: action)
        button.toolTip = toolTip
        button.font = .systemFont(ofSize: 20, weight: .medium)
        item.view = button
        return item
    }

    @objc private func previousPressed() { selectPrevious() }
    @objc private func nextPressed() { selectNext() }
    @objc private func refreshPressed() { refresh() }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.level = .floating
        window?.orderFrontRegardless()
        window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var controller: SessionWindowController!
    private var iconFrames: [NSImage] = []
    private var iconTimer: Timer?
    private var iconFrameIndex = 0
    private var controlStripItem: NSCustomTouchBarItem?
    private var controlStripTimer: Timer?
    private var globalTouchBar: NSTouchBar?
    private var globalTouchBarPresented = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        DebugLog.start()
        DebugLog.write("applicationDidFinishLaunching")
        controller = SessionWindowController(window: nil)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = true
        configureStatusIcon()
        installGlobalTouchBar()
        NotificationCenter.default.addObserver(self, selector: #selector(reinstallGlobalTouchBar), name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(reinstallGlobalTouchBar), name: NSApplication.didResignActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(reinstallGlobalTouchBar), name: NSApplication.didHideNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(reinstallGlobalTouchBar), name: NSApplication.didUnhideNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(reinstallGlobalTouchBar), name: NSWindow.didMiniaturizeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reinstallGlobalTouchBar), name: NSWindow.didDeminiaturizeNotification, object: nil)
        controlStripTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.installGlobalTouchBar() }
        }

        let menu = NSMenu()
        menu.addItem(menuItem(title: "Show sessions in Touch Bar", action: #selector(showGlobalTouchBar)))
        menu.addItem(menuItem(title: "Show session window", action: #selector(showWindow)))
        menu.addItem(.separator())
        menu.addItem(menuItem(title: "Refresh sessions", action: #selector(refresh), keyEquivalent: "r"))
        menu.addItem(.separator())
        menu.addItem(menuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))
        menu.delegate = self
        statusItem.menu = menu
        DebugLog.write("status item installed")
        DispatchQueue.main.async { [weak self] in
            DebugLog.write("starting session scan")
            self?.controller.refresh()
        }
    }

    private func menuItem(title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 30))
        let button = NSButton(title: title, target: self, action: action)
        button.frame = NSRect(x: 8, y: 2, width: 244, height: 26)
        button.font = NSFont.menuFont(ofSize: 13)
        button.alignment = .left
        button.isBordered = false
        button.contentTintColor = NSColor.controlTextColor
        row.addSubview(button)
        item.view = row
        return item
    }

    private func installGlobalTouchBar() {
        if let item = controlStripItem {
            _ = PrivateTouchBar.install(item: item)
            return
        }
        let item = NSCustomTouchBarItem(identifier: PrivateTouchBar.identifier)
        let button = NSButton(title: "🐕", target: self, action: #selector(showGlobalTouchBar))
        button.toolTip = "Codex and Claude sessions"
        button.bezelStyle = .texturedRounded
        item.view = button
        controlStripItem = item
        _ = PrivateTouchBar.install(item: item)
    }

    @objc private func reinstallGlobalTouchBar() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.installGlobalTouchBar()
            if self.globalTouchBarPresented, let globalTouchBar = self.globalTouchBar {
                _ = PrivateTouchBar.present(touchBar: globalTouchBar)
            }
        }
    }

    @objc private func showGlobalTouchBar() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            DebugLog.write("menu action: show sessions in Touch Bar")
            let touchBar = self.controller.makeGlobalTouchBar()
            self.globalTouchBar = touchBar
            guard PrivateTouchBar.present(touchBar: touchBar) else {
                self.controller.showWindow(nil)
                return
            }
            self.globalTouchBarPresented = true
        }
    }

    private func configureStatusIcon() {
        iconFrames = (0..<4).compactMap { index in
            guard let url = Bundle.main.url(forResource: "shepherd-dog-\(index)", withExtension: "png"),
                  let image = NSImage(contentsOf: url) else { return nil }
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = false
            return image
        }

        guard let button = statusItem.button else { return }
        button.title = ""
        button.toolTip = "Shepherd: Codex and Claude sessions"
        button.setAccessibilityLabel("Codex and Claude sessions")
        button.imageScaling = .scaleProportionallyDown
        button.imagePosition = .imageLeading

        if let firstFrame = iconFrames.first {
            button.image = firstFrame
            startIconAnimation()
        } else if let image = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: "Codex") {
            image.isTemplate = true
            button.image = image
        } else {
            button.title = "◉"
        }
        DebugLog.write("status item configured (dog frames: \(iconFrames.count))")
    }

    private func advanceIcon() {
        guard !iconFrames.isEmpty else { return }
        iconFrameIndex = (iconFrameIndex + 1) % iconFrames.count
        statusItem.button?.image = iconFrames[iconFrameIndex]
    }

    private func startIconAnimation() {
        guard iconTimer == nil, !iconFrames.isEmpty else { return }
        iconTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.advanceIcon() }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        iconTimer?.invalidate()
        iconTimer = nil
    }

    func menuDidClose(_ menu: NSMenu) {
        startIconAnimation()
    }

    @objc private func showWindow() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.async { [weak self] in
            DebugLog.write("menu action: show session window")
            self?.controller.showWindow(nil)
        }
    }

    @objc private func refresh() {
        statusItem.menu?.cancelTracking()
        DebugLog.write("menu action: refresh sessions")
        controller.refresh()
    }

    @objc private func quit() {
        statusItem.menu?.cancelTracking()
        DebugLog.write("menu action: quit")
        NSApp.terminate(nil)
    }
}

