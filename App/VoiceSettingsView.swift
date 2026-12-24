import StoryEngine
import SwiftUI

/// Settings → Voice: who edits, which language is spoken, and the live conversation.
struct VoiceSettingsForm: View {
    let voice: VoiceControl
    @Bindable var animation: AnimationPreferences

    var body: some View {
        @Bindable var preferences = voice.preferences

        Form {
            Section("Agent") {
                Picker("Who edits", selection: $preferences.agent) {
                    ForEach(VoiceAgentKind.allCases) { Text($0.title).tag($0) }
                }
                switch preferences.agent {
                case .gemma: gemma
                case .chatGPT: ChatGPTSettings(account: voice.chatGPT, model: $preferences.chatGPTModel)
                case .openAI:
                    openAIKey
                    TextField("Model", text: $preferences.openAIModel, prompt: Text(OpenAIAgent.defaultModel))
                    note("\(OpenAIAgent.defaultModel) costs $0.10 for a million tokens read and $0.50 written: an edit is far below a cent.")
                case .gemini:
                    geminiKey
                    Picker("Model", selection: $preferences.geminiModel) {
                        ForEach(GeminiAgent.models, id: \.id) { Text($0.title).tag($0.id) }
                    }
                }
                note("A cloud agent gets your words, the scene texts, and the names of emoji and sounds. Pictures and your voice stay on this Mac; speech is recognized here too (macOS 26).")
            }

            Section("Live conversation") {
                Toggle("Offer a live conversation", isOn: $preferences.isLiveOffered)
                note("Adds a Live button next to the microphone: talk freely, and the agent answers aloud and edits while you talk. Your voice goes to the provider, and every minute is paid with your API key. A minute of silence ends the conversation.")
                if preferences.isLiveOffered {
                    Picker("Provider", selection: $preferences.liveProvider) {
                        ForEach(LiveProvider.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Model", selection: $preferences.liveModel) {
                        ForEach(preferences.liveProvider.models, id: \.self) { Text($0).tag($0) }
                    }
                    note("Price: \(LiveProvider.price(of: preferences.liveModel)).")
                    switch preferences.liveProvider {
                    case .openAI: if preferences.agent != .openAI { openAIKey }
                    case .gemini: if preferences.agent != .gemini { geminiKey }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .onAppear {
            preferences.loadKey()
            animation.loadKeys()
        }
    }

    @ViewBuilder private var gemma: some View {
        if StoryWriter.isDownloaded {
            Label("\(StoryWriter.modelName) is on this Mac", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Label("Downloads once with the first request, about 4 GB", systemImage: "arrow.down.circle")
        }
        note("Free, works without the internet, nothing leaves the Mac. It understands simple requests; for longer ones a cloud agent is better.")
    }

    private var openAIKey: some View {
        @Bindable var preferences = voice.preferences
        return VStack(alignment: .leading, spacing: 4) {
            SecureField("OpenAI API key", text: $preferences.openAIAPIKey, prompt: Text("sk-…"))
            Link("Get an API key", destination: URL(string: "https://platform.openai.com/api-keys")!).font(.caption)
        }
    }

    private var geminiKey: some View {
        VStack(alignment: .leading, spacing: 4) {
            SecureField("Gemini API key", text: $animation.geminiAPIKey, prompt: Text("AIza…"))
            Text("The same key as for Veo. A Gemini subscription doesn't cover other apps.").font(.caption).foregroundStyle(.secondary)
            Link("Get an API key", destination: URL(string: "https://aistudio.google.com/apikey")!).font(.caption)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}

private struct ChatGPTSettings: View {
    let account: ChatGPTAccount
    @Binding var model: String

    var body: some View {
        if account.isSignedIn {
            HStack {
                Label(account.name.map { "Signed in as \($0)" } ?? "Signed in", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Button("Sign Out") { account.signOut() }
            }
            if !account.models.isEmpty {
                Picker("Model", selection: Binding(
                    get: { account.models.contains { $0.id == model } ? model : account.models[0].id },
                    set: { model = $0 }
                )) {
                    ForEach(account.models) { Text($0.title).tag($0.id) }
                }
            }
            Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                .task { await account.load() }
        } else {
            HStack {
                Button("Continue with ChatGPT") { account.signIn() }
                    .disabled(account.isSigningIn)
                if account.isSigningIn {
                    ProgressView().controlSize(.small)
                    Text("Finish in the browser").foregroundStyle(.secondary)
                    Button("Cancel") { account.cancelSignIn() }
                }
            }
            Text("Edits then use your ChatGPT plan's limits instead of an API key.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let message = account.errorMessage {
            Label(message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
        }
    }
}
