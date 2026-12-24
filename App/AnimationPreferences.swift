import Foundation
import Observation
import Security
import StoryEngine

enum AnimatorKind: String, CaseIterable, Identifiable {
    case wan
    case mlxVideo
    case grok
    case gemini

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wan: "On this Mac, light (Wan2.2 5B)"
        case .mlxVideo: "On this Mac, heavy (LTX-2 19B)"
        case .grok: "Grok Imagine (xAI cloud)"
        case .gemini: "Veo 3.1 (Google Gemini cloud)"
        }
    }
}

enum PictureGeneratorKind: String, CaseIterable, Identifiable {
    case imagePlayground
    case coreML

    var id: String { rawValue }

    var title: String {
        switch self {
        case .imagePlayground: "Image Playground (Apple Intelligence)"
        case .coreML: "Stable Diffusion on Core ML (this Mac)"
        }
    }
}

/// Which generators to use and how; stored in UserDefaults, the API key in the Keychain.
@MainActor
@Observable
final class AnimationPreferences {
    private let defaults = UserDefaults.standard

    var kind: AnimatorKind { didSet { defaults.set(kind.rawValue, forKey: "animation.kind") } }
    var mlxExecutable: String { didSet { defaults.set(mlxExecutable, forKey: "animation.mlxExecutable") } }
    var modelRepo: String { didSet { defaults.set(modelRepo, forKey: "animation.modelRepo") } }
    var longSide: Int { didSet { defaults.set(longSide, forKey: "animation.longSide") } }
    var extraArguments: String { didSet { defaults.set(extraArguments, forKey: "animation.extraArguments") } }
    var clipDuration: Double { didSet { defaults.set(clipDuration, forKey: "animation.clipDuration") } }
    var grokModel: String { didSet { defaults.set(grokModel, forKey: "animation.grokModel") } }
    /// Read from the Keychain only when a cloud generator is used: the app is signed ad hoc, so every new
    /// build is a "different app" to the Keychain and macOS asks for the password on each read.
    @ObservationIgnored private var keysLoaded = false
    var grokAPIKey = "" { didSet { if keysLoaded { Keychain.set(grokAPIKey, account: "xai-api-key") } } }
    var geminiModel: String { didSet { defaults.set(geminiModel, forKey: "animation.geminiModel") } }
    var geminiAPIKey = "" { didSet { if keysLoaded { Keychain.set(geminiAPIKey, account: "gemini-api-key") } } }

    /// Call before showing or using the keys.
    func loadKeys() {
        guard !keysLoaded else { return }
        grokAPIKey = Keychain.get(account: "xai-api-key") ?? ""
        geminiAPIKey = Keychain.get(account: "gemini-api-key") ?? ""
        keysLoaded = true
    }
    var wanLongSide: Int { didSet { defaults.set(wanLongSide, forKey: "animation.wanLongSide") } }
    var wanSteps: Int { didSet { defaults.set(wanSteps, forKey: "animation.wanSteps") } }
    /// A LoRA fine-tune for Wan (.safetensors), e.g. a style; empty for none.
    var wanLoRAPath: String { didSet { defaults.set(wanLoRAPath, forKey: "animation.wanLoRAPath") } }
    var wanLoRAStrength: Double { didSet { defaults.set(wanLoRAStrength, forKey: "animation.wanLoRAStrength") } }
    private var wanLoRA: (url: URL, strength: Double)? {
        let path = NSString(string: wanLoRAPath.trimmingCharacters(in: .whitespaces)).expandingTildeInPath
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        return (URL(fileURLWithPath: path), wanLoRAStrength)
    }
    var wanVariant: WanModelInstaller.Variant { didSet { defaults.set(wanVariant.rawValue, forKey: "animation.wanVariant") } }

