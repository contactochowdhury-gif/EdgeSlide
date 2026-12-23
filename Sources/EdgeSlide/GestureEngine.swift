import AppKit
import Foundation

final class GestureEngine {
    enum ActiveEdge {
        case left
        case right
        case top
        case bottom
    }

    private struct SlideState {
        var edge: ActiveEdge
        var fingerID: Int32
        var startPos: MTPoint
        var lastPos: MTPoint
        var startTime: Double
        var isEngaged: Bool = false
        var cumulativeDelta: Float = 0
        var lastHapticBucket: Int = -1
        var discreteStepAccum: Float = 0
        var discreteFired: Bool = false
    }

    private var configProvider: () -> AppConfig
    private var slide: SlideState?

    // Corner double-tap tracking
    private var lastTapCorner: Int = -1
    private var lastTapTime: Double = 0

    // 3-finger tap tracking
    private var threeFingerDownTime: Double?
    private var threeFingerStartPositions: [Int32: MTPoint] = [:]
    private var threeFingerCancelled: Bool = false

    // Prevent accidental single-finger edge slides right after multi-finger gestures
    private var lastMultiFingerTime: Double = 0

    // Per-device mutex safety (MultitouchSupport callbacks run on background threads)
    private let lock = NSLock()

    // Touch states representing physical contact
    private func isTouching(_ state: Int32) -> Bool {
        state == 4 || state == 5 // makeTouch or touching
    }

    init(configProvider: @escaping () -> AppConfig) {
        self.configProvider = configProvider
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        slide = nil
        threeFingerDownTime = nil
        threeFingerStartPositions.removeAll()
        CursorFreezer.shared.isFrozen = false
    }

    func handleFrame(device: UnsafeMutableRawPointer?, fingers: [MTFinger], timestamp: Double) {
        lock.lock()
        defer { lock.unlock() }

        let config = configProvider()
        guard config.enabled else {
            endSlide()
            return
        }

        // Per-app pause check
        if !config.pausedBundleIDs.isEmpty,
           let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           config.pausedBundleIDs.contains(frontID) {
            endSlide()
            return
        }

        let active = fingers.filter { isTouching($0.state) }

        // Basic palm rejection: ignore contacts with large surface area / major axis
        let nonPalm = active.filter { f in
            f.majorAxis < 20.0 && f.zTotal < 4.5
        }
        if nonPalm.count != active.count && active.count >= 1 {
            // A palm is resting on the trackpad; leave levels alone.
            endSlide()
            return
        }

        // Track 3-finger tap middle click
        if config.threeFingerMiddleClick {
            handleThreeFingerTap(active: active, timestamp: timestamp)
        } else {
            threeFingerDownTime = nil
        }

        if active.count >= 2 {
            lastMultiFingerTime = timestamp
            endSlide()
            return
        }

        // Hold-to-Slide modifier check
        guard SystemControls.shared.isHoldKeyPressed(config.holdKey) else {
            endSlide()
            return
        }

        // Brief cooldown after 2+ finger scrolling near an edge
        if slide == nil && (timestamp - lastMultiFingerTime) < 0.25 {
            return
        }

        if let finger = active.first {
            let pos = finger.normalized.position
            if var current = slide {
                guard current.fingerID == finger.fingerID else {
                    endSlide()
                    return
                }
                updateSlide(&current, finger: finger, config: config)
                slide = current
            } else {
                // Start tracking if contact begins on a configured edge
                if let edge = detectEdge(pos: pos, config: config) {
                    slide = SlideState(
                        edge: edge,
                        fingerID: finger.fingerID,
                        startPos: pos,
                        lastPos: pos,
                        startTime: timestamp
                    )
                }
            }
        } else {
            // Finger lifted: handle taps (media play/pause & corner double-taps)
            if let finished = slide {
                handleLift(finished, timestamp: timestamp, config: config)
            }
            endSlide()
        }
    }

    private func detectEdge(pos: MTPoint, config: AppConfig) -> ActiveEdge? {
        let w = config.edgeWidth.fraction
        let verticalOK = !config.bottomQuarterOnly || pos.y <= 0.30

        if pos.x >= (1.0 - w) && verticalOK {
            return .right
        }
        if pos.x <= w && verticalOK {
            return .left
        }
        if pos.y >= (1.0 - w) && config.topEdgeAction != .off {
            return .top
        }
        if pos.y <= w && config.bottomEdgeAction != .off {
            return .bottom
        }
        return nil
    }

