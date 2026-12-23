import AppKit
import Carbon.HIToolbox
import CoreGraphics
import ServiceManagement

/// What the two post-capture editors (markup for stills, trim for movies)
/// have in common, so the delegate can host either behind one window dance.
protocol EditorWindowController: AnyObject {
    var onClose: (() -> Void)? { get set }
    func present()
}

extension AnnotationEditorWindowController: EditorWindowController {}
extension TrimEditorWindowController: EditorWindowController {}

/// Tells other apps (WinHub's notch) when a recording runs. `startedAt` is a
/// Unix time while recording and missing otherwise; `recordingStateRequest`
/// asks for the current state again.
enum RecordingBroadcast {
    static let state = Notification.Name("com.version2.snipper.recordingState")
    static let request = Notification.Name("com.version2.snipper.recordingStateRequest")

    static func post(startedAt: Date?) {
        DistributedNotificationCenter.default().postNotificationName(
            state, object: startedAt.map { String($0.timeIntervalSince1970) }, userInfo: nil, deliverImmediately: true)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // ── Shortcuts ─────────────────────────────────────────────────────────
    // ⇧⌥S snips, ⇧⌥D records (press again to stop), ⇧⌥T grabs text, ⇧⌥H opens the
    // history. To rebind,
    // change these constants (key codes are `kVK_ANSI_*`, modifiers are Carbon
    // flags: shiftKey / optionKey / controlKey / cmdKey).
    private let keyCode = UInt32(kVK_ANSI_S)
    private let recordKeyCode = UInt32(kVK_ANSI_D)
    private let textKeyCode = UInt32(kVK_ANSI_T)
    private let historyKeyCode = UInt32(kVK_ANSI_H)
    private let modifiers = UInt32(shiftKey | optionKey)
    // ──────────────────────────────────────────────────────────────────────

    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var recordHotKey: HotKey?
    private var textHotKey: HotKey?
    private var historyHotKey: HotKey?
    private var history: HistoryWindowController?
    private var recordingTimer: Timer?
    private var isRecording = false
    private let screenshots = ScreenshotService()
    private lazy var recorder = RecordingService(saveDirectory: screenshots.saveDirectory)
    private lazy var retention = RetentionService(directory: screenshots.saveDirectory)
    private let thumbnail = ThumbnailController()
    private var editors: [EditorWindowController] = []

    private var destinationItems: [(item: NSMenuItem, value: ScreenshotService.Destination)] = []
    private var loginItem: NSMenuItem?
    private var recordItem: NSMenuItem?
    private var audioItem: NSMenuItem?

    private let defaultsKey = "destination"
    private let audioDefaultsKey = "recordSystemAudio"

    func applicationDidFinishLaunching(_ notification: Notification) {
        restoreDestination()
        buildStatusItem()
        registerHotKey()
        retention.start()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(broadcastRecordingState), name: RecordingBroadcast.request, object: nil)
        screenshots.onCapture = { [weak self] result in
            self?.thumbnail.show(image: result.image,
                                 fileURL: result.url,
                                 isTemporary: result.isTemporary)
        }
        screenshots.onPermissionMissing = {
            let alert = NSAlert()
            alert.messageText = "Snipper needs Screen Recording access"
            alert.informativeText = "Turn it on in System Settings, then quit and reopen Snipper."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn,
                  let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
            NSWorkspace.shared.open(url)
        }
        recorder.onCapture = { [weak self] result in
            self?.thumbnail.show(image: result.poster,
                                 fileURL: result.url,
                                 isTemporary: false)
        }
        recorder.onStateChange = { [weak self] recording in
            self?.recordingStateChanged(recording)
        }
        thumbnail.onEdit = { [weak self] url, isTemporary in
            self?.openEditor(url: url, isTemporary: isTemporary)
        }
    }

