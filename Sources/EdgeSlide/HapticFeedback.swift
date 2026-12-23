import AppKit

final class HapticFeedback {
    static let shared = HapticFeedback()

    private init() {}

    func tick(strength: HapticStrength) {
        let pattern: NSHapticFeedbackManager.FeedbackPattern
        switch strength {
        case .off:
            return
        case .light:
            pattern = .alignment
        case .medium:
            pattern = .generic
        case .strong:
            pattern = .levelChange
        }

        let perform = {
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }

        if Thread.isMainThread {
            perform()
        } else {
            DispatchQueue.main.async(execute: perform)
        }
    }
}