    // Pictures
    var pictureKind: PictureGeneratorKind { didSet { defaults.set(pictureKind.rawValue, forKey: "picture.kind") } }
    var playgroundStyle: PlaygroundStyle { didSet { defaults.set(playgroundStyle.rawValue, forKey: "picture.style") } }
    /// Shared look for every scene, so the pictures belong to one story.
    var styleHint: String { didSet { defaults.set(styleHint, forKey: "picture.styleHint") } }
    var variantCount: Int { didSet { defaults.set(variantCount, forKey: "picture.variantCount") } }
    var sdExecutable: String { didSet { defaults.set(sdExecutable, forKey: "picture.sdExecutable") } }
    var sdResources: String { didSet { defaults.set(sdResources, forKey: "picture.sdResources") } }
    var sdIsXL: Bool { didSet { defaults.set(sdIsXL, forKey: "picture.sdIsXL") } }
    var sdSteps: Int { didSet { defaults.set(sdSteps, forKey: "picture.sdSteps") } }
    var sdComputeUnits: String { didSet { defaults.set(sdComputeUnits, forKey: "picture.sdComputeUnits") } }

    /// Kept between calls so Image Playground's creator is set up once per session.
    @ObservationIgnored private var playgroundGenerator: PlaygroundImageGenerator?

    init() {
        kind = AnimatorKind(rawValue: defaults.string(forKey: "animation.kind") ?? "") ?? .mlxVideo
        mlxExecutable = defaults.string(forKey: "animation.mlxExecutable")
            ?? MLXVideoInstaller().installedExecutable?.path ?? ""
        modelRepo = defaults.string(forKey: "animation.modelRepo") ?? ""
        longSide = defaults.object(forKey: "animation.longSide") as? Int ?? 768
        extraArguments = defaults.string(forKey: "animation.extraArguments") ?? ""
        clipDuration = defaults.object(forKey: "animation.clipDuration") as? Double ?? 4
        grokModel = defaults.string(forKey: "animation.grokModel") ?? "grok-imagine-video-1.5"
        geminiModel = defaults.string(forKey: "animation.geminiModel") ?? GeminiVideoAnimator.defaultModel
        // A 16 GB Mac restarted under 832 px · 25 steps · 4 s, so it starts at the light end.
        // Below 480 px Wan 5B has too few patches and paints abstract noise (seen at 256 px).
        wanLongSide = max(480, defaults.object(forKey: "animation.wanLongSide") as? Int ?? (MemoryInfo.isSmallMac ? 640 : 832))
        wanSteps = defaults.object(forKey: "animation.wanSteps") as? Int ?? (MemoryInfo.isSmallMac ? 15 : 25)
        wanLoRAPath = defaults.string(forKey: "animation.wanLoRAPath") ?? ""
        wanLoRAStrength = defaults.object(forKey: "animation.wanLoRAStrength") as? Double ?? 1
        wanVariant = WanModelInstaller.Variant(rawValue: defaults.string(forKey: "animation.wanVariant") ?? "") ?? .ti2v5B

        pictureKind = PictureGeneratorKind(rawValue: defaults.string(forKey: "picture.kind") ?? "") ?? .imagePlayground
        playgroundStyle = PlaygroundStyle(rawValue: defaults.string(forKey: "picture.style") ?? "") ?? .illustration
        styleHint = defaults.string(forKey: "picture.styleHint") ?? ""
        variantCount = defaults.object(forKey: "picture.variantCount") as? Int ?? 3
        sdExecutable = defaults.string(forKey: "picture.sdExecutable")
            ?? NSString(string: "~/ml-stable-diffusion/.build/release/StableDiffusionSample").expandingTildeInPath
        sdResources = defaults.string(forKey: "picture.sdResources")
            ?? NSString(string: "~/models/coreml-stable-diffusion-2-1-base-palettized/original/compiled").expandingTildeInPath
        sdIsXL = defaults.bool(forKey: "picture.sdIsXL")
        sdSteps = defaults.object(forKey: "picture.sdSteps") as? Int ?? 25
        sdComputeUnits = defaults.string(forKey: "picture.sdComputeUnits") ?? "cpuAndGPU"
    }

