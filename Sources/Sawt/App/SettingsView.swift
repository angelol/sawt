import SwiftUI

/// Settings window (R7) with the permission status (R8) on the first tab.
struct SettingsView: View {
    var onChange: () -> Void
    @State private var tab: Int

    init(initialTab: Int = 0, onChange: @escaping () -> Void) {
        self.onChange = onChange
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $tab) {
            SetupTab(onChange: onChange).tabItem { Text("Setup") }.tag(0)
            TranscriptionTab(onChange: onChange).tabItem { Text("Transcription") }.tag(1)
        }
        .padding(20)
        // A grouped Form scrolls and has no height of its own; without a fixed
        // height the window collapses to the tab bar.
        .frame(width: 560, height: 640)
    }
}

private struct SetupTab: View {
    var onChange: () -> Void
    @State private var apiKey = ""
    @State private var keySaved = Settings.shared.hasKeychainKey
    @State private var granted: [Permission: Bool] = [:]
    @State private var checking = false
    @State private var keyStatus: (text: String, color: Color)?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("OpenAI API key") {
                HStack {
                    SecureField(keySaved ? "Saved in the Keychain" : "sk-...", text: $apiKey)
                        .onSubmit(save)
                    Button(checking ? "Checking…" : "Save", action: save)
                        .disabled(checking || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let keyStatus {
                    Text(keyStatus.text).font(.caption).foregroundStyle(keyStatus.color)
                } else if !keySaved && Settings.shared.apiKey != nil {
                    Text("Using OPENAI_API_KEY from the environment.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Permissions") {
                ForEach(Permission.allCases) { p in
                    HStack(alignment: .top) {
                        Image(systemName: granted[p] == true ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .foregroundStyle(granted[p] == true ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.title).bold()
                            Text(p.explanation).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if granted[p] != true { Button("Grant…") { p.request() } }
                    }
                }
                Text("After granting Accessibility, quit and reopen sawt.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Text("Hold the right Command key and speak. The text is typed where your cursor is. Release to finish.")
                    .font(.caption)
                Text("When screen context is on, the text visible in the window you dictate into is sent to OpenAI with your audio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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
            switch result {
            case .valid:
                Settings.shared.setAPIKey(key)
                apiKey = ""
                keyStatus = ("Saved. OpenAI accepted the key.", .green)
            case .rejected:
                keyStatus = ("Not saved: OpenAI rejected this key. Check that you copied the whole key.", .red)
            case .unknown(let reason):
                Settings.shared.setAPIKey(key)
                apiKey = ""
                keyStatus = ("Saved, but the key could not be checked: \(reason)", .orange)
            }
            keySaved = Settings.shared.hasKeychainKey
            onChange()
        }
    }

    /// Shows whether the stored key works when the window opens.
    private func checkSavedKey() {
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

private struct TranscriptionTab: View {
    var onChange: () -> Void
    @State private var microphone = Settings.shared.microphoneUID ?? ""
    @State private var contextEnabled = Settings.shared.contextEnabled
    @State private var accurateOCR = Settings.shared.accurateOCR
    @State private var delay = Settings.shared.delay
    @State private var languages = Settings.shared.languagesText
    @State private var noise = Settings.shared.noiseReduction
    @State private var debugLog = Settings.shared.debugLog
    private let devices = AudioRecorder.inputDevices()

    var body: some View {
        Form {
            Picker("Microphone", selection: $microphone) {
                Text("System default").tag("")
                ForEach(devices, id: \.uid) { Text($0.name).tag($0.uid) }
            }
            .onChange(of: microphone) { _, v in Settings.shared.microphoneUID = v.isEmpty ? nil : v }

            Picker("Noise reduction", selection: $noise) {
                Text("Off").tag("off")
                Text("Headset (near field)").tag("near_field")
                Text("Laptop or room microphone (far field)").tag("far_field")
            }
            .onChange(of: noise) { _, v in Settings.shared.noiseReduction = v; onChange() }

            Toggle("Use screen text as context", isOn: $contextEnabled)
                .onChange(of: contextEnabled) { _, v in Settings.shared.contextEnabled = v }
            Toggle("Accurate text recognition (recommended)", isOn: $accurateOCR)
                .onChange(of: accurateOCR) { _, v in Settings.shared.accurateOCR = v }
                .disabled(!contextEnabled)

            Picker("Latency", selection: $delay) {
                Text("Minimal").tag("minimal")
                Text("Low").tag("low")
                Text("Medium").tag("medium")
                Text("High (most accurate)").tag("high")
                Text("Extra high").tag("xhigh")
            }
            .onChange(of: delay) { _, v in Settings.shared.delay = v }

            TextField("Languages", text: $languages, prompt: Text("e.g. en, de (empty: any)"))
                .onSubmit { Settings.shared.languagesText = languages }
                .onChange(of: languages) { _, v in Settings.shared.languagesText = v }

            Toggle("Debug log (timings and transcripts)", isOn: $debugLog)
                .onChange(of: debugLog) { _, v in Settings.shared.debugLog = v }
            if debugLog {
                Text(Log.fileURL.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }
}
