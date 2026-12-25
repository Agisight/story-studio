import AppKit
import UniformTypeIdentifiers
import StoryEngine
import SwiftUI

/// The tabs of Settings; other windows can choose the one that opens.
enum SettingsTab: String {
    case pictures, animation, sounds, voice, models

    static let key = "settings.tab"
}

/// Settings (⌘,): which generators draw the pictures and bring them to life, sounds, voice editing.
struct AnimationSettingsView: View {
    @Environment(StudioModel.self) private var model
    @AppStorage(SettingsTab.key) private var tab = SettingsTab.pictures
    @State private var showsMLXSetup = false
    @State private var showsWanSetup = false

    static let geminiModels = ["veo-3.1-lite-generate-preview", "veo-3.1-generate-preview"]

    var body: some View {
        let animation = model.animation

        TabView(selection: $tab) {
            picturesForm(animation)
                .tabItem { Label("Pictures", systemImage: "paintbrush") }
                .tag(SettingsTab.pictures)
            animationForm(animation)
                .tabItem { Label("Animation", systemImage: "wand.and.stars") }
                .tag(SettingsTab.animation)
            SoundSettingsForm(sounds: model.soundPreferences, generator: model.soundGenerator)
                .tabItem { Label("Sounds", systemImage: "speaker.wave.2") }
                .tag(SettingsTab.sounds)
            VoiceSettingsForm(voice: model.voice, animation: animation)
                .tabItem { Label("Voice", systemImage: "mic") }
                .tag(SettingsTab.voice)
            ModelsView()
                .tabItem { Label("Models", systemImage: "externaldrive") }
                .tag(SettingsTab.models)
        }
        .frame(width: 640, height: 640)
        .sheet(isPresented: $showsMLXSetup) {
            MLXSetupView()
        }
        .sheet(isPresented: $showsWanSetup) {
            WanSetupView()
        }
    }

