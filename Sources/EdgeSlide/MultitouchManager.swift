import CoreFoundation
import Darwin
import Foundation

struct MTPoint {
    var x: Float
    var y: Float
}

struct MTVector {
    var position: MTPoint
    var velocity: MTPoint
}

/// Canonical 64-bit macOS MultitouchSupport contact struct (96 bytes).
struct MTFinger {
    var frame: Int32
    var timestamp: Double
    var pathIndex: Int32
    var state: Int32          // 1=notTracking, 2=startInRange, 3=hover, 4=makeTouch, 5=touching, 6=breakTouch, 7=linger, 8=outOfRange
    var fingerID: Int32
    var handID: Int32
    var normalized: MTVector
    var zTotal: Float
    var field9: Int32
    var angle: Float
    var majorAxis: Float
    var minorAxis: Float
    var absoluteVector: MTVector
    var field14: Int32
    var field15: Int32
    var zDensity: Float
}

typealias MTContactCallback = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeMutablePointer<MTFinger>?,
    Int32,
    Double,
    Int32
) -> Int32

private typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
private typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
private typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer) -> Void
private typealias MTDeviceReleaseFn = @convention(c) (UnsafeMutableRawPointer) -> Void
private typealias MTRegisterCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactCallback) -> Void
private typealias MTUnregisterCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactCallback) -> Void

private func multitouchFrameCallback(
    device: UnsafeMutableRawPointer?,
    touches: UnsafeMutablePointer<MTFinger>?,
    count: Int32,
    timestamp: Double,
    frame: Int32
) -> Int32 {
    guard let manager = MultitouchManager.shared else { return 0 }
    let buffer: [MTFinger]
    if let touches = touches, count > 0 {
        buffer = Array(UnsafeBufferPointer(start: touches, count: Int(count)))
    } else {
        buffer = []
    }
    manager.onFrame?(device, buffer, timestamp)
    return 0
}

final class MultitouchManager {
    static var shared: MultitouchManager?

    var onFrame: ((UnsafeMutableRawPointer?, [MTFinger], Double) -> Void)?

    private var handle: UnsafeMutableRawPointer?
    private var deviceCreateList: MTDeviceCreateListFn?
    private var deviceStart: MTDeviceStartFn?
    private var deviceStop: MTDeviceStopFn?
    private var deviceRelease: MTDeviceReleaseFn?
    private var registerCallback: MTRegisterCallbackFn?
    private var unregisterCallback: MTUnregisterCallbackFn?

    private var activeDevices: [UnsafeMutableRawPointer] = []
    private let lock = NSLock()

    private(set) var isAvailable: Bool = false

    init() {
        MultitouchManager.shared = self
        loadFramework()
    }

    deinit {
        stop()
        if MultitouchManager.shared === self {
            MultitouchManager.shared = nil
        }
    }

    private func loadFramework() {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            isAvailable = false
            return
        }
        self.handle = handle
        deviceCreateList = dlsym(handle, "MTDeviceCreateList").map { unsafeBitCast($0, to: MTDeviceCreateListFn.self) }
        deviceStart = dlsym(handle, "MTDeviceStart").map { unsafeBitCast($0, to: MTDeviceStartFn.self) }
        deviceStop = dlsym(handle, "MTDeviceStop").map { unsafeBitCast($0, to: MTDeviceStopFn.self) }
        deviceRelease = dlsym(handle, "MTDeviceRelease").map { unsafeBitCast($0, to: MTDeviceReleaseFn.self) }
        registerCallback = dlsym(handle, "MTRegisterContactFrameCallback").map { unsafeBitCast($0, to: MTRegisterCallbackFn.self) }
        unregisterCallback = dlsym(handle, "MTUnregisterContactFrameCallback").map { unsafeBitCast($0, to: MTUnregisterCallbackFn.self) }

        isAvailable = (deviceCreateList != nil && deviceStart != nil && deviceStop != nil && registerCallback != nil)
    }

    func start() {
        guard isAvailable else { return }
        lock.lock()
        defer { lock.unlock() }

        stopLocked()

        guard let listRef = deviceCreateList?()?.takeRetainedValue() else { return }
        let count = CFArrayGetCount(listRef)
        for i in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(listRef, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: raw)
            let obj = Unmanaged<AnyObject>.fromOpaque(raw)
            // Retain because stopLocked releases each device reference.
            _ = obj.retain()
            registerCallback?(dev, multitouchFrameCallback)
            deviceStart?(dev, 0)
            activeDevices.append(dev)
        }
    }

    func restart() {
        start()
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopLocked()
    }

    private func stopLocked() {
        for dev in activeDevices {
            unregisterCallback?(dev, multitouchFrameCallback)
            deviceStop?(dev)
            if let release = deviceRelease {
                release(dev)
            } else {
                Unmanaged<AnyObject>.fromOpaque(dev).release()
            }
        }
        activeDevices.removeAll()
    }
}
