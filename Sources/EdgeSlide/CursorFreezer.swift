import CoreGraphics
import Foundation
import os

/// Suppresses pointer movement and accidental scrolling only while an edge slide is active.
/// Security note: Never subscribes to keyboard events (no keylogging capability).
final class CursorFreezer {
    static let shared = CursorFreezer()

    private var lock = os_unfair_lock()
    private var _isFrozen = false
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private init() {}

    var isFrozen: Bool {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _isFrozen
        }
        set {
            os_unfair_lock_lock(&lock)
            _isFrozen = newValue
            os_unfair_lock_unlock(&lock)
        }
    }

    func start() {
        guard tap == nil else { return }

        let events: [CGEventType] = [
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .scrollWheel
        ]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let freezer = Unmanaged<CursorFreezer>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = freezer.tap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            if freezer.isFrozen {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let machPort = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, machPort, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: machPort, enable: true)

        self.tap = machPort
        self.runLoopSource = source
    }

    func stop() {
        isFrozen = false
        if let tap = tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        tap = nil
        runLoopSource = nil
    }
}
