import Foundation
import Observation
import StoryEngine

/// Where sounds are searched; stored in UserDefaults, the Freesound key in the Keychain.
@MainActor
@Observable
final class SoundPreferences {
    private let defaults = UserDefaults.standard

    var useFreesound: Bool { didSet { defaults.set(useFreesound, forKey: "sounds.freesound") } }
    var useOpenverse: Bool { didSet { defaults.set(useOpenverse, forKey: "sounds.openverse") } }
    /// Read from the Keychain only when needed: every new ad-hoc build makes macOS ask for the password.
    @ObservationIgnored private var keyLoaded = false
    var freesoundAPIKey = "" { didSet { if keyLoaded { Keychain.set(freesoundAPIKey, account: "freesound-api-key") } } }

    init() {
        useFreesound = defaults.object(forKey: "sounds.freesound") as? Bool ?? true
        useOpenverse = defaults.object(forKey: "sounds.openverse") as? Bool ?? true
    }

    func loadKey() {
        guard !keyLoaded else { return }
        freesoundAPIKey = Keychain.get(account: "freesound-api-key") ?? ""
        keyLoaded = true
    }

    var sources: [SoundSource] {
        (useFreesound ? [.freesound] : []) + (useOpenverse ? [.openverse] : [])
    }
}
