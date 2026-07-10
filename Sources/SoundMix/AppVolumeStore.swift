import Foundation

/// One app's persisted mixer setting: volume in `0...1` (clamped at every
/// construction/decoding boundary) plus the mute flag.
struct AppVolumeSettings: Codable, Equatable, Sendable {
    static let neutral = AppVolumeSettings(volume: 1.0, isMuted: false)

    let volume: Double
    let isMuted: Bool

    init(volume: Double, isMuted: Bool) {
        self.volume = min(max(volume, 0), 1)
        self.isMuted = isMuted
    }

    private enum CodingKeys: String, CodingKey {
        case volume
        case isMuted
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            volume: try container.decode(Double.self, forKey: .volume),
            isMuted: try container.decode(Bool.self, forKey: .isMuted)
        )
    }
}

/// Storage abstraction for per-app mixer settings, faked in unit tests.
protocol AppVolumeStoring: AnyObject {
    func load() -> [String: AppVolumeSettings]
    func save(_ settings: [String: AppVolumeSettings])
}

/// UserDefaults-backed store using a versioned Codable envelope keyed by
/// bundle identifier. Unknown fields are ignored on decode so later schema
/// versions stay backward compatible; an unsupported envelope version loads
/// as empty rather than guessing.
final class AppVolumeStore: AppVolumeStoring {
    static let defaultKey = "soundmix.app-volume-settings.v1"

    private struct Envelope: Codable {
        let version: Int
        let apps: [String: AppVolumeSettings]
    }

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    func load() -> [String: AppVolumeSettings] {
        guard
            let data = defaults.data(forKey: key),
            let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
            envelope.version == 1
        else {
            return [:]
        }
        return envelope.apps.mapValues {
            AppVolumeSettings(volume: $0.volume, isMuted: $0.isMuted)
        }
    }

    func save(_ settings: [String: AppVolumeSettings]) {
        let envelope = Envelope(version: 1, apps: settings)
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        defaults.set(data, forKey: key)
    }
}
