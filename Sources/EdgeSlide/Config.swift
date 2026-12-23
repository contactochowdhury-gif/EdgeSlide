import Foundation

enum EdgeWidth: String, Codable, CaseIterable {
    case narrow
    case standard
    case wide

    var fraction: Float {
        switch self {
        case .narrow: return 0.08
        case .standard: return 0.12
        case .wide: return 0.18
        }
    }

    var label: String {
        rawValue.capitalized
    }
}

enum HapticStrength: String, Codable, CaseIterable {
    case off
    case light
    case medium
    case strong

    var label: String {
        rawValue.capitalized
    }
}

enum HorizontalEdgeAction: String, Codable, CaseIterable {
    case off
    case switchApps
    case scrubVideo
    case keyboardBrightness
    case media

    var label: String {
        switch self {
        case .off: return "Off"
        case .switchApps: return "Switch Apps"
        case .scrubVideo: return "Scrub Video"
        case .keyboardBrightness: return "Keyboard Brightness"
        case .media: return "Media (Tap: Play/Pause, Slide: Skip)"
        }
    }
}

enum HoldKey: String, Codable, CaseIterable {
    case none
    case command
    case option
    case control
    case shift
    case fn

    var label: String {
        switch self {
        case .none: return "None (Always Active)"
        case .command: return "Command (⌘)"
        case .option: return "Option (⌥)"
        case .control: return "Control (⌃)"
        case .shift: return "Shift (⇧)"
        case .fn: return "Fn"
        }
    }
}

struct AppConfig: Codable {
    var enabled: Bool = true
    var swapSides: Bool = false
    var bottomQuarterOnly: Bool = false
    var precisionControl: Bool = false
    var freezeCursor: Bool = true
    var threeFingerMiddleClick: Bool = false
    var cornerMuteEnabled: Bool = false
    var cornerScreenshotEnabled: Bool = false
    var edgeWidth: EdgeWidth = .standard
    var hapticStrength: HapticStrength = .medium
    var holdKey: HoldKey = .none
    var topEdgeAction: HorizontalEdgeAction = .switchApps
    var bottomEdgeAction: HorizontalEdgeAction = .keyboardBrightness
    var pausedBundleIDs: Set<String> = []

    private static let defaultsKey = "local.edgeslide.config.v1"

    static func load() -> AppConfig {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
