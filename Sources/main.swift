import Cocoa
import AVFoundation
import Carbon.HIToolbox
import SQLite3
import UserNotifications
import os
import IOKit.hid
import Speech

// MARK: - SQLite event log

final class EventLog {
    static let shared = EventLog()
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "xai.dictate.log")
    private let osLog = OSLog(subsystem: "com.example.xaidictate", category: "events")
    let dbURL: URL

    init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/xAIDictate")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dbURL = dir.appendingPathComponent("events.db")
        if sqlite3_open(dbURL.path, &db) == SQLITE_OK {
            let sql = """
            CREATE TABLE IF NOT EXISTS events(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts REAL NOT NULL,
                level TEXT NOT NULL,
                event TEXT NOT NULL,
                detail TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_ts ON events(ts);
            CREATE TABLE IF NOT EXISTS recordings(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts REAL NOT NULL,
                app_name TEXT NOT NULL,
                bundle_id TEXT NOT NULL,
                formatting_mode TEXT NOT NULL,
                raw_text TEXT NOT NULL,
                final_text TEXT NOT NULL,
                stt_ms INTEGER NOT NULL,
                audio_seconds REAL NOT NULL,
                audio_rms REAL NOT NULL,
                audio_peak REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_recordings_ts ON recordings(ts);
            """
            sqlite3_exec(db, sql, nil, nil, nil)
        }
    }

    func log(_ level: String, _ event: String, _ detail: String = "") {
        let ts = Date().timeIntervalSince1970
        os_log("%{public}@ %{public}@ %{public}@", log: osLog, type: .default, level, event, detail)
        NSLog("[xAIDictate] \(level) \(event) \(detail)")
        queue.async { [weak self] in
            guard let self = self, let db = self.db else { return }
            var stmt: OpaquePointer?
            let sql = "INSERT INTO events(ts, level, event, detail) VALUES(?, ?, ?, ?)"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, ts)
                sqlite3_bind_text(stmt, 2, (level as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 3, (event as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 4, (detail as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func tail(_ n: Int = 50) -> String {
        var out = ""
        queue.sync {
            guard let db = self.db else { return }
            var stmt: OpaquePointer?
            let sql = "SELECT ts, level, event, detail FROM events ORDER BY id DESC LIMIT ?"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(n))
                var rows: [String] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let ts = sqlite3_column_double(stmt, 0)
                    let level = String(cString: sqlite3_column_text(stmt, 1))
                    let event = String(cString: sqlite3_column_text(stmt, 2))
                    let detail = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                    let f = DateFormatter()
                    f.dateFormat = "HH:mm:ss.SSS"
                    let t = f.string(from: Date(timeIntervalSince1970: ts))
                    rows.append("\(t)  \(level.padding(toLength: 5, withPad: " ", startingAt: 0))  \(event)  \(detail)")
                }
                sqlite3_finalize(stmt)
                out = rows.reversed().joined(separator: "\n")
            }
        }
        return out
    }

    func saveRecording(
        appName: String,
        bundleID: String,
        formattingMode: String,
        rawText: String,
        finalText: String,
        sttMS: Int,
        audioStats: AudioStats
    ) {
        let ts = Date().timeIntervalSince1970
        queue.async { [weak self] in
            guard let self = self, let db = self.db else { return }
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO recordings(
                ts, app_name, bundle_id, formatting_mode,
                raw_text, final_text, stt_ms, audio_seconds, audio_rms, audio_peak
            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, ts)
                sqlite3_bind_text(stmt, 2, (appName as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 3, (bundleID as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 4, (formattingMode as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 5, (rawText as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 6, (finalText as NSString).utf8String, -1, nil)
                sqlite3_bind_int(stmt, 7, Int32(sttMS))
                sqlite3_bind_double(stmt, 8, audioStats.seconds)
                sqlite3_bind_double(stmt, 9, audioStats.rms)
                sqlite3_bind_double(stmt, 10, audioStats.peak)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    func recentRecordings(_ n: Int = 25) -> String {
        var out = ""
        queue.sync {
            guard let db = self.db else { return }
            var stmt: OpaquePointer?
            let sql = """
            SELECT ts, app_name, formatting_mode, stt_ms, audio_seconds, raw_text, final_text
            FROM recordings
            ORDER BY id DESC LIMIT ?
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(n))
                let f = DateFormatter()
                f.dateFormat = "HH:mm:ss"
                var rows: [String] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let ts = sqlite3_column_double(stmt, 0)
                    let app = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                    let mode = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                    let sttMS = sqlite3_column_int(stmt, 3)
                    let seconds = sqlite3_column_double(stmt, 4)
                    let raw = sqlite3_column_text(stmt, 5).map { String(cString: $0) } ?? ""
                    let final = sqlite3_column_text(stmt, 6).map { String(cString: $0) } ?? ""
                    let time = f.string(from: Date(timeIntervalSince1970: ts))
                    rows.append("""
                    \(time)  \(app)  [\(mode)]  stt=\(sttMS)ms  audio=\(String(format: "%.2fs", seconds))
                    raw:   \(raw)
                    final: \(final)
                    """)
                }
                sqlite3_finalize(stmt)
                out = rows.reversed().joined(separator: "\n\n")
            }
        }
        return out
    }
}

func LOG(_ level: String, _ event: String, _ detail: String = "") {
    EventLog.shared.log(level, event, detail)
}

struct AudioStats {
    let seconds: Double
    let rms: Double
    let peak: Double
}

struct PasteTarget {
    let appName: String
    let bundleID: String
    let formattingMode: String
}

final class AppSettings {
    static let shared = AppSettings()

    private enum Key {
        static let enableFormatting = "settings.enableFormatting"
        static let formattingMode = "settings.formattingMode"
        static let showHUD = "settings.showHUD"
        static let playSounds = "settings.playSounds"
        static let backend = "settings.backend"
    }

    // "xai" (cloud, default — preserves original behavior) or "apple" (on-device SFSpeechRecognizer)
    var backend: String {
        get { defaults.string(forKey: Key.backend) ?? "xai" }
        set { defaults.set(newValue, forKey: Key.backend) }
    }

    private let defaults = UserDefaults.standard

    var enableFormatting: Bool {
        get {
            if defaults.object(forKey: Key.enableFormatting) == nil { return true }
            return defaults.bool(forKey: Key.enableFormatting)
        }
        set { defaults.set(newValue, forKey: Key.enableFormatting) }
    }

    var formattingMode: String {
        get { defaults.string(forKey: Key.formattingMode) ?? "auto" }
        set { defaults.set(newValue, forKey: Key.formattingMode) }
    }

    var showHUD: Bool {
        get {
            if defaults.object(forKey: Key.showHUD) == nil { return true }
            return defaults.bool(forKey: Key.showHUD)
        }
        set { defaults.set(newValue, forKey: Key.showHUD) }
    }

    var playSounds: Bool {
        get {
            if defaults.object(forKey: Key.playSounds) == nil { return true }
            return defaults.bool(forKey: Key.playSounds)
        }
        set { defaults.set(newValue, forKey: Key.playSounds) }
    }
}

// Right Option = 61. To change, pick another keycode from <HIToolbox/Events.h> (e.g. kVK_F13 = 105).
let HOTKEY_KEYCODE: CGKeyCode = 61
let STT_URL = URL(string: "https://api.x.ai/v1/stt")!

// MARK: - Floating HUD

final class HUD {
    private var panel: NSPanel?
    private var dot: NSView?
    private var label: NSTextField?
    private var pulseTimer: Timer?

    func show(_ text: String, color: NSColor) {
        DispatchQueue.main.async {
            if self.panel == nil { self.build() }
            self.label?.stringValue = text
            self.dot?.layer?.backgroundColor = color.cgColor
            self.position()
            self.panel?.orderFrontRegardless()
            self.startPulse()
        }
    }

    func hide() {
        DispatchQueue.main.async {
            self.stopPulse()
            self.panel?.orderOut(nil)
        }
    }

    private func build() {
        let w: CGFloat = 180, h: CGFloat = 44
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.ignoresMouseEvents = true

        let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(white: 0, alpha: 0.82).cgColor
        content.layer?.cornerRadius = h / 2

        let d = NSView(frame: NSRect(x: 16, y: h/2 - 5, width: 10, height: 10))
        d.wantsLayer = true
        d.layer?.backgroundColor = NSColor.systemRed.cgColor
        d.layer?.cornerRadius = 5
        content.addSubview(d)

        let lbl = NSTextField(labelWithString: "Listening…")
        lbl.frame = NSRect(x: 34, y: 12, width: w - 44, height: 20)
        lbl.textColor = .white
        lbl.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        lbl.backgroundColor = .clear
        lbl.isBezeled = false
        lbl.isEditable = false
        content.addSubview(lbl)

        p.contentView = content
        self.panel = p
        self.dot = d
        self.label = lbl
    }

    private func position() {
        guard let p = panel, let screen = NSScreen.main else { return }
        let f = screen.visibleFrame
        let size = p.frame.size
        let origin = NSPoint(
            x: f.midX - size.width / 2,
            y: f.minY + 80
        )
        p.setFrameOrigin(origin)
    }

    private func startPulse() {
        stopPulse()
        pulseTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let d = self?.dot, let layer = d.layer else { return }
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = 1.0
            anim.toValue = 0.25
            anim.duration = 0.3
            anim.autoreverses = true
            layer.add(anim, forKey: "pulse")
        }
    }

    private func stopPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
        dot?.layer?.removeAnimation(forKey: "pulse")
        dot?.layer?.opacity = 1.0
    }
}

final class Dictator: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var eventTap: CFMachPort?
    var eventTapSource: CFRunLoopSource?
    var tapWatchdog: Timer?
    var engine: AVAudioEngine?
    var file: AVAudioFile?
    var recordingURL: URL?
    var recording = false
    var apiKey = ""
    let hud = HUD()
    var microphoneAlertVisible = false
    var pendingTarget: PasteTarget?
    var pendingAudioStats: AudioStats?
    var settingsWindow: NSWindow?
    var formattingCheckbox: NSButton?
    var formattingModePopup: NSPopUpButton?
    var showHUDCheckbox: NSButton?
    var playSoundsCheckbox: NSButton?
    var backendXAIItem: NSMenuItem?
    var backendAppleItem: NSMenuItem?

    func applicationDidFinishLaunching(_ n: Notification) {
        LOG("INFO", "app_launch", "pid=\(getpid()) bundle=\(Bundle.main.bundlePath)")
        NSApp.setActivationPolicy(.accessory)
        buildMenu()
        loadKey()
        LOG("INFO", "api_key", apiKey.isEmpty ? "missing" : "present len=\(apiKey.count)")
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        LOG("INFO", "mic_status_startup", "\(micStatus.rawValue)")
        refreshEventTap(reason: "launch", prompt: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.presentMicrophoneHelpIfNeeded(status: AVCaptureDevice.authorizationStatus(for: .audio))
        }
    }

    func checkAccessibility(prompt: Bool = true) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        LOG(trusted ? "INFO" : "WARN", "accessibility", trusted ? "trusted" : "not_trusted (prompt shown)")
        return trusted
    }

    func checkInputMonitoring(prompt: Bool = true) -> Bool {
        // macOS 10.15+: listening to global key events via CGEventTap requires
        // the "Input Monitoring" permission, separate from Accessibility.
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        let name: String
        switch access {
        case kIOHIDAccessTypeGranted: name = "granted"
        case kIOHIDAccessTypeDenied:  name = "denied"
        default:                      name = "unknown"
        }
        LOG(access == kIOHIDAccessTypeGranted ? "INFO" : "ERROR",
            "input_monitoring", name)
        if access != kIOHIDAccessTypeGranted && prompt {
            // Triggers the prompt the first time; no-op afterwards.
            let _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            LOG("WARN", "input_monitoring_prompt",
                "Requested — open System Settings → Privacy & Security → Input Monitoring and enable xAIDictate, then relaunch.")
        }
        return access == kIOHIDAccessTypeGranted
    }

    func refreshEventTap(reason: String, prompt: Bool) {
        let axTrusted = checkAccessibility(prompt: prompt)
        let inputMonitoringGranted = checkInputMonitoring(prompt: prompt)
        guard axTrusted && inputMonitoringGranted else {
            teardownEventTap()
            LOG("WARN", "event_tap_inactive", "reason=\(reason) ax=\(axTrusted) input_monitoring=\(inputMonitoringGranted)")
            return
        }
        installEventTap()
    }

    // MARK: - Menu bar

    func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon("mic")
        let m = NSMenu()
        m.addItem(withTitle: "Hold Right Option to dictate", action: nil, keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        m.addItem(withTitle: "Set API Key…", action: #selector(promptKey), keyEquivalent: "")
        m.addItem(.separator())
        let backendHeader = NSMenuItem(title: "Backend", action: nil, keyEquivalent: "")
        backendHeader.isEnabled = false
        m.addItem(backendHeader)
        let xaiItem = NSMenuItem(title: "xAI (cloud)", action: #selector(selectBackendXAI), keyEquivalent: "")
        xaiItem.tag = 100
        m.addItem(xaiItem)
        let appleItem = NSMenuItem(title: "Apple (on-device)", action: #selector(selectBackendApple), keyEquivalent: "")
        appleItem.tag = 101
        m.addItem(appleItem)
        self.backendXAIItem = xaiItem
        self.backendAppleItem = appleItem
        m.addItem(.separator())
        m.addItem(withTitle: "Show Recent Dictations…", action: #selector(showDictations), keyEquivalent: "d")
        m.addItem(withTitle: "Show Recent Events…", action: #selector(showEvents), keyEquivalent: "l")
        m.addItem(withTitle: "Reveal Log DB in Finder", action: #selector(revealDB), keyEquivalent: "")
        m.addItem(withTitle: "Request Microphone Access", action: #selector(requestMicrophoneAccess), keyEquivalent: "")
        m.addItem(withTitle: "Re-check Accessibility", action: #selector(recheckAX), keyEquivalent: "")
        m.addItem(withTitle: "Re-check Input Monitoring", action: #selector(recheckIM), keyEquivalent: "")
        m.addItem(withTitle: "Open Input Monitoring Settings", action: #selector(openInputMonitoringPane), keyEquivalent: "")
        m.addItem(withTitle: "Open Microphone Settings", action: #selector(openMicrophonePane), keyEquivalent: "")
        m.addItem(withTitle: "Test Paste ('hello from xAI')", action: #selector(testPaste), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Quit", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        for it in m.items { it.target = self }
        statusItem.menu = m
        syncBackendMenu()
    }

    func syncBackendMenu() {
        let b = AppSettings.shared.backend
        backendXAIItem?.state = (b == "xai") ? .on : .off
        backendAppleItem?.state = (b == "apple") ? .on : .off
    }

    @objc func selectBackendXAI() {
        AppSettings.shared.backend = "xai"
        LOG("INFO", "backend_selected", "xai")
        syncBackendMenu()
    }

    @objc func selectBackendApple() {
        AppSettings.shared.backend = "apple"
        LOG("INFO", "backend_selected", "apple")
        syncBackendMenu()
        // Pre-warm authorization so the first dictation doesn't stall on the prompt
        ensureSpeechAuthorization { granted in
            LOG("INFO", "apple_auth", granted ? "granted" : "denied")
        }
    }

    func setIcon(_ state: String) {
        DispatchQueue.main.async {
            guard let btn = self.statusItem.button else { return }
            switch state {
            case "rec":  btn.title = "● REC"
            case "busy": btn.title = "⋯"
            default:     btn.title = "🎙"
            }
        }
    }

    // MARK: - API key (macOS Keychain)

    static let keychainService = "xAIDictate"
    static let keychainAccount = NSUserName()

    func keychainRead() -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let s = String(data: data, encoding: .utf8) else {
            if status != errSecItemNotFound {
                LOG("WARN", "keychain_read_error", "OSStatus=\(status)")
            }
            return nil
        }
        return s
    }

    func keychainWrite(_ value: String) {
        let data = Data(value.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
        ]
        let status = SecItemCopyMatching(base as CFDictionary, nil)
        if status == errSecSuccess {
            let s = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            LOG(s == errSecSuccess ? "INFO" : "ERROR", "keychain_update", "OSStatus=\(s)")
        } else {
            var add = base
            add[kSecValueData as String] = data
            let s = SecItemAdd(add as CFDictionary, nil)
            LOG(s == errSecSuccess ? "INFO" : "ERROR", "keychain_add", "OSStatus=\(s)")
        }
    }

    func loadKey() {
        if let env = ProcessInfo.processInfo.environment["XAI_API_KEY"], !env.isEmpty {
            apiKey = env
            LOG("INFO", "key_source", "env")
            return
        }
        if let s = keychainRead(), !s.isEmpty {
            apiKey = s.trimmingCharacters(in: .whitespacesAndNewlines)
            LOG("INFO", "key_source", "keychain")
            return
        }
        // Legacy fallback: old plaintext file. Migrate into keychain, then delete.
        let legacy = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/xai-dictate/api_key")
        if let s = try? String(contentsOf: legacy, encoding: .utf8) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                apiKey = trimmed
                keychainWrite(trimmed)
                try? FileManager.default.removeItem(at: legacy)
                LOG("INFO", "key_source", "legacy_file (migrated to keychain)")
                return
            }
        }
        LOG("WARN", "key_source", "none")
    }

    @objc func promptKey() {
        let a = NSAlert()
        a.messageText = "xAI API Key"
        a.informativeText = "Stored in the macOS Keychain under service \"\(Self.keychainService)\"."
        let tf = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        tf.stringValue = apiKey
        a.accessoryView = tf
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            let v = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            apiKey = v
            keychainWrite(v)
        }
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            buildSettingsWindow()
        }
        syncSettingsControls()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showEvents() {
        let text = EventLog.shared.tail(100)
        let a = NSAlert()
        a.messageText = "Recent events"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 680, height: 360))
        let tv = NSTextView(frame: scroll.bounds)
        tv.isEditable = false
        tv.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.string = text.isEmpty ? "(no events yet)" : text
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        a.accessoryView = scroll
        a.addButton(withTitle: "Copy")
        a.addButton(withTitle: "Close")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    @objc func showDictations() {
        let text = EventLog.shared.recentRecordings(25)
        let a = NSAlert()
        a.messageText = "Recent dictations"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 760, height: 420))
        let tv = NSTextView(frame: scroll.bounds)
        tv.isEditable = false
        tv.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.string = text.isEmpty ? "(no dictations yet)" : text
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        a.accessoryView = scroll
        a.addButton(withTitle: "Copy")
        a.addButton(withTitle: "Close")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    func buildSettingsWindow() {
        let rect = NSRect(x: 0, y: 0, width: 420, height: 240)
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "xAI Dictate Settings"
        window.center()
        window.isReleasedWhenClosed = false

        let content = NSView(frame: rect)
        let stack = NSStackView(frame: NSRect(x: 24, y: 24, width: rect.width - 48, height: rect.height - 48))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14

        let intro = NSTextField(labelWithString: "Small native controls for formatting, HUD, and sound behavior.")
        intro.font = NSFont.systemFont(ofSize: 13)
        intro.textColor = .secondaryLabelColor
        intro.maximumNumberOfLines = 2
        intro.preferredMaxLayoutWidth = rect.width - 48
        stack.addArrangedSubview(intro)

        let formattingCheckbox = NSButton(checkboxWithTitle: "Enable app-aware formatting before paste", target: self, action: #selector(settingsCheckboxChanged(_:)))
        formattingCheckbox.tag = 1
        stack.addArrangedSubview(formattingCheckbox)
        self.formattingCheckbox = formattingCheckbox

        let modeRow = NSStackView()
        modeRow.orientation = .horizontal
        modeRow.alignment = .centerY
        modeRow.spacing = 10
        let modeLabel = NSTextField(labelWithString: "Formatting mode:")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 180, height: 28), pullsDown: false)
        popup.addItems(withTitles: ["Auto", "Default", "Chat", "Prose", "Code", "Terminal"])
        popup.target = self
        popup.action = #selector(settingsFormattingModeChanged(_:))
        modeRow.addArrangedSubview(modeLabel)
        modeRow.addArrangedSubview(popup)
        stack.addArrangedSubview(modeRow)
        self.formattingModePopup = popup

        let hudCheckbox = NSButton(checkboxWithTitle: "Show floating HUD while recording/transcribing", target: self, action: #selector(settingsCheckboxChanged(_:)))
        hudCheckbox.tag = 2
        stack.addArrangedSubview(hudCheckbox)
        self.showHUDCheckbox = hudCheckbox

        let soundCheckbox = NSButton(checkboxWithTitle: "Play start sound when recording begins", target: self, action: #selector(settingsCheckboxChanged(_:)))
        soundCheckbox.tag = 3
        stack.addArrangedSubview(soundCheckbox)
        self.playSoundsCheckbox = soundCheckbox

        let note = NSTextField(labelWithString: "Auto formatting can be forced to a single mode if you want consistent output across apps.")
        note.font = NSFont.systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.maximumNumberOfLines = 2
        note.preferredMaxLayoutWidth = rect.width - 48
        stack.addArrangedSubview(note)

        content.addSubview(stack)
        window.contentView = content
        settingsWindow = window
    }

    func syncSettingsControls() {
        let settings = AppSettings.shared
        formattingCheckbox?.state = settings.enableFormatting ? .on : .off
        showHUDCheckbox?.state = settings.showHUD ? .on : .off
        playSoundsCheckbox?.state = settings.playSounds ? .on : .off
        let titleByMode = [
            "auto": "Auto",
            "default": "Default",
            "chat": "Chat",
            "prose": "Prose",
            "code": "Code",
            "terminal": "Terminal",
        ]
        formattingModePopup?.selectItem(withTitle: titleByMode[settings.formattingMode] ?? "Auto")
        formattingModePopup?.isEnabled = settings.enableFormatting
    }

    @objc func settingsCheckboxChanged(_ sender: NSButton) {
        let settings = AppSettings.shared
        switch sender.tag {
        case 1:
            settings.enableFormatting = sender.state == .on
        case 2:
            settings.showHUD = sender.state == .on
            if sender.state == .off { hud.hide() }
        case 3:
            settings.playSounds = sender.state == .on
        default:
            break
        }
        syncSettingsControls()
        LOG("INFO", "settings_checkbox_changed", "tag=\(sender.tag) state=\(sender.state.rawValue)")
    }

    @objc func settingsFormattingModeChanged(_ sender: NSPopUpButton) {
        let modeByTitle = [
            "Auto": "auto",
            "Default": "default",
            "Chat": "chat",
            "Prose": "prose",
            "Code": "code",
            "Terminal": "terminal",
        ]
        let mode = modeByTitle[sender.titleOfSelectedItem ?? "Auto"] ?? "auto"
        AppSettings.shared.formattingMode = mode
        LOG("INFO", "settings_formatting_mode", mode)
    }

    @objc func revealDB() {
        NSWorkspace.shared.activateFileViewerSelecting([EventLog.shared.dbURL])
    }

    @objc func requestMicrophoneAccess() {
        ensureMicrophoneAccess { granted in
            if !granted {
                self.presentMicrophoneHelpIfNeeded(status: AVCaptureDevice.authorizationStatus(for: .audio))
            }
        }
    }

    @objc func recheckAX() {
        refreshEventTap(reason: "recheck_accessibility", prompt: true)
    }

    @objc func recheckIM() {
        refreshEventTap(reason: "recheck_input_monitoring", prompt: true)
    }

    @objc func openInputMonitoringPane() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openMicrophonePane() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func presentMicrophoneHelpIfNeeded(status: AVAuthorizationStatus) {
        guard !microphoneAlertVisible else { return }
        guard status == .notDetermined || status == .denied || status == .restricted else { return }
        microphoneAlertVisible = true

        let a = NSAlert()
        a.messageText = "Microphone Access Needed"
        switch status {
        case .authorized:
            a.informativeText = "Microphone access is already authorized."
            a.addButton(withTitle: "OK")
        case .notDetermined:
            a.informativeText = "xAI Dictate is a menu bar app. There is no main window. To use dictation, allow microphone access when prompted."
            a.addButton(withTitle: "Request Access")
        case .denied, .restricted:
            a.informativeText = "Microphone access is currently denied for xAI Dictate. Open System Settings and enable it in Privacy & Security -> Microphone."
            a.addButton(withTitle: "Open Settings")
        @unknown default:
            a.informativeText = "Microphone access status is unknown."
            a.addButton(withTitle: "OK")
        }
        a.addButton(withTitle: "Close")
        NSApp.activate(ignoringOtherApps: true)
        let result = a.runModal()
        microphoneAlertVisible = false

        guard result == .alertFirstButtonReturn else { return }
        switch status {
        case .authorized:
            break
        case .notDetermined:
            ensureMicrophoneAccess { _ in }
        case .denied, .restricted:
            self.openMicrophonePane()
        @unknown default:
            break
        }
    }

    @objc func testPaste() {
        LOG("INFO", "test_paste", "triggered from menu")
        paste("hello from xAI Dictate")
    }

    // MARK: - Global hotkey (CGEventTap)

    func installEventTap() {
        if let tap = eventTap {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                LOG("INFO", "event_tap_reenabled", "existing_tap")
            }
            if tapWatchdog == nil { installTapWatchdog() }
            return
        }
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<Dictator>.fromOpaque(refcon!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                LOG("WARN", "tap_disabled", type == .tapDisabledByTimeout ? "timeout" : "user_input")
                DispatchQueue.main.async {
                    me.refreshEventTap(
                        reason: type == .tapDisabledByTimeout ? "tap_disabled_timeout" : "tap_disabled_user_input",
                        prompt: false
                    )
                }
                return Unmanaged.passUnretained(event)
            }
            if type == .flagsChanged {
                let kc = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
                if kc == HOTKEY_KEYCODE {
                    let pressed = event.flags.contains(.maskAlternate)
                    // Dispatch all work off the tap thread — if this callback blocks,
                    // macOS disables the tap and we miss subsequent events.
                    DispatchQueue.main.async { me.handleHotkey(pressed: pressed) }
                }
            }
            return Unmanaged.passUnretained(event)
        }
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: cb,
            userInfo: refcon
        ) else {
            LOG("ERROR", "event_tap_create_failed", "Accessibility not granted — app will idle until restart after grant")
            return
        }
        eventTap = tap
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        eventTapSource = src
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        LOG("INFO", "event_tap_installed", "keycode=\(HOTKEY_KEYCODE)")
        installTapWatchdog()
    }

    func installTapWatchdog() {
        // Watchdog: some macOS builds silently disable event taps (e.g. after
        // synthetic event posts or wake-from-sleep). Poll every 2s and re-enable.
        tapWatchdog?.invalidate()
        tapWatchdog = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self, let t = self.eventTap else { return }
            if !CGEvent.tapIsEnabled(tap: t) {
                let inputMonitoringGranted = self.checkInputMonitoring(prompt: false)
                let axTrusted = self.checkAccessibility(prompt: false)
                guard axTrusted && inputMonitoringGranted else {
                    self.teardownEventTap()
                    LOG("WARN", "event_tap_inactive", "reason=watchdog ax=\(axTrusted) input_monitoring=\(inputMonitoringGranted)")
                    return
                }
                CGEvent.tapEnable(tap: t, enable: true)
                LOG("WARN", "tap_watchdog", "reenabled")
            }
        }
    }

    func teardownEventTap() {
        tapWatchdog?.invalidate()
        tapWatchdog = nil
        if let src = eventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), src, .commonModes)
            eventTapSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
            LOG("INFO", "event_tap_removed", "")
        }
    }

    func handleHotkey(pressed: Bool) {
        LOG("DEBUG", "hotkey", "pressed=\(pressed) recording=\(recording)")
        if pressed && !recording { startRecording() }
        else if !pressed && recording { stopAndTranscribe() }
    }

    // MARK: - Recording

    func startRecording() {
        ensureMicrophoneAccess { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                self.notify("Dictate", "Microphone access required")
                self.openMicrophonePane()
                return
            }
            self.startRecordingNow()
        }
    }

    func ensureMicrophoneAccess(_ completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            LOG("INFO", "mic_status", "authorized")
            completion(true)
        case .notDetermined:
            LOG("WARN", "mic_status", "not_determined_requesting")
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                LOG(granted ? "INFO" : "ERROR", "mic_access_prompt", granted ? "granted" : "denied")
                DispatchQueue.main.async {
                    if !granted { self.openMicrophonePane() }
                    completion(granted)
                }
            }
        case .denied, .restricted:
            LOG("ERROR", "mic_status", "denied_or_restricted")
            presentMicrophoneHelpIfNeeded(status: .denied)
            completion(false)
        @unknown default:
            LOG("ERROR", "mic_status", "unknown")
            completion(false)
        }
    }

    func startRecordingNow() {
        let eng = AVAudioEngine()
        let input = eng.inputNode
        let hw = input.outputFormat(forBus: 0)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("xai-dictate-\(Int(Date().timeIntervalSince1970)).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: hw.sampleRate,
            AVNumberOfChannelsKey: hw.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            let f = try AVAudioFile(forWriting: url, settings: settings)
            input.installTap(onBus: 0, bufferSize: 4096, format: hw) { buf, _ in
                try? f.write(from: buf)
            }
            try eng.start()
            engine = eng; file = f; recordingURL = url
            recording = true
            setIcon("rec")
            if AppSettings.shared.playSounds {
                NSSound(named: "Tink")?.play()
            }
            if AppSettings.shared.showHUD {
                hud.show("Listening…", color: .systemRed)
            }
            LOG("INFO", "rec_start", "sr=\(Int(hw.sampleRate)) ch=\(hw.channelCount) file=\(url.lastPathComponent)")
        } catch {
            LOG("ERROR", "rec_start_failed", "\(error)")
            notify("Dictate", "Could not start mic: \(error.localizedDescription)")
        }
    }

    func stopAndTranscribe() {
        recording = false
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        file = nil  // closing the AVAudioFile flushes the WAV header
        setIcon("busy")
        if AppSettings.shared.showHUD {
            hud.show("Transcribing…", color: .systemYellow)
        }
        guard let url = recordingURL else { setIcon("mic"); hud.hide(); return }
        recordingURL = nil

        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        pendingTarget = currentTarget()
        if let target = pendingTarget {
            LOG("INFO", "paste_target", "app=\(target.appName) bundle=\(target.bundleID) mode=\(target.formattingMode)")
        }
        if let stats = analyzeAudio(url: url) {
            pendingAudioStats = stats
            LOG("INFO", "rec_stop", String(format: "bytes=%d seconds=%.2f rms=%.5f peak=%.5f", size, stats.seconds, stats.rms, stats.peak))
        } else {
            pendingAudioStats = nil
            LOG("INFO", "rec_stop", "bytes=\(size)")
        }
        if size < 8_000 {
            LOG("WARN", "rec_too_short", "bytes=\(size) discarded")
            pendingTarget = nil
            pendingAudioStats = nil
            try? FileManager.default.removeItem(at: url)
            setIcon("mic"); hud.hide(); return
        }
        transcribe(url: url)
    }

    // MARK: - STT dispatch

    func transcribe(url: URL) {
        let backend = AppSettings.shared.backend
        LOG("INFO", "stt_backend", backend)
        switch backend {
        case "apple":
            transcribeWithApple(url: url)
        default:
            transcribeWithXAI(url: url)
        }
    }

    // Shared post-transcription path: cleanup, format, persist, paste.
    // Called by both backends on success.
    private func finishTranscription(url: URL, rawText: String, t0: Date, backend: String) {
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = self.pendingTarget ?? self.currentTarget()
        let finalText = self.formatTranscript(trimmed, for: target)
        let stats = self.pendingAudioStats ?? AudioStats(seconds: 0, rms: 0, peak: 0)
        EventLog.shared.saveRecording(
            appName: target.appName,
            bundleID: target.bundleID,
            formattingMode: "\(backend):\(target.formattingMode)",
            rawText: trimmed,
            finalText: finalText,
            sttMS: ms,
            audioStats: stats
        )
        LOG("INFO", "stt_ok", "backend=\(backend) ms=\(ms) chars=\(trimmed.count) final_chars=\(finalText.count) app=\(target.appName) mode=\(target.formattingMode)")
        try? FileManager.default.removeItem(at: url)
        self.pendingTarget = nil
        self.pendingAudioStats = nil
        DispatchQueue.main.async {
            self.setIcon("mic")
            self.hud.hide()
            self.paste(finalText)
        }
    }

    private func failTranscription(url: URL, reason: String, detail: String, backend: String, keepFile: Bool = false) {
        if keepFile {
            persistFailedRecording(from: url, reason: reason)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
        LOG("ERROR", reason, "backend=\(backend) \(detail)")
        self.pendingTarget = nil
        self.pendingAudioStats = nil
        DispatchQueue.main.async {
            self.setIcon("mic")
            self.hud.hide()
        }
    }

    // MARK: - xAI backend (cloud)

    func transcribeWithXAI(url: URL) {
        guard !apiKey.isEmpty else {
            LOG("ERROR", "stt_no_key", "")
            notify("Dictate", "No API key — set one via menu bar (or switch to Apple backend)")
            failTranscription(url: url, reason: "stt_no_key", detail: "", backend: "xai")
            return
        }
        LOG("INFO", "stt_upload_start", url.lastPathComponent)
        let t0 = Date()
        let boundary = "----xai\(UUID().uuidString)"
        var req = URLRequest(url: STT_URL)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func add(field: String, value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(field)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        add(field: "language", value: "en")
        add(field: "format", value: "true")
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"rec.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        if let d = try? Data(contentsOf: url) { body.append(d) }
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self = self else { return }
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            if let err = err {
                self.notify("Dictate", "Network: \(err.localizedDescription)")
                self.failTranscription(url: url, reason: "stt_network_error", detail: "\(err.localizedDescription) ms=\(ms)", backend: "xai")
                return
            }
            let http = resp as? HTTPURLResponse
            let status = http?.statusCode ?? -1
            guard let data = data else {
                self.notify("Dictate", "Empty response")
                self.failTranscription(url: url, reason: "stt_empty_response", detail: "status=\(status) ms=\(ms)", backend: "xai")
                return
            }
            guard status == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = (json["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                let body = String(data: data, encoding: .utf8) ?? "?"
                self.notify("Dictate", "STT error \(status)")
                self.failTranscription(url: url, reason: "stt_bad_response", detail: "status=\(status) ms=\(ms) body=\(body.prefix(400))", backend: "xai", keepFile: true)
                return
            }
            self.finishTranscription(url: url, rawText: text, t0: t0, backend: "xai")
        }.resume()
    }

    // MARK: - Apple backend (on-device SFSpeechRecognizer)
    //
    // Uses SFSpeechRecognizer with requiresOnDeviceRecognition=true so audio never leaves the
    // machine. On Apple Silicon + macOS 13+ this uses the same on-device models that power
    // system Dictation. Cold-start downloads a locale model the first time it's used.
    //
    // The WAV on disk is already PCM at the mic's native sample rate, written by
    // AVAudioFile in startRecordingNow(). SFSpeechURLRecognitionRequest handles the decode.

    private var appleRecognizer: SFSpeechRecognizer?
    private var appleTask: SFSpeechRecognitionTask?

    func transcribeWithApple(url: URL) {
        let t0 = Date()
        LOG("INFO", "stt_apple_start", url.lastPathComponent)

        ensureSpeechAuthorization { [weak self] authorized in
            guard let self = self else { return }
            guard authorized else {
                self.notify("Dictate", "Speech Recognition permission denied — System Settings → Privacy → Speech Recognition")
                self.failTranscription(url: url, reason: "stt_apple_no_auth", detail: "", backend: "apple")
                return
            }
            let locale = Locale(identifier: "en-US")
            let recognizer = self.appleRecognizer ?? SFSpeechRecognizer(locale: locale)
            self.appleRecognizer = recognizer
            guard let recognizer = recognizer, recognizer.isAvailable else {
                self.notify("Dictate", "Apple speech recognizer unavailable")
                self.failTranscription(url: url, reason: "stt_apple_unavailable", detail: "locale=\(locale.identifier)", backend: "apple")
                return
            }
            if recognizer.supportsOnDeviceRecognition == false {
                LOG("WARN", "stt_apple_on_device_unsupported", "will use network path")
            }

            let request = SFSpeechURLRecognitionRequest(url: url)
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            request.shouldReportPartialResults = false
            if #available(macOS 13.0, *) {
                request.addsPunctuation = true
            }

            self.appleTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self = self else { return }
                if let error = error {
                    self.notify("Dictate", "Apple STT: \(error.localizedDescription)")
                    self.failTranscription(url: url, reason: "stt_apple_error", detail: error.localizedDescription, backend: "apple", keepFile: true)
                    return
                }
                guard let result = result, result.isFinal else { return }
                let text = result.bestTranscription.formattedString
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.failTranscription(url: url, reason: "stt_apple_empty", detail: "", backend: "apple")
                    return
                }
                self.finishTranscription(url: url, rawText: text, t0: t0, backend: "apple")
            }
        }
    }

    private func ensureSpeechAuthorization(_ completion: @escaping (Bool) -> Void) {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { completion(true); return }
        if current == .denied || current == .restricted { completion(false); return }
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { completion(status == .authorized) }
        }
    }

    func analyzeAudio(url: URL) -> AudioStats? {
        guard let audioFile = try? AVAudioFile(forReading: url) else { return nil }
        let format = audioFile.processingFormat
        let frameCount = AVAudioFrameCount(audioFile.length)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              (try? audioFile.read(into: buffer)) != nil,
              let channel = buffer.floatChannelData?[0] else { return nil }

        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return nil }
        var sumSquares = 0.0
        var peak = 0.0
        for i in 0..<frames {
            let sample = Double(channel[i])
            sumSquares += sample * sample
            peak = max(peak, abs(sample))
        }
        return AudioStats(
            seconds: Double(frames) / format.sampleRate,
            rms: sqrt(sumSquares / Double(frames)),
            peak: peak
        )
    }

    func persistFailedRecording(from url: URL, reason: String) {
        let dir = EventLog.shared.dbURL.deletingLastPathComponent().appendingPathComponent("failed")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("\(reason)-\(Int(Date().timeIntervalSince1970)).wav")
        do {
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.copyItem(at: url, to: target)
            LOG("WARN", "saved_failed_audio", target.path)
        } catch {
            LOG("ERROR", "save_failed_audio_error", error.localizedDescription)
        }
    }

    func currentTarget() -> PasteTarget {
        let app = NSWorkspace.shared.frontmostApplication
        let appName = app?.localizedName ?? "Unknown"
        let bundleID = app?.bundleIdentifier ?? "unknown"
        return PasteTarget(
            appName: appName,
            bundleID: bundleID,
            formattingMode: formattingMode(forAppName: appName, bundleID: bundleID)
        )
    }

    func formattingMode(forAppName appName: String, bundleID: String) -> String {
        let haystack = "\(appName) \(bundleID)".lowercased()
        if haystack.contains("terminal") || haystack.contains("iterm") || haystack.contains("warp") {
            return "terminal"
        }
        if haystack.contains("xcode") || haystack.contains("visual studio code") || haystack.contains("zed") {
            return "code"
        }
        if haystack.contains("slack") || haystack.contains("discord") || haystack.contains("messages") ||
            haystack.contains("whatsapp") || haystack.contains("telegram") || haystack.contains("mail") {
            return "chat"
        }
        if haystack.contains("notion") || haystack.contains("obsidian") || haystack.contains("notes") ||
            haystack.contains("word") || haystack.contains("pages") {
            return "prose"
        }
        return "default"
    }

    func formatTranscript(_ text: String, for target: PasteTarget) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        let settings = AppSettings.shared
        guard settings.enableFormatting else { return trimmed }
        let mode = settings.formattingMode == "auto" ? target.formattingMode : settings.formattingMode

        switch mode {
        case "terminal":
            return normalizeInlineWhitespace(asciiPunctuation(trimmed))
        case "code":
            return asciiPunctuation(trimmed)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        case "chat", "prose", "default":
            let normalized = normalizeSentenceSpacing(trimmed)
            if mode == "chat" || mode == "default" {
                return collapseBlankLines(normalized)
            }
            return normalized
        default:
            return trimmed
        }
    }

    func asciiPunctuation(_ text: String) -> String {
        text
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "—", with: "--")
            .replacingOccurrences(of: "–", with: "-")
    }

    func normalizeInlineWhitespace(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func normalizeSentenceSpacing(_ text: String) -> String {
        var out = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        out = out.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: " *([,.;:!?]) *", with: "$1 ", options: .regularExpression)
        out = out.replacingOccurrences(of: " +\n", with: "\n", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func collapseBlankLines(_ text: String) -> String {
        text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
    }

    // MARK: - Paste

    func paste(_ text: String) {
        let pb = NSPasteboard.general
        let saved = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(text, forType: .string)

        let src = CGEventSource(stateID: .combinedSessionState)
        let v = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        LOG("INFO", "paste", "chars=\(text.count)")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            pb.clearContents()
            if let saved = saved { pb.setString(saved, forType: .string) }
        }
    }

    // MARK: - Notification

    func notify(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let deliver = {
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                let request = UNNotificationRequest(
                    identifier: UUID().uuidString,
                    content: content,
                    trigger: nil
                )
                center.add(request) { error in
                    if let error = error {
                        LOG("ERROR", "notification_add_failed", error.localizedDescription)
                    }
                }
            }

            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliver()
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                    if let error = error {
                        LOG("ERROR", "notification_auth_error", error.localizedDescription)
                        return
                    }
                    if granted {
                        deliver()
                    } else {
                        LOG("WARN", "notification_auth_denied", "")
                    }
                }
            case .denied:
                LOG("WARN", "notification_denied", "")
            @unknown default:
                LOG("WARN", "notification_unknown_status", "")
            }
        }
    }
}

let app = NSApplication.shared
let delegate = Dictator()
app.delegate = delegate
app.run()