    private func picturesForm(_ animation: AnimationPreferences) -> some View {
        @Bindable var animation = animation
        return Form {
            Picker("Generator", selection: $animation.pictureKind) {
                ForEach(PictureGeneratorKind.allCases) { Text($0.title).tag($0) }
            }
            TextField("Style for the whole story", text: $animation.styleHint,
                      prompt: Text("watercolor, soft morning light"))
            if animation.pictureKind != .imagePlayground {
                Stepper("Variants per scene: \(animation.variantCount)", value: $animation.variantCount, in: 1...4)
            }

            switch animation.pictureKind {
            case .imagePlayground:
                Section("Image Playground") {
                    Picker("Style", selection: $animation.playgroundStyle) {
                        ForEach(PlaygroundStyle.available) { Text($0.title).tag($0) }
                    }
                    Text("Apple's Image Playground window opens filled in with the scene, the story's hero and style. Look at the picture, change it there in words if you like, and press Done: it becomes a new variant of the scene. Draw Missing Pictures and “draw the whole story” by voice open the window scene after scene. Text in other languages is translated to English on this Mac first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .coreML:
                Section("Stable Diffusion (Core ML)") {
                    TextField("StableDiffusionSample", text: $animation.sdExecutable)
                    TextField("Model folder", text: $animation.sdResources)
                    Toggle("SDXL model", isOn: $animation.sdIsXL)
                    Stepper("Steps: \(animation.sdSteps)", value: $animation.sdSteps, in: 10...50, step: 5)
                    Picker("Runs on", selection: $animation.sdComputeUnits) {
                        Text("GPU").tag("cpuAndGPU")
                        Text("Neural Engine").tag("cpuAndNeuralEngine")
                        Text("All").tag("all")
                    }
                    Text("Fully on this Mac, any style, English prompts. The model loads once per scene and draws all variants in that run.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private func chooseLoRA(_ animation: AnimationPreferences) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "safetensors") ?? .data]
        panel.message = "Choose a Wan2.2 TI2V-5B LoRA (.safetensors)"
        if panel.runModal() == .OK, let url = panel.url { animation.wanLoRAPath = url.path }
    }

    private func animationForm(_ animation: AnimationPreferences) -> some View {
        @Bindable var animation = animation
        return Form {
            Section("Model") {
                ModelCatalogView { variant in
                    model.wanSetup.variant = variant
                    showsWanSetup = true
                }
            }

            HStack {
                Slider(value: $animation.clipDuration, in: 2...10, step: 1) {
                    Text("Clip length")
                }
                Text("\(Int(animation.clipDuration)) s").monospacedDigit()
            }

            switch animation.kind {
            case .wan:
                Section(VideoModelOption.title(of: animation.wanVariant)) {
                    HStack {
                        if animation.isWanInstalled {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Label("Not installed", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                        }
                        Spacer()
                        Button(animation.isWanInstalled ? "Reinstall…" : "Install…") {
                            model.wanSetup.variant = animation.wanVariant
                            showsWanSetup = true
                        }
                    }
                    Picker("Size (long side)", selection: $animation.wanLongSide) {
                        Text("480 px · draft").tag(480)
                        Text("640 px").tag(640)
                        Text("832 px").tag(832)
                        Text("1280 px · 720p, slow").tag(1280)
                    }
                    Picker("Quality", selection: $animation.wanSteps) {
                        Text("Draft · 15 steps").tag(15)
                        Text("Good · 25 steps").tag(25)
                        Text("Best · 40 steps").tag(40)
                    }
                    Text("Start frame only. Fewer steps and a smaller size are faster; on a 16 GB Mac start with 640–832 px and Good.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Fine-tune (LoRA)") {
                    HStack {
                        TextField("LoRA file", text: $animation.wanLoRAPath, prompt: Text("None"))
                        Button("Choose…") { chooseLoRA(animation) }
                        if !animation.wanLoRAPath.isEmpty {
                            Button("Clear") { animation.wanLoRAPath = "" }
                        }
                    }
                    if !animation.wanLoRAPath.isEmpty {
                        HStack {
                            Slider(value: $animation.wanLoRAStrength, in: 0...1.5, step: 0.05) { Text("Strength") }
                            Text(String(format: "%.2f", animation.wanLoRAStrength)).monospacedDigit()
                        }
                    }
                    Text("""
                        A LoRA made for Wan2.2 TI2V-5B (a style, a character, your own training) is merged into \
                        the model when it loads. The layers it changes are kept in bfloat16, so a large LoRA \
                        needs more memory. There is no 4-step "Lightning" LoRA for the 5B model yet.
                        """)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .mlxVideo:
                Section("mlx-video") {
                    HStack {
                        if animation.mlxCommand != nil {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Label("Not installed", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                        }
                        Spacer()
                        Button(animation.mlxCommand == nil ? "Install…" : "Reinstall…") { showsMLXSetup = true }
                    }
                    TextField("Script", text: $animation.mlxExecutable,
                              prompt: Text("Set by Install, or your own mlx_video.ltx_2.generate"))
                    TextField("Model repo", text: $animation.modelRepo, prompt: Text("Tool default"))
                    Picker("Size (long side)", selection: $animation.longSide) {
                        ForEach([512, 640, 768, 1024], id: \.self) { Text("\($0) px").tag($0) }
                    }
                    TextField("Extra arguments", text: $animation.extraArguments, prompt: Text("--pipeline dev"))
                    Text("Runs fully on this Mac. Start frame is the picture; with “End on next picture” the clip finishes on the next scene. LTX needs a lot of memory: on 16 GB use 512–768 px and close other apps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .grok:
                Section("xAI") {
                    SecureField("API key", text: $animation.grokAPIKey, prompt: Text("xai-…"))
                    TextField("Model", text: $animation.grokModel)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("How to get a key").font(.caption.bold())
                        Text("1. Sign in at console.x.ai with the same account as Grok. xAI calls your API account a “team”; it is made for you.")
                        Text("2. Billing: add credits or a card. API use is paid per clip, separately from SuperGrok or X Premium, whose Imagine limits work only in the Grok app.")
                        Text("3. API Keys → Create API key, allow the video endpoints (or all), copy it here.")
                        Text("The picture is uploaded to xAI. Start frame only. The key is kept in the Keychain.")
                            .foregroundStyle(.secondary)
                        HStack {
                            Link("Open console.x.ai", destination: URL(string: "https://console.x.ai")!)
                        }
                    }
                    .font(.caption)
                }
                .onAppear { animation.loadKeys() }
            case .gemini:
                Section("Google Gemini") {
                    SecureField("API key", text: $animation.geminiAPIKey, prompt: Text("AIza…"))
                    Picker("Model", selection: $animation.geminiModel) {
                        Text("Veo 3.1 Lite · ~$0.05 per second").tag("veo-3.1-lite-generate-preview")
                        Text("Veo 3.1 · best, ~$0.40 per second").tag("veo-3.1-generate-preview")
                        if !Self.geminiModels.contains(animation.geminiModel) {
                            Text(animation.geminiModel).tag(animation.geminiModel)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("How to get a key").font(.caption.bold())
                        Text("1. Open Google AI Studio and press Create API key.")
                        Text("2. Turn on billing for that project: Veo has no free tier. A Gemini app subscription (Google AI Pro) doesn't cover the API.")
                        Text("3. Paste the key here. Clips are 4, 6 or 8 s, 720p, with sound; the picture is the start frame, and “End on next picture” works too.")
                        Text("The picture is uploaded to Google. The key is kept in the Keychain.")
                            .foregroundStyle(.secondary)
                        HStack {
                            Link("Get API key", destination: URL(string: "https://aistudio.google.com/apikey")!)
                            Link("Veo pricing", destination: URL(string: "https://ai.google.dev/gemini-api/docs/pricing")!)
                        }
                    }
                    .font(.caption)
                }
                .onAppear { animation.loadKeys() }
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

/// Settings → Sounds: where the scene sounds and the story music are searched.
private struct SoundSettingsForm: View {
    @Bindable var sounds: SoundPreferences
    let generator: SoundGenerator

    var body: some View {
        Form {
            Section("Freesound") {
                Toggle("Search Freesound", isOn: $sounds.useFreesound)
                SecureField("API key", text: $sounds.freesoundAPIKey, prompt: Text("Client secret / API key"))
                    .disabled(!sounds.useFreesound)
                VStack(alignment: .leading, spacing: 4) {
                    Text("How to get a key (free)").font(.caption.bold())
                    Text("1. Sign up at freesound.org.")
                    Text("2. Open “Apply for API key”, fill in a name (Story Studio) and a short description, accept the terms.")
                    Text("3. Copy the “Client secret / API key” from the table here. The key is kept in the Keychain.")
                    Text("Freesound has over 600,000 sound effects, recorded by people. The app shows only CC0 and CC BY sounds, downloads the MP3 preview (good enough for a video) and allows up to 60 searches a minute.")
                        .foregroundStyle(.secondary)
                    Link("Apply for API key", destination: URL(string: "https://freesound.org/apiv2/apply/")!)
                }
                .font(.caption)
            }
            .onAppear { sounds.loadKey() }

            Section("Openverse") {
                Toggle("Search Openverse", isOn: $sounds.useOpenverse)
                Text("Openly licensed audio gathered by WordPress from Jamendo (music), Wikimedia Commons, Freesound and others. No key needed, but only a few searches an hour; results are remembered, so going back to a word costs nothing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("openverse.org", destination: URL(string: "https://openverse.org/")!)
                    .font(.caption)
            }

            Section("Made on this Mac") {
                ForEach(SoundKind.allCases) { kind in
                    HStack {
                        let name = "\(GeneratedSound.modelName) \(kind == .music ? "Music" : "SFX")"
                        if generator.isDownloaded(kind) {
                            Label("\(name) is on this Mac", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Spacer()
                            Button("Remove", role: .destructive) { Task { await generator.removeModel(kind) } }
                                .disabled(generator.isBusy)
                        } else {
                            Label("\(name): not downloaded yet (3.5 GB)", systemImage: "arrow.down.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Text("“Make this sound” and “Make this music” in the sounds popover turn a few English words (“rain on a tin roof”, “calm piano lullaby”) into a new effect or music with Stable Audio 3 Small by Stability AI, through MLX. Each model downloads once from Hugging Face and then needs no internet. Long sounds and music repeat to the end.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("Stability AI Community License", destination: URL(string: "https://stability.ai/community-license-agreement")!)
                    .font(.caption)
            }

            Section("Music from Lyria (paid)") {
                Toggle("Offer Lyria in the Music tab", isOn: $sounds.useLyria)
                Picker("Track", selection: $sounds.lyriaModel) {
                    ForEach(LyriaMusic.Model.allCases) { Text("\($0.title) · \($0.priceText)").tag($0) }
                }
                .disabled(!sounds.useLyria)
                Text("Google’s Lyria makes music in the cloud with the Gemini API key from Settings → Animation. Google charges per track (no free tier), and the app asks before every track. The words you type go to Google; the music has an inaudible SynthID watermark. It needs an API key with billing turned on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("Lyria in the Gemini API", destination: URL(string: "https://ai.google.dev/gemini-api/docs/music-generation")!)
                    .font(.caption)
            }

            Section("Licences") {
                Text("Only sounds anyone may put in a video: CC0 and Public Domain (no credit needed) and CC BY (credit the author). NonCommercial, NoDerivatives, ShareAlike and Sampling+ sounds are never shown. Export writes <title>_credits.txt with every sound’s author, link and licence: put it in the video description.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}
