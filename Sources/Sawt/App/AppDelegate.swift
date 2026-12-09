import Cocoa
import SwiftUI

/// Menu bar app without a Dock icon (LSUIElement).
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = DictationController()
    private var statusItem: NSStatusItem!
    private var statusLine: NSMenuItem!
    private var settingsWindow: NSWindow?
    private var tapOK = true
    private var phase: DictationController.Phase = .idle
    /// The last problem, shown in the menu bar until the next dictation starts.
    private var lastMessage: Notifier.Message?

    /// A menu bar app shows no menu bar, but text fields get Cmd+V, Cmd+C, Cmd+X,
    /// Cmd+A and Cmd+Z only through the key equivalents of a main menu. This
    /// invisible Edit menu provides them.
    static func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        let main = NSMenu()
        main.addItem(NSMenuItem(title: "sawt", action: nil, keyEquivalent: ""))
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.installEditMenu()
        Settings.shared.migrateKeychain()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit sawt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        controller.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            if phase == .recording { self.lastMessage = nil }
            self.phase = phase
            self.update()
        }
        Notifier.onPost = { [weak self] message in
            guard let self else { return }
            self.lastMessage = message
            self.update()
            if message.openSettings { self.showSettings() }
        }
        Notifier.requestPermission()

        tapOK = controller.start()
        update()
        checkAPIKeyAtLaunch()

        // R8.2: explain the permissions on first run, or whenever something is missing.
        if !Settings.shared.onboardingShown || !tapOK || Settings.shared.apiKey == nil
            || !Permission.microphone.isGranted {
            Settings.shared.onboardingShown = true
            showSettings()
        }
    }

    /// A stored key that OpenAI rejects is reported right away, not at the first dictation.
    private func checkAPIKeyAtLaunch() {
        guard let key = Settings.shared.apiKey else { return }
        Task { @MainActor in
            if await APIKeyCheck.check(key) == .rejected {
                Notifier.post("sawt: OpenAI rejects the API key", "Paste a valid key in sawt's settings.", openSettings: true)
            }
        }
    }

    private func update() {
        let (symbol, text): (String, String)
        switch phase {
        case .idle:
            if let m = lastMessage { (symbol, text) = ("exclamationmark.triangle", "\(m.title): \(m.body)") }
            else if !tapOK { (symbol, text) = ("mic.slash", "Needs the Accessibility permission") }
            else if Settings.shared.apiKey == nil { (symbol, text) = ("mic.slash", "Needs an OpenAI API key") }
            else { (symbol, text) = ("mic", "Hold right Command to dictate") }
        case .recording: (symbol, text) = ("mic.fill", "Recording…")
        case .finishing: (symbol, text) = ("ellipsis.circle", "Finishing…")
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)
        image?.isTemplate = phase != .recording
        if phase == .recording {
            statusItem.button?.image = image?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))
        } else {
            statusItem.button?.image = image
        }
        statusLine.title = text.count > 90 ? String(text.prefix(90)) + "…" : text
        statusLine.toolTip = text
        statusItem.button?.toolTip = text
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(onChange: { [weak self] in
                self?.controller.settingsChanged()
                self?.lastMessage = nil
                self?.update()
            })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "sawt"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
