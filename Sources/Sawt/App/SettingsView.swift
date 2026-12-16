import SwiftUI

/// The settings window: a standard macOS preferences window with one toolbar
/// button per tab. Each tab is a grouped form with a fixed size; the window
/// resizes to the selected tab.
enum SettingsWindow {
    static let width: CGFloat = 520

    static func make(onChange: @escaping () -> Void) -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(item(GeneralTab(onChange: onChange), "General", "gearshape"))
        tabs.addTabViewItem(item(TranscriptionTab(onChange: onChange), "Transcription", "waveform"))
        tabs.addTabViewItem(item(AboutTab(), "About", "info.circle"))
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    private static func item<V: View>(_ view: V, _ label: String, _ symbol: String) -> NSTabViewItem {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = .preferredContentSize
        host.title = label  // becomes the window title when the tab is selected
        let item = NSTabViewItem(viewController: host)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }
}

// MARK: - General

struct GeneralTab: View {
    var onChange: () -> Void
    @State private var apiKey = ""
    @State private var keySaved = false
    @State private var granted: [Permission: Bool] = [:]
    @State private var checking = false
    @State private var keyStatus: (text: String, color: Color)?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                HStack {
                    SecureField("API key", text: $apiKey, prompt: Text(keySaved ? "Saved in the Keychain" : "sk-…"))
                        .onSubmit(save)
                    Button(checking ? "Checking…" : "Save", action: save)
                        .disabled(checking || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("OpenAI")
            } footer: {
                Group {
                    if let keyStatus {
                        Text(keyStatus.text).foregroundStyle(keyStatus.color)
                    } else if !keySaved && Settings.shared.apiKey != nil {
                        Text("Using OPENAI_API_KEY from the environment.")
                    } else {
                        Text("Stored in your Keychain and sent only to OpenAI.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }

            Section {
                ForEach(Permission.allCases) { p in
                    LabeledContent {
                        if granted[p] == true {
                            Label("Granted", systemImage: "checkmark.circle.fill")
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.green)
                                .help("Granted")
                        } else {
                            Button("Grant…") { p.request() }
                        }
                    } label: {
                        Text(p.title)
                        Text(p.explanation)
                    }
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("After granting Accessibility, quit and reopen sawt.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Text("Hold the right Command key and speak. The text is typed where your cursor is. Release the key to finish.")
            } header: {
                Text("How to use")
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: SettingsWindow.width, height: 528)
        .onAppear {
            refresh()
            checkSavedKey()
        }
        .onReceive(timer) { _ in refresh() }
    }

    /// Checks a new key with OpenAI before saving it. A rejected key is not saved.
    private func save() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !checking else { return }
        checking = true
        keyStatus = nil
        Task { @MainActor in
            let result = await APIKeyCheck.check(key)
            checking = false
            if result == .rejected {
                keyStatus = ("Not saved: OpenAI rejected this key. Check that you copied the whole key.", .red)
                return
            }
            do {
                try Settings.setAPIKey(key)
                apiKey = ""
                keySaved = true
                if case .unknown(let reason) = result {
                    keyStatus = ("Saved, but the key could not be checked: \(reason)", .orange)
                } else {
                    keyStatus = ("Saved. OpenAI accepted the key.", .green)
                }
            } catch {
                Log.info("Could not save API key. \(error.localizedDescription)")
                keyStatus = ("Not saved. \(error.localizedDescription)", .red)
            }
            onChange()
        }
    }

    /// Shows whether the stored key works when the window opens.
    private func checkSavedKey() {
        do {
            keySaved = !(try Settings.readKeychain() ?? "").isEmpty
        } catch {
            keyStatus = (error.localizedDescription, .red)
            return
        }
        guard keyStatus == nil, let key = Settings.shared.apiKey else { return }
        Task { @MainActor in
            if await APIKeyCheck.check(key) == .rejected {
                keyStatus = ("OpenAI rejects the saved key. Paste a valid key and save it.", .red)
            }
        }
    }

    private func refresh() {
        granted = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, $0.isGranted) })
    }
}

// MARK: - Transcription

struct TranscriptionTab: View {
    var onChange: () -> Void
    @State private var microphone = Settings.shared.microphoneUID ?? ""
    @State private var contextEnabled = Settings.shared.contextEnabled
    @State private var delay = Settings.shared.delay
    @State private var languages = Settings.shared.languagesText
    @State private var noise = Settings.shared.noiseReduction
    @State private var debugLog = Settings.shared.debugLog
    private let devices = AudioRecorder.inputDevices()

    var body: some View {
        Form {
            Section("Microphone") {
                Picker("Input", selection: $microphone) {
                    Text("System default").tag("")
                    ForEach(devices, id: \.uid) { Text($0.name).tag($0.uid) }
                }
                .onChange(of: microphone) { _, v in Settings.shared.microphoneUID = v.isEmpty ? nil : v }

                Picker("Noise reduction", selection: $noise) {
                    Text("Off").tag("off")
                    Text("Headset").tag("near_field")
                    Text("Laptop or room microphone").tag("far_field")
                }
                .onChange(of: noise) { _, v in Settings.shared.noiseReduction = v; onChange() }
            }

            Section {
                Toggle("Use screen text as context", isOn: $contextEnabled)
                    .onChange(of: contextEnabled) { _, v in Settings.shared.contextEnabled = v }
            } header: {
                Text("Screen context")
            } footer: {
                Text("The name of the app you dictate into and the text visible in its window are sent to OpenAI with your audio, so names and terms are spelled correctly. The screenshot itself stays on this Mac.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Accuracy", selection: $delay) {
                    Text("Lowest").tag("minimal")
                    Text("Low").tag("low")
                    Text("Medium").tag("medium")
                    Text("High (recommended)").tag("high")
                    Text("Highest").tag("xhigh")
                }
                .onChange(of: delay) { _, v in Settings.shared.delay = v }

                TextField("Languages", text: $languages, prompt: Text("Any"))
                    .onChange(of: languages) { _, v in Settings.shared.languagesText = v }
            } header: {
                Text("Recognition")
            } footer: {
                Text("Higher accuracy waits a little longer before typing what you said. Languages: codes such as en, de; empty means any language.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Debug log", isOn: $debugLog)
                    .onChange(of: debugLog) { _, v in Settings.shared.debugLog = v }
            } header: {
                Text("Troubleshooting")
            } footer: {
                Text(debugLog ? "Timings and transcripts are written to \(Log.fileURL.path)."
                              : "Writes timings and transcripts to a log file. Off by default.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: SettingsWindow.width, height: 556)
    }
}

// MARK: - About

struct AboutTab: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development build"
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("sawt").font(.title).bold()
            Text("Version \(version)").foregroundStyle(.secondary)
            Text("Live dictation that reads your screen to spell names right.\nsawt (صوت) is Arabic for \"voice\".")
                .multilineTextAlignment(.center)
                .padding(.top, 4)
            Link("github.com/angelol/sawt", destination: URL(string: "https://github.com/angelol/sawt")!)
                .padding(.top, 4)
            Text("Copyright 2026 Angelo Laub. Apache License 2.0.\nTranscription by OpenAI gpt-live-transcribe.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
        }
        .padding(24)
        .frame(width: SettingsWindow.width, height: 360)
    }
}