    /// Files come from "Open With" and the notch; `snipper://` runs a command.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.isFileURL {
                openEditor(url: url, isTemporary: false)
                continue
            }
            switch url.host {
            case "capture": capture()
            case "record": toggleRecording()
            case "text": captureText()
            case "history": showHistory()
            default: break
            }
        }
    }

    @objc private func broadcastRecordingState() {
        RecordingBroadcast.post(startedAt: recorder.startedAt)
    }

    func applicationWillTerminate(_ notification: Notification) {
        RecordingBroadcast.post(startedAt: nil)
        // Don't orphan a live recording: stop it and salvage the movie.
        recorder.shutdown()
    }

    // MARK: - History

    @objc private func showHistory() {
        if let history {
            NSApp.activate(ignoringOtherApps: true)
            history.present()
            return
        }
        let controller = HistoryWindowController(
            store: HistoryStore(directory: screenshots.saveDirectory), retentionDays: retention.days,
            onOpen: { [weak self] in self?.openEditor(url: $0, isTemporary: false) },
            onCapture: { [weak self] in self?.capture() })
        history = controller
        host(controller) { [weak self] in self?.history = nil }
    }

    // MARK: - Markup editor

    private func openEditor(url: URL, isTemporary: Bool) {
        let opened: EditorWindowController? = url.pathExtension.lowercased() == "mov"
            ? TrimEditorWindowController(url: url)
            : AnnotationEditorWindowController(url: url, isTemporary: isTemporary)
        guard let controller = opened else {
            NSLog("Snipper: couldn't open the editor for \(url.lastPathComponent)")
            return
        }
        host(controller)
    }

    /// Show a window and keep it alive until it closes.
    private func host(_ controller: EditorWindowController, onClose: (() -> Void)? = nil) {
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            onClose?()
            self.editors.removeAll { $0 === controller }
            // Back to a menu-bar agent only once the last editor is gone.
            if self.editors.isEmpty { NSApp.setActivationPolicy(.accessory) }
        }
        // Become a regular (focusable) app while any editor is open. Multiple
        // editors are allowed — each is retained here until its own window closes.
        if editors.isEmpty { NSApp.setActivationPolicy(.regular) }
        editors.append(controller)
        NSApp.activate(ignoringOtherApps: true)
        controller.present()
    }

    // MARK: - Hotkey

    private func registerHotKey() {
        hotKey = HotKey(keyCode: keyCode, modifiers: modifiers) { [weak self] in
            self?.capture()
        }
        if hotKey == nil {
            NSLog("Snipper: failed to register ⇧⌥S (already claimed by another app?)")
        }
        recordHotKey = HotKey(keyCode: recordKeyCode, modifiers: modifiers) { [weak self] in
            self?.toggleRecording()
        }
        if recordHotKey == nil {
            NSLog("Snipper: failed to register ⇧⌥D (already claimed by another app?)")
        }
        textHotKey = HotKey(keyCode: textKeyCode, modifiers: modifiers) { [weak self] in
            self?.captureText()
        }
        if textHotKey == nil {
            NSLog("Snipper: failed to register ⇧⌥T (already claimed by another app?)")
        }
        historyHotKey = HotKey(keyCode: historyKeyCode, modifiers: modifiers) { [weak self] in
            self?.showHistory()
        }
        if historyHotKey == nil {
            NSLog("Snipper: failed to register ⇧⌥H (already claimed by another app?)")
        }
    }

    @objc private func capture() {
        // Run screencapture directly. The act of capturing is what registers
        // Snipper in the Screen Recording list and triggers the OS prompt — a
        // CGPreflight gate here just blocks before that can happen.
        screenshots.captureInteractive()
    }

    @objc private func toggleRecording() {
        recorder.toggle()
    }

    /// ⇧⌥T: drag over an error dialog, stack trace or log and get the *text* on
    /// the clipboard. Text pastes into an AI prompt far better than a picture of
    /// text does, and this skips the editor entirely — no file, no preview.
    @objc private func captureText() {
        screenshots.captureText { [weak self] result in
            switch result {
            case .copied(let lines):
                self?.flashStatus("text.viewfinder",
                                  lines == 1 ? "Text copied" : "\(lines) lines copied")
            case .noText:
                self?.flashStatus("text.viewfinder", "No text found")
            case .failed:
                self?.flashStatus("exclamationmark.triangle", "Couldn't read text")
            case .cancelled:
                break
            }
        }
    }

    @objc private func toggleAudio() {
        recorder.capturesAudio.toggle()
        UserDefaults.standard.set(recorder.capturesAudio, forKey: audioDefaultsKey)
        audioItem?.state = recorder.capturesAudio ? .on : .off
    }

    /// Flip the menu bar into (and out of) "recording" dress: red stop icon,
    /// menu item retitled — both so it's obvious a recording is live and how
    /// to end it.
    private func recordingStateChanged(_ recording: Bool) {
        isRecording = recording
        if recording {
            setIcon("stop.circle.fill")
            statusItem.button?.contentTintColor = .systemRed
            recordItem?.title = "Stop Recording"
            showRecordingTime()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.showRecordingTime() }
            RunLoop.main.add(timer, forMode: .common)
            recordingTimer = timer
        } else {
            recordingTimer?.invalidate()
            recordingTimer = nil
            statusItem.button?.title = ""
            setIcon("camera.viewfinder")
            statusItem.button?.contentTintColor = nil
            recordItem?.title = "Record Selection"
        }
        broadcastRecordingState()
    }

    private func showRecordingTime() {
        guard let start = recorder.startedAt else { return }
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        statusItem.button?.title = " " + Elapsed.string(Date().timeIntervalSince(start))
    }

    // MARK: - Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon("camera.viewfinder")

        let menu = NSMenu()

        // Version up top, disabled. Nowhere else in the UI says which build is
        // running, and it's the first thing a bug report needs.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let about = NSMenuItem(title: "Snipper \(version ?? "—")", action: nil, keyEquivalent: "")
        about.isEnabled = false
        menu.addItem(about)
        menu.addItem(.separator())

        let capture = NSMenuItem(title: "Capture Selection", action: #selector(capture), keyEquivalent: "s")
        capture.keyEquivalentModifierMask = [.shift, .option]
        capture.target = self
        menu.addItem(capture)

        let record = NSMenuItem(title: "Record Selection", action: #selector(toggleRecording), keyEquivalent: "d")
        record.keyEquivalentModifierMask = [.shift, .option]
        record.target = self
        recordItem = record
        menu.addItem(record)

        let text = NSMenuItem(title: "Copy Text from Selection", action: #selector(captureText), keyEquivalent: "t")
        text.keyEquivalentModifierMask = [.shift, .option]
        text.target = self
        menu.addItem(text)

        menu.addItem(.separator())
        let history = NSMenuItem(title: "History", action: #selector(showHistory), keyEquivalent: "h")
        history.keyEquivalentModifierMask = [.shift, .option]
        history.target = self
        menu.addItem(history)

        let reveal = NSMenuItem(title: "Open Save Folder", action: #selector(openFolder), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)

        menu.addItem(.separator())
        let audio = NSMenuItem(title: "Record System Audio", action: #selector(toggleAudio), keyEquivalent: "")
        audio.target = self
        audio.state = recorder.capturesAudio ? .on : .off
        audioItem = audio
        menu.addItem(audio)

        menu.addItem(.separator())
        menu.addItem(destinationItem("Copy and Save to History", .both))
        menu.addItem(destinationItem("Copy Only", .clipboardOnly))
        menu.addItem(destinationItem("Save to History Only", .folderOnly))
        refreshDestinationStates()

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        loginItem = login
        menu.addItem(login)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Snipper", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func destinationItem(_ title: String, _ value: ScreenshotService.Destination) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(setDestination(_:)), keyEquivalent: "")
        item.target = self
        item.tag = value.rawValue
        destinationItems.append((item, value))
        return item
    }

    @objc private func setDestination(_ sender: NSMenuItem) {
        guard let value = ScreenshotService.Destination(rawValue: sender.tag) else { return }
        screenshots.destination = value
        recorder.destination = value
        UserDefaults.standard.set(value.rawValue, forKey: defaultsKey)
        refreshDestinationStates()
    }

    private func refreshDestinationStates() {
        for (item, value) in destinationItems {
            item.state = (value == screenshots.destination) ? .on : .off
        }
    }

    private func restoreDestination() {
        let raw = UserDefaults.standard.integer(forKey: defaultsKey) // missing → 0 → .both
        if let value = ScreenshotService.Destination(rawValue: raw) {
            screenshots.destination = value
            recorder.destination = value
        }
        // Missing key → keep the service's default (audio on).
        if let audio = UserDefaults.standard.object(forKey: audioDefaultsKey) as? Bool {
            recorder.capturesAudio = audio
        }
    }

    @objc private func openFolder() {
        let dir = screenshots.saveDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Snipper: launch-at-login toggle failed: \(error)")
        }
        loginItem?.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - Status icon feedback

    private func setIcon(_ symbol: String) {
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Snipper")
    }

    /// Say what happened in the menu bar for a moment, then go back to normal.
    /// The ⇧⌥T text grab has no preview and no file, so this is the only signal
    /// that it worked.
    private func flashStatus(_ symbol: String, _ message: String) {
        setIcon(symbol)
        statusItem.button?.title = " \(message)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.statusItem.button?.title == " \(message)" else { return }
            self.statusItem.button?.title = ""
            self.setIcon(self.isRecording ? "stop.circle.fill" : "camera.viewfinder")
        }
    }
}
