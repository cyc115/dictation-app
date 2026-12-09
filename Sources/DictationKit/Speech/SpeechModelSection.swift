import SwiftUI

/// Settings › Speech model: the setup (mode), its on-device model and which one Offline hears you
/// with, or the cloud API key. A slow cloud model's backup is always on (`CloudEngine.use`).
struct SpeechModelSection: View {
    @ObservedObject var settings: AppSettings
    @State private var askForKey = false
    @State private var keyDraft = ""

    var body: some View {
        Section {
            SettingRow("Model", (settings.fallbackStatus.map { "⚠︎ " + $0 + ".\n" } ?? "") + settings.setup.summary
                       + (settings.setupsError.map { "\n⚠︎ " + $0 } ?? "")) {
                Picker("Model", selection: Binding(
                    get: { settings.setup },
                    set: { setup in
                        settings.setup = setup
                        if setup.usesCloud && !settings.hasOpenRouterKey { keyDraft = ""; askForKey = true }
                        // First use: downloads the model now, rather than at the first dictation.
                        // (Only for the mode dictations will use: without internet that may be Offline.)
                        if let id = setup.localModelID, settings.effectiveSetup.id == setup.id, settings.networkAvailable {
                            settings.localModel(id).prepare(); settings.routeModel(id)?.prepare()
                        }
                    })) {
                    ForEach(settings.setups) { Text($0.title).tag($0) }
                }
            }
            .accessibilityIdentifier("speech.model")  // the row, its description and any problem in setups.json
            if let id = settings.setup.localModelID {
                if id == DictationSetup.onDevice.localModelID {
                    SettingRow("On-device speech", OnDeviceSpeech.detail) {
                        Picker("On-device speech", selection: $settings.onDeviceSpeech) {
                            ForEach(OnDeviceSpeech.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                LocalModelRow(model: settings.localModel(id))
                if let route = settings.routeModel(id) {  // Auto route: Qwen, for what Nano hears as Chinese
                    LocalModelRow(model: route, title: "On-device model for Chinese")
                }
            }
            if settings.setup.usesCloud {
                SettingRow("Cloud API key", settings.hasOpenRouterKey
                           ? "Saved on this Mac, readable only by your user account."
                           : "Required for cloud models.") {
                    Button(settings.hasOpenRouterKey ? "Change…" : "Add Key…") { keyDraft = ""; askForKey = true }
                }
            }
        } header: {
            Label("Speech model", systemImage: "waveform.badge.mic")
        }
        .sheet(isPresented: $askForKey) {
            APIKeySheet(key: $keyDraft,
                        onSave: { settings.setOpenRouterKey(keyDraft); askForKey = false },
                        onCancel: {
                            askForKey = false
                            // No key, no cloud model: fall back so dictation keeps working.
                            if !settings.hasOpenRouterKey { settings.setup = .onDevice }
                        })
        }
    }
}

/// The on-device speech model: downloaded or not, with progress while it downloads.
private struct LocalModelRow: View {
    @ObservedObject var model: LocalSpeechModel
    var title = "On-device model"

    private var detail: String {
        let (download, memory) = CohereNano.isNano(model.repo) ? (CohereNano.downloadSize, CohereNano.memorySize) : ("2.5 GB", "2.6 GB")
        switch model.state {
        case .notDownloaded: return "The speech model, \(download) from Hugging Face. Downloads now, or the first time you dictate."
        case .downloading(let fraction): return "Downloading the speech model from Hugging Face… \(Int(fraction * 100))%"
        case .failed(let message): return "Download or loading failed: \(message)"
        case .onDisk, .loading, .ready:
            return "Downloaded. Stays in memory (\(memory)) on power; on battery, until 30 minutes after you last dictate."
        }
    }

    var body: some View {
        SettingRow(title, detail) {
            switch model.state {
            case .notDownloaded:
                Button("Download") { model.prepare() }
            case .failed:
                Button("Try Again") { model.prepare() }
            case .downloading(let fraction):
                ProgressView(value: fraction).frame(width: 120)
            case .loading:
                ProgressView().controlSize(.small)
            case .onDisk:
                Text("Downloaded").foregroundStyle(.secondary)
            case .ready:
                Text("Ready").foregroundStyle(.secondary)
            }
        }
    }
}

/// Asks for the OpenRouter API key when a cloud model is chosen.
private struct APIKeySheet: View {
    @Binding var key: String
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cloud API key").font(.headline)
            Text("Cloud models need an API key. It's saved on this Mac, readable only by your user account, and shared by every cloud setup.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Paste your API key", text: $key)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("apikey.field")
                .onSubmit { if !key.isEmpty { onSave() } }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save", action: onSave)
                    .keyboardShortcut(.defaultAction)
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
