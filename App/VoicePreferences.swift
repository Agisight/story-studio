import Foundation
import Observation
import StoryEngine

/// Who turns the user's words into edits.
enum VoiceAgentKind: String, CaseIterable, Identifiable {
    case gemma
    case chatGPT
    case openAI
    case gemini

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemma: "Gemma 4 on this Mac · free, offline"
        case .chatGPT: "ChatGPT · your plan pays"
        case .openAI: "OpenAI API · pay per use"
        case .gemini: "Gemini API · free tier or pay per use"
        }
    }

    /// Shown next to the microphone, so it's always clear who gets the words. "Using ChatGPT plan" is
    /// OpenAI's wording for apps that use a plan.
    var badge: String {
        switch self {
        case .gemma: "Gemma on this Mac"
        case .chatGPT: "Using ChatGPT plan"
        case .openAI: "OpenAI API"
        case .gemini: "Gemini API"
        }
    }
}

/// How voice editing works; stored in UserDefaults, the API key in the Keychain.
@MainActor
@Observable
final class VoicePreferences {
    private let defaults = UserDefaults.standard

    var agent: VoiceAgentKind { didSet { defaults.set(agent.rawValue, forKey: "voice.agent") } }
    /// Empty: the first model the plan offers.
    var chatGPTModel: String { didSet { defaults.set(chatGPTModel, forKey: "voice.chatGPTModel") } }
    var openAIModel: String { didSet { defaults.set(openAIModel, forKey: "voice.openAIModel") } }
    var geminiModel: String { didSet { defaults.set(geminiModel, forKey: "voice.geminiModel") } }
    /// The language the user speaks ("ru-RU"); empty follows the Mac's own languages.
    var speechLocale: String { didSet { defaults.set(speechLocale, forKey: "voice.speechLocale") } }

    /// A live conversation costs money every minute, so it has to be switched on first.
    var isLiveOffered: Bool { didSet { defaults.set(isLiveOffered, forKey: "voice.live") } }
    var liveProvider: LiveProvider {
        didSet {
            defaults.set(liveProvider.rawValue, forKey: "voice.liveProvider")
            if !liveProvider.models.contains(liveModel) { liveModel = liveProvider.models[0] }
        }
    }
    var liveModel: String { didSet { defaults.set(liveModel, forKey: "voice.liveModel") } }

    /// Read from the Keychain only when needed, like the other keys: a new ad-hoc build makes macOS ask for the password.
    @ObservationIgnored private var keyLoaded = false
    var openAIAPIKey = "" { didSet { if keyLoaded { Keychain.set(openAIAPIKey, account: "openai-api-key") } } }

    func loadKey() {
        guard !keyLoaded else { return }
        openAIAPIKey = Keychain.get(account: "openai-api-key") ?? ""
        keyLoaded = true
    }

    init() {
        agent = VoiceAgentKind(rawValue: defaults.string(forKey: "voice.agent") ?? "") ?? .gemma
        chatGPTModel = defaults.string(forKey: "voice.chatGPTModel") ?? ""
        openAIModel = defaults.string(forKey: "voice.openAIModel") ?? OpenAIAgent.defaultModel
        geminiModel = defaults.string(forKey: "voice.geminiModel") ?? GeminiAgent.defaultModel
        speechLocale = defaults.string(forKey: "voice.speechLocale") ?? ""
        isLiveOffered = defaults.bool(forKey: "voice.live")
        let provider = LiveProvider(rawValue: defaults.string(forKey: "voice.liveProvider") ?? "") ?? .openAI
        liveProvider = provider
        let model = defaults.string(forKey: "voice.liveModel") ?? ""
        liveModel = provider.models.contains(model) ? model : provider.models[0]
    }

    /// The languages to try for speech, best first.
    var speechLocales: [Locale] {
        speechLocale.isEmpty ? Self.macLocales : [Locale(identifier: speechLocale)]
    }

    /// The Mac's own languages. Dictation doesn't know every language, so each is followed by the main one
    /// of its region: "tt-RU" by Russian.
    static var macLocales: [Locale] {
        Locale.preferredLanguages.flatMap { name -> [Locale] in
            let locale = Locale(identifier: name)
            guard let region = locale.region?.identifier else { return [locale] }
            return [locale, Locale(identifier: Locale.Language(identifier: "und-\(region)").maximalIdentifier)]
        }
    }
}