    func makeImageGenerator() -> SceneImageGenerator {
        switch pictureKind {
        case .imagePlayground:
            if let existing = playgroundGenerator, existing.style == playgroundStyle { return existing }
            let generator = PlaygroundImageGenerator(style: playgroundStyle)
            playgroundGenerator = generator
            return generator
        case .coreML:
            func path(_ value: String) -> URL {
                URL(fileURLWithPath: NSString(string: value.trimmingCharacters(in: .whitespaces)).expandingTildeInPath)
            }
            return CoreMLDiffusionGenerator(executable: path(sdExecutable), resources: path(sdResources),
                                            isXL: sdIsXL, steps: sdSteps, computeUnits: sdComputeUnits)
        }
    }

    var supportsEndFrame: Bool { kind == .mlxVideo || kind == .gemini }

    /// mlx-video's own default when the field is empty.
    static let defaultModelRepo = "Lightricks/LTX-2"
    var effectiveModelRepo: String {
        let repo = modelRepo.trimmingCharacters(in: .whitespaces)
        return repo.isEmpty ? Self.defaultModelRepo : repo
    }

    /// The mlx-video command to run: the path from Settings, or the one the in-app installer set up.
    var mlxCommand: URL? {
        let path = NSString(string: mlxExecutable.trimmingCharacters(in: .whitespaces)).expandingTildeInPath
        if !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        if let installed = MLXVideoInstaller().installedExecutable { return installed }
        // Where the README's manual install puts it.
        let manual = NSString(string: "~/story-studio/.venv/bin/mlx_video.ltx_2.generate").expandingTildeInPath
        return FileManager.default.isExecutableFile(atPath: manual) ? URL(fileURLWithPath: manual) : nil
    }

    /// True when the selected generator can't run yet because mlx-video isn't installed.
    var needsMLXSetup: Bool { kind == .mlxVideo && mlxCommand == nil }

    /// Wan runs from the same mlx-video environment, with its own converted model.
    var wanInstaller: WanModelInstaller? {
        guard let command = mlxCommand else { return nil }
        return WanModelInstaller(variant: wanVariant,
                                 python: command.deletingLastPathComponent().appendingPathComponent("python"))
    }
    var isWanInstalled: Bool { wanInstaller?.isInstalled ?? false }
    var needsWanSetup: Bool { kind == .wan && !isWanInstalled }

    func makeAnimator() throws -> SceneAnimator {
        switch kind {
        case .wan:
            guard let command = mlxCommand, let installer = wanInstaller else {
                throw AnimationError.notConfigured("Install Wan2.2 in Settings → Animation.")
            }
            return WanVideoAnimator(executable: command.deletingLastPathComponent().appendingPathComponent("mlx_video.wan_2.generate"),
                                    modelFolder: installer.modelFolder, longSide: wanLongSide, steps: wanSteps,
                                    maxFrames: MemoryInfo.isSmallMac ? 73 : 121,
                                    tiling: MemoryInfo.isSmallMac ? "aggressive" : nil,
                                    lora: wanLoRA)
        case .mlxVideo:
            let path = NSString(string: mlxExecutable.trimmingCharacters(in: .whitespaces)).expandingTildeInPath
            return MLXVideoAnimator(executable: mlxCommand ?? URL(fileURLWithPath: path),
                                    modelRepo: modelRepo.trimmingCharacters(in: .whitespaces),
                                    longSide: longSide,
                                    extraArguments: extraArguments.split(separator: " ").map(String.init))
        case .grok:
            loadKeys()
            return GrokVideoAnimator(apiKey: grokAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
                                     model: grokModel)
        case .gemini:
            loadKeys()
            return GeminiVideoAnimator(apiKey: geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
                                       model: geminiModel.trimmingCharacters(in: .whitespaces))
        }
    }
}

enum Keychain {
    private static let service = "com.agisight.storystudio"

    static func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}