    private func updateSlide(_ state: inout SlideState, finger: MTFinger, config: AppConfig) {
        let pos = finger.normalized.position
        let dx = pos.x - state.lastPos.x
        let dy = pos.y - state.lastPos.y
        state.lastPos = pos

        let totalDX = pos.x - state.startPos.x
        let totalDY = pos.y - state.startPos.y

        let engageThreshold: Float = 0.035

        switch state.edge {
        case .left, .right:
            if !state.isEngaged {
                if abs(totalDY) > engageThreshold && abs(totalDY) > abs(totalDX) * 1.4 {
                    state.isEngaged = true
                    if config.freezeCursor {
                        CursorFreezer.shared.isFrozen = true
                    }
                } else {
                    return
                }
            }

            let sensitivity: Float = config.precisionControl ? 0.45 : 1.15
            let delta = dy * sensitivity
            if abs(delta) < 0.0005 { return }

            let isVolume = config.swapSides ? (state.edge == .left) : (state.edge == .right)
            if isVolume {
                adjustVolume(delta: delta, state: &state, config: config)
            } else {
                adjustBrightness(delta: delta, state: &state, config: config)
            }

        case .top, .bottom:
            let action = (state.edge == .top) ? config.topEdgeAction : config.bottomEdgeAction
            guard action != .off else { return }

            if !state.isEngaged {
                if abs(totalDX) > engageThreshold && abs(totalDX) > abs(totalDY) * 1.4 {
                    state.isEngaged = true
                    if config.freezeCursor {
                        CursorFreezer.shared.isFrozen = true
                    }
                } else {
                    return
                }
            }

            switch action {
            case .off:
                break
            case .keyboardBrightness:
                let sensitivity: Float = config.precisionControl ? 0.45 : 1.15
                adjustKeyboardBrightness(delta: dx * sensitivity, state: &state, config: config)
            case .scrubVideo:
                state.discreteStepAccum += dx
                let step: Float = config.precisionControl ? 0.06 : 0.10
                if abs(state.discreteStepAccum) >= step {
                    let forward = state.discreteStepAccum > 0
                    state.discreteStepAccum = 0
                    SystemControls.shared.scrubVideo(forward: forward)
                    HapticFeedback.shared.tick(strength: config.hapticStrength)
                    OSDHUD.shared.show(
                        symbol: forward ? "goforward" : "gobackward",
                        title: "Scrub Video",
                        detail: forward ? "Forward" : "Back"
                    )
                }
            case .switchApps:
                state.discreteStepAccum += dx
                let step: Float = 0.18
                if abs(state.discreteStepAccum) >= step {
                    let forward = state.discreteStepAccum > 0
                    state.discreteStepAccum = 0
                    SystemControls.shared.switchApp(forward: forward)
                    HapticFeedback.shared.tick(strength: config.hapticStrength)
                }
            case .media:
                if !state.discreteFired && abs(totalDX) > 0.16 {
                    state.discreteFired = true
                    if totalDX > 0 {
                        SystemControls.shared.mediaNextTrack()
                        OSDHUD.shared.show(symbol: "forward.end.fill", title: "Next Track")
                    } else {
                        SystemControls.shared.mediaPrevTrack()
                        OSDHUD.shared.show(symbol: "backward.end.fill", title: "Previous Track")
                    }
                    HapticFeedback.shared.tick(strength: config.hapticStrength)
                }
            }
        }
    }

