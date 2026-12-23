import AppKit
import ApplicationServices
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let configLock = NSLock()
    private var _config = AppConfig.load()

    private let multitouch = MultitouchManager()
    private lazy var engine = GestureEngine(configProvider: { [weak self] in
        self?.currentConfig() ?? AppConfig()
    })

    private var permissionTimer: Timer?

    private func currentConfig() -> AppConfig {
        configLock.lock()
        defer { configLock.unlock() }
        return _config
    }

    private func updateConfig(_ mutate: (inout AppConfig) -> Void) {
        configLock.lock()
        mutate(&_config)
        let snapshot = _config
        configLock.unlock()
        snapshot.save()
        updateStatusIcon()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Default bottom edge to Media if the Mac has no backlit keyboard
        if !SystemControls.shared.hasKeyboardBacklight &&
            UserDefaults.standard.data(forKey: "local.edgeslide.config.v1") == nil {
            updateConfig { $0.bottomEdgeAction = .media }
        }

        setupStatusItem()
        setupWorkspaceObservers()

        multitouch.onFrame = { [weak self] device, fingers, timestamp in
            self?.engine.handleFrame(device: device, fingers: fingers, timestamp: timestamp)
        }

        if ensureAccessibilityPermission(prompt: true) {
            startServices()
        } else {
            // Poll briefly so EdgeSlide activates automatically right after user grants permission
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
                guard let self = self else { timer.invalidate(); return }
                if AXIsProcessTrusted() {
                    timer.invalidate()
                    self.permissionTimer = nil
                    self.startServices()
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        multitouch.stop()
        CursorFreezer.shared.stop()
    }

    private func startServices() {
        CursorFreezer.shared.start()
        multitouch.start()
        updateStatusIcon()
    }

    private func ensureAccessibilityPermission(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.engine.reset()
            self?.multitouch.stop()
        }

        nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Delay slightly so Bluetooth Magic Trackpad reconnects cleanly
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                guard let self = self, AXIsProcessTrusted() else { return }
                self.engine.reset()
                self.multitouch.restart()
            }
        }
    }

    // MARK: - Menu Bar UI

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func updateStatusIcon() {
        DispatchQueue.main.async {
            guard let button = self.statusItem?.button else { return }
            let enabled = self.currentConfig().enabled
            let symbolName = enabled ? "hand.draw" : "hand.draw.fill"
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "EdgeSlide")
            image?.isTemplate = true
            button.image = image
            button.appearsDisabled = !enabled
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = currentConfig()

        if !AXIsProcessTrusted() {
            let warn = NSMenuItem(
                title: "⚠️ Grant Accessibility Permission...",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            warn.target = self
            menu.addItem(warn)
            menu.addItem(.separator())
        }

        if !multitouch.isAvailable {
            let missing = NSMenuItem(title: "MultitouchSupport unavailable", action: nil, keyEquivalent: "")
            missing.isEnabled = false
            menu.addItem(missing)
            menu.addItem(.separator())
        }

        addToggle(menu, title: "Enabled", state: cfg.enabled, action: #selector(toggleEnabled))

        // Pause in current frontmost app
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           let bundleID = frontApp.bundleIdentifier,
           bundleID != Bundle.main.bundleIdentifier {
            let appName = frontApp.localizedName ?? bundleID
            let isPaused = cfg.pausedBundleIDs.contains(bundleID)
            let item = NSMenuItem(
                title: "Pause in \(appName)",
                action: #selector(togglePauseCurrentApp(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = bundleID
            item.state = isPaused ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        addToggle(menu, title: "Precision Control", state: cfg.precisionControl, action: #selector(togglePrecision))
        addToggle(menu, title: "Freeze Cursor While Sliding", state: cfg.freezeCursor, action: #selector(toggleFreezeCursor))
        addToggle(menu, title: "Bottom Quarter Only", state: cfg.bottomQuarterOnly, action: #selector(toggleBottomQuarter))
        addToggle(menu, title: "Swap Sides (Volume on Left)", state: cfg.swapSides, action: #selector(toggleSwapSides))
        addToggle(menu, title: "3-Finger Tap Middle Click", state: cfg.threeFingerMiddleClick, action: #selector(toggleThreeFinger))

        menu.addItem(.separator())

        // Top Edge Submenu
        menu.addItem(makeSubmenuItem(title: "Top Edge") { sub in
            for action in HorizontalEdgeAction.allCases {
                let item = NSMenuItem(title: action.label, action: #selector(setTopEdge(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = action.rawValue
                item.state = (cfg.topEdgeAction == action) ? .on : .off
                sub.addItem(item)
            }
        })

        // Bottom Edge Submenu
        menu.addItem(makeSubmenuItem(title: "Bottom Edge") { sub in
            for action in HorizontalEdgeAction.allCases {
                let item = NSMenuItem(title: action.label, action: #selector(setBottomEdge(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = action.rawValue
                item.state = (cfg.bottomEdgeAction == action) ? .on : .off
                sub.addItem(item)
            }
        })

        // Corners Submenu
        menu.addItem(makeSubmenuItem(title: "Corner Double-Taps") { sub in
            self.addToggle(sub, title: "Top-Left: Mute / Unmute", state: cfg.cornerMuteEnabled, action: #selector(toggleCornerMute))
            self.addToggle(sub, title: "Top-Right: Screenshot Toolbar (⌘⇧5)", state: cfg.cornerScreenshotEnabled, action: #selector(toggleCornerScreenshot))
        })

        // Edge Width Submenu
        menu.addItem(makeSubmenuItem(title: "Edge Width") { sub in
            for width in EdgeWidth.allCases {
                let item = NSMenuItem(title: width.label, action: #selector(setEdgeWidth(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = width.rawValue
                item.state = (cfg.edgeWidth == width) ? .on : .off
                sub.addItem(item)
            }
        })

        // Haptic Strength Submenu
        menu.addItem(makeSubmenuItem(title: "Haptics") { sub in
            for strength in HapticStrength.allCases {
                let item = NSMenuItem(title: strength.label, action: #selector(setHaptics(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = strength.rawValue
                item.state = (cfg.hapticStrength == strength) ? .on : .off
                sub.addItem(item)
            }
        })

        // Hold-to-Slide Key Submenu
        menu.addItem(makeSubmenuItem(title: "Hold-to-Slide Key") { sub in
            for key in HoldKey.allCases {
                let item = NSMenuItem(title: key.label, action: #selector(setHoldKey(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = key.rawValue
                item.state = (cfg.holdKey == key) ? .on : .off
                sub.addItem(item)
            }
        })

        menu.addItem(.separator())

        if #available(macOS 13.0, *) {
            let launchOn = (SMAppService.mainApp.status == .enabled)
            addToggle(menu, title: "Launch at Login", state: launchOn, action: #selector(toggleLaunchAtLogin))
        }

        let reconnect = NSMenuItem(title: "Reconnect Trackpads", action: #selector(reconnectTrackpads), keyEquivalent: "")
        reconnect.target = self
        menu.addItem(reconnect)

        let reset = NSMenuItem(title: "Reset to Defaults", action: #selector(resetDefaults), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit EdgeSlide", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func addToggle(_ menu: NSMenu, title: String, state: Bool, action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = state ? .on : .off
        menu.addItem(item)
    }

    private func makeSubmenuItem(title: String, build: (NSMenu) -> Void) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        build(sub)
        parent.submenu = sub
        return parent
    }

    // MARK: - Actions

    @objc private func openAccessibilitySettings() {
        _ = ensureAccessibilityPermission(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleEnabled() { updateConfig { $0.enabled.toggle() } }
    @objc private func togglePrecision() { updateConfig { $0.precisionControl.toggle() } }
    @objc private func toggleFreezeCursor() { updateConfig { $0.freezeCursor.toggle() } }
    @objc private func toggleBottomQuarter() { updateConfig { $0.bottomQuarterOnly.toggle() } }
    @objc private func toggleSwapSides() { updateConfig { $0.swapSides.toggle() } }
    @objc private func toggleThreeFinger() { updateConfig { $0.threeFingerMiddleClick.toggle() } }
    @objc private func toggleCornerMute() { updateConfig { $0.cornerMuteEnabled.toggle() } }
    @objc private func toggleCornerScreenshot() { updateConfig { $0.cornerScreenshotEnabled.toggle() } }

    @objc private func togglePauseCurrentApp(_ sender: NSMenuItem) {
        guard let bundleID = sender.representedObject as? String else { return }
        updateConfig { cfg in
            if cfg.pausedBundleIDs.contains(bundleID) {
                cfg.pausedBundleIDs.remove(bundleID)
            } else {
                cfg.pausedBundleIDs.insert(bundleID)
            }
        }
    }

    @objc private func setTopEdge(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let val = HorizontalEdgeAction(rawValue: raw) else { return }
        updateConfig { $0.topEdgeAction = val }
    }

    @objc private func setBottomEdge(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let val = HorizontalEdgeAction(rawValue: raw) else { return }
        updateConfig { $0.bottomEdgeAction = val }
    }

    @objc private func setEdgeWidth(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let val = EdgeWidth(rawValue: raw) else { return }
        updateConfig { $0.edgeWidth = val }
    }

    @objc private func setHaptics(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let val = HapticStrength(rawValue: raw) else { return }
        updateConfig { $0.hapticStrength = val }
    }

    @objc private func setHoldKey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let val = HoldKey(rawValue: raw) else { return }
        updateConfig { $0.holdKey = val }
    }

    @objc private func toggleLaunchAtLogin() {
        if #available(macOS 13.0, *) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch {
                OSDHUD.shared.show(symbol: "exclamationmark.triangle", title: "Login Item Failed")
            }
        }
    }

    @objc private func reconnectTrackpads() {
        engine.reset()
        multitouch.restart()
        OSDHUD.shared.show(symbol: "arrow.clockwise", title: "Trackpads Reconnected")
    }

    @objc private func resetDefaults() {
        updateConfig { $0 = AppConfig() }
        if !SystemControls.shared.hasKeyboardBacklight {
            updateConfig { $0.bottomEdgeAction = .media }
        }
    }
}
