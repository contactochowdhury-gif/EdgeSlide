import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics
import Darwin
import Foundation
import ObjectiveC.runtime

final class SystemControls {
    static let shared = SystemControls()

    // DisplayServices private symbols (Apple Silicon + Intel)
    private typealias DSGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DSSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private var dsGetBrightness: DSGetBrightnessFn?
    private var dsSetBrightness: DSSetBrightnessFn?

    // CoreDisplay fallback symbols
    private typealias CDGetBrightnessFn = @convention(c) (CGDirectDisplayID) -> Double
    private typealias CDSetBrightnessFn = @convention(c) (CGDirectDisplayID, Double) -> Void
    private var cdGetBrightness: CDGetBrightnessFn?
    private var cdSetBrightness: CDSetBrightnessFn?

    // CoreBrightness keyboard client
    private typealias KbdGetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias KbdSetFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private var kbdClient: AnyObject?
    private var kbdGetSel: Selector?
    private var kbdSetSel: Selector?
    private var kbdGetFn: KbdGetFn?
    private var kbdSetFn: KbdSetFn?

    private(set) var hasKeyboardBacklight: Bool = false

    private init() {
        loadDisplayServices()
        loadCoreDisplay()
        loadKeyboardBrightness()
    }

    private func loadDisplayServices() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        if let sym = dlsym(handle, "DisplayServicesGetBrightness") {
            dsGetBrightness = unsafeBitCast(sym, to: DSGetBrightnessFn.self)
        }
        if let sym = dlsym(handle, "DisplayServicesSetBrightness") {
            dsSetBrightness = unsafeBitCast(sym, to: DSSetBrightnessFn.self)
        }
    }

    private func loadCoreDisplay() {
        let path = "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        if let sym = dlsym(handle, "CoreDisplay_DisplayGetUserBrightness") {
            cdGetBrightness = unsafeBitCast(sym, to: CDGetBrightnessFn.self)
        }
        if let sym = dlsym(handle, "CoreDisplay_DisplaySetUserBrightness") {
            cdSetBrightness = unsafeBitCast(sym, to: CDSetBrightnessFn.self)
        }
    }

    private func loadKeyboardBrightness() {
        let path = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
        guard dlopen(path, RTLD_LAZY) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            return
        }
        let instance = cls.init()
        let getSel = NSSelectorFromString("brightnessForKeyboard:")
        let setSel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard let getMethod = class_getInstanceMethod(cls, getSel),
              let setMethod = class_getInstanceMethod(cls, setSel) else {
            return
        }
        kbdClient = instance
        kbdGetSel = getSel
        kbdSetSel = setSel
        kbdGetFn = unsafeBitCast(method_getImplementation(getMethod), to: KbdGetFn.self)
        kbdSetFn = unsafeBitCast(method_getImplementation(setMethod), to: KbdSetFn.self)
        hasKeyboardBacklight = (getKeyboardBrightness() != nil)
    }

    // MARK: - Audio Volume & Mute

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return (status == noErr && deviceID != kAudioObjectUnknown) ? deviceID : nil
    }

    func getVolume() -> Float? {
        guard let deviceID = defaultOutputDeviceID() else { return nil }
        var volume = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &address),
           AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr {
            return volume
        }

        var fallback = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: 1
        )
        if AudioObjectHasProperty(deviceID, &fallback),
           AudioObjectGetPropertyData(deviceID, &fallback, 0, nil, &size, &volume) == noErr {
            return volume
        }
        return nil
    }

    @discardableResult
    func setVolume(_ value: Float) -> Float? {
        guard let deviceID = defaultOutputDeviceID() else { return nil }
        var clamped = max(0, min(1, value))
        let size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &address) {
            let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &clamped)
            if status == noErr {
                if clamped > 0.001, isMuted() { setMuted(false) }
                return clamped
            }
        }

        var setAny = false
        for channel: UInt32 in [1, 2] {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: channel
            )
            if AudioObjectHasProperty(deviceID, &chAddr),
               AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, size, &clamped) == noErr {
                setAny = true
            }
        }
        return setAny ? clamped : nil
    }

    func isMuted() -> Bool {
        guard let deviceID = defaultOutputDeviceID() else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr else {
            return false
        }
        return muted != 0
    }

    @discardableResult
    func setMuted(_ mute: Bool) -> Bool {
        guard let deviceID = defaultOutputDeviceID() else { return false }
        var val: UInt32 = mute ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &val) == noErr
    }

    func toggleMute() -> Bool {
        let next = !isMuted()
        _ = setMuted(next)
        return next
    }

    // MARK: - Display Brightness

    private func displayIDUnderCursor() -> CGDirectDisplayID {
        let mouseLoc = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let cgPoint = CGPoint(x: mouseLoc.x, y: primaryHeight - mouseLoc.y)
        var displayID = CGMainDisplayID()
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(cgPoint, 1, &displayID, &count) == .success, count > 0 {
            return displayID
        }
        return CGMainDisplayID()
    }

    func getBrightness() -> Float? {
        let displayID = displayIDUnderCursor()
        if let get = dsGetBrightness {
            var val: Float = 0
            if get(displayID, &val) == 0 {
                return max(0, min(1, val))
            }
        }
        if let get = cdGetBrightness {
            let val = Float(get(displayID))
            if val.isFinite && val >= 0 {
                return max(0, min(1, val))
            }
        }
        return nil
    }

    @discardableResult
    func setBrightness(_ value: Float) -> Float? {
        let displayID = displayIDUnderCursor()
        let clamped = max(0, min(1, value))
        if let set = dsSetBrightness, set(displayID, clamped) == 0 {
            return clamped
        }
        if let set = cdSetBrightness {
            set(displayID, Double(clamped))
            return clamped
        }
        return nil
    }

    // MARK: - Keyboard Brightness

    func getKeyboardBrightness() -> Float? {
        guard let client = kbdClient, let sel = kbdGetSel, let fn = kbdGetFn else { return nil }
        let value = fn(client, sel, 1)
        if !value.isFinite || value < 0 { return nil }
        return max(0, min(1, value))
    }

    @discardableResult
    func setKeyboardBrightness(_ value: Float) -> Float? {
        guard let client = kbdClient, let sel = kbdSetSel, let fn = kbdSetFn else { return nil }
        let clamped = max(0, min(1, value))
        guard fn(client, sel, clamped, 1) else { return nil }
        return clamped
    }

    // MARK: - Media Keys, Video Scrub, App Switch, Screenshot, Middle Click

    private func postSystemMediaKey(_ keyType: Int32) {
        let send: (Bool) -> Void = { down in
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0x0a00 : 0x0b00)
            let data1 = Int((keyType << 16) | (down ? 0x0a00 : 0x0b00))
            guard let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ) else { return }
            ev.cgEvent?.post(tap: .cghidEventTap)
        }
        send(true)
        send(false)
    }

    func mediaPlayPause() { postSystemMediaKey(16) } // NX_KEYTYPE_PLAY
    func mediaNextTrack() { postSystemMediaKey(17) } // NX_KEYTYPE_NEXT
    func mediaPrevTrack() { postSystemMediaKey(18) } // NX_KEYTYPE_PREVIOUS

    func sendKey(code: CGKeyCode, flags: CGEventFlags = []) {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    func scrubVideo(forward: Bool) {
        sendKey(code: forward ? 124 : 123) // Right / Left arrow
    }

    func openScreenshotToolbar() {
        sendKey(code: 23, flags: [.maskCommand, .maskShift]) // Cmd+Shift+5
    }

    func switchApp(forward: Bool) {
        DispatchQueue.main.async {
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isHidden
            }
            guard apps.count > 1,
                  let front = NSWorkspace.shared.frontmostApplication,
                  let idx = apps.firstIndex(where: { $0.processIdentifier == front.processIdentifier }) else {
                return
            }
            let delta = forward ? 1 : -1
            let nextIdx = (idx + delta + apps.count) % apps.count
            let target = apps[nextIdx]
            target.activate(options: [.activateIgnoringOtherApps])
            OSDHUD.shared.show(
                symbol: "macwindow.on.rectangle",
                title: target.localizedName ?? "App",
                detail: forward ? "Next" : "Prev"
            )
        }
    }

    func sendMiddleClick() {
        let loc = CGEvent(source: nil)?.location ?? .zero
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: loc, mouseButton: .center),
              let up = CGEvent(mouseEventSource: nil, mouseType: .otherMouseUp, mouseCursorPosition: loc, mouseButton: .center) else {
            return
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    // MARK: - Modifier Key Check (read-only state, no keylogging)

    func isHoldKeyPressed(_ key: HoldKey) -> Bool {
        if key == .none { return true }
        let flags = CGEventSource.flagsState(.combinedSessionState)
        switch key {
        case .none: return true
        case .command: return flags.contains(.maskCommand)
        case .option: return flags.contains(.maskAlternate)
        case .control: return flags.contains(.maskControl)
        case .shift: return flags.contains(.maskShift)
        case .fn: return flags.contains(.maskSecondaryFn)
        }
    }
}