    private func handleLift(_ finished: SlideState, timestamp: Double, config: AppConfig) {
        let duration = timestamp - finished.startTime
        guard !finished.isEngaged && duration < 0.28 else { return }

        // Bottom/top edge tap for Media play/pause
        let edgeAction: HorizontalEdgeAction = (finished.edge == .top) ? config.topEdgeAction : (finished.edge == .bottom ? config.bottomEdgeAction : .off)
        if edgeAction == .media {
            SystemControls.shared.mediaPlayPause()
            HapticFeedback.shared.tick(strength: config.hapticStrength)
            OSDHUD.shared.show(symbol: "playpause.fill", title: "Media", detail: "Play / Pause")
            return
        }

        // Optional corner double-taps (0=top-left mute, 1=top-right screenshot)
        let cornerThreshold: Float = 0.18
        let p = finished.startPos
        let isTopLeft = (p.x <= cornerThreshold && p.y >= 1.0 - cornerThreshold)
        let isTopRight = (p.x >= 1.0 - cornerThreshold && p.y >= 1.0 - cornerThreshold)

        var cornerID = -1
        if isTopLeft && config.cornerMuteEnabled { cornerID = 0 }
        if isTopRight && config.cornerScreenshotEnabled { cornerID = 1 }

        if cornerID >= 0 {
            if lastTapCorner == cornerID && (timestamp - lastTapTime) < 0.35 {
                lastTapCorner = -1
                lastTapTime = 0
                if cornerID == 0 {
                    let muted = SystemControls.shared.toggleMute()
                    HapticFeedback.shared.tick(strength: config.hapticStrength)
                    OSDHUD.shared.show(
                        symbol: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        title: muted ? "Muted" : "Unmuted",
                        value: muted ? 0 : (SystemControls.shared.getVolume() ?? 0.5)
                    )
                } else if cornerID == 1 {
                    HapticFeedback.shared.tick(strength: config.hapticStrength)
                    SystemControls.shared.openScreenshotToolbar()
                    OSDHUD.shared.show(symbol: "camera.viewfinder", title: "Screenshot")
                }
            } else {
                lastTapCorner = cornerID
                lastTapTime = timestamp
            }
        }
    }

    private func handleThreeFingerTap(active: [MTFinger], timestamp: Double) {
        if active.count == 3 {
            if threeFingerDownTime == nil {
                threeFingerDownTime = timestamp
                threeFingerCancelled = false
                threeFingerStartPositions = Dictionary(uniqueKeysWithValues: active.map { ($0.fingerID, $0.normalized.position) })
            } else {
                for f in active {
                    if let start = threeFingerStartPositions[f.fingerID] {
                        let dist = hypot(f.normalized.position.x - start.x, f.normalized.position.y - start.y)
                        if dist > 0.04 {
                            threeFingerCancelled = true
                        }
                    }
                }
            }
        } else if active.count == 0, let down = threeFingerDownTime {
            let duration = timestamp - down
            if !threeFingerCancelled && duration < 0.25 {
                SystemControls.shared.sendMiddleClick()
            }
            threeFingerDownTime = nil
            threeFingerStartPositions.removeAll()
        } else if active.count > 3 {
            threeFingerCancelled = true
        }
    }

    private func adjustVolume(delta: Float, state: inout SlideState, config: AppConfig) {
        guard let current = SystemControls.shared.getVolume() else { return }
        guard let updated = SystemControls.shared.setVolume(current + delta) else { return }
        fireBucketHaptic(value: updated, state: &state, config: config)
        let symbol = updated <= 0.001 ? "speaker.slash.fill" : (updated < 0.35 ? "speaker.wave.1.fill" : (updated < 0.7 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"))
        OSDHUD.shared.show(symbol: symbol, title: "Volume", value: updated)
    }

    private func adjustBrightness(delta: Float, state: inout SlideState, config: AppConfig) {
        guard let current = SystemControls.shared.getBrightness() else { return }
        guard let updated = SystemControls.shared.setBrightness(current + delta) else { return }
        fireBucketHaptic(value: updated, state: &state, config: config)
        let symbol = updated < 0.5 ? "sun.min.fill" : "sun.max.fill"
        OSDHUD.shared.show(symbol: symbol, title: "Brightness", value: updated)
    }

    private func adjustKeyboardBrightness(delta: Float, state: inout SlideState, config: AppConfig) {
        guard let current = SystemControls.shared.getKeyboardBrightness(),
              let updated = SystemControls.shared.setKeyboardBrightness(current + delta) else {
            return
        }
        fireBucketHaptic(value: updated, state: &state, config: config)
        OSDHUD.shared.show(symbol: "light.max", title: "Keyboard", value: updated)
    }

    private func fireBucketHaptic(value: Float, state: inout SlideState, config: AppConfig) {
        let steps: Float = config.precisionControl ? 50.0 : 16.0
        let bucket = Int((value * steps).rounded())
        if bucket != state.lastHapticBucket {
            state.lastHapticBucket = bucket
            HapticFeedback.shared.tick(strength: config.hapticStrength)
        }
    }

    private func endSlide() {
        slide = nil
        CursorFreezer.shared.isFrozen = false
    }
}
