import AppKit

final class OSDHUD {
    static let shared = OSDHUD()

    private var panel: NSPanel?
    private var iconView = NSImageView()
    private var titleLabel = NSTextField(labelWithString: "")
    private var valueLabel = NSTextField(labelWithString: "")
    private var progressTrack = NSView()
    private var progressFill = NSView()
    private var hideWorkItem: DispatchWorkItem?
    private var fillWidthConstraint: NSLayoutConstraint?

    private init() {}

    func show(symbol: String, title: String, value: Float? = nil, detail: String? = nil) {
        DispatchQueue.main.async {
            self.ensurePanel()
            guard let panel = self.panel else { return }

            let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
            self.iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(config)
            self.titleLabel.stringValue = title

            if let value = value {
                let clamped = max(0, min(1, value))
                self.valueLabel.stringValue = detail ?? "\(Int((clamped * 100).rounded()))%"
                self.progressTrack.isHidden = false
                self.fillWidthConstraint?.isActive = false
                let constraint = self.progressFill.widthAnchor.constraint(
                    equalTo: self.progressTrack.widthAnchor,
                    multiplier: CGFloat(max(0.001, clamped))
                )
                constraint.isActive = true
                self.fillWidthConstraint = constraint
            } else {
                self.valueLabel.stringValue = detail ?? ""
                self.progressTrack.isHidden = true
            }

            self.positionTopRight(panel)
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()

            self.hideWorkItem?.cancel()
            let work = DispatchWorkItem { [weak panel] in
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    panel?.animator().alphaValue = 0.0
                } completionHandler: {
                    if panel?.alphaValue == 0.0 {
                        panel?.orderOut(nil)
                    }
                }
            }
            self.hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
        }
    }

    private func ensurePanel() {
        if panel != nil { return }

        let width: CGFloat = 240
        let height: CGFloat = 68
        let rect = NSRect(x: 0, y: 0, width: width, height: height)

        let p = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let visual = NSVisualEffectView(frame: rect)
        visual.material = .hudWindow
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 14
        visual.layer?.masksToBounds = true
        visual.layer?.borderWidth = 0.5
        visual.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        p.contentView = visual

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentTintColor = .labelColor

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right

        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.wantsLayer = true
        progressTrack.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        progressTrack.layer?.cornerRadius = 3

        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressFill.wantsLayer = true
        progressFill.layer?.backgroundColor = NSColor.labelColor.cgColor
        progressFill.layer?.cornerRadius = 3
        progressTrack.addSubview(progressFill)

        visual.addSubview(iconView)
        visual.addSubview(titleLabel)
        visual.addSubview(valueLabel)
        visual.addSubview(progressTrack)

        let initialFill = progressFill.widthAnchor.constraint(equalTo: progressTrack.widthAnchor, multiplier: 0.5)
        self.fillWidthConstraint = initialFill

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: visual.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            titleLabel.topAnchor.constraint(equalTo: visual.topAnchor, constant: 16),

            valueLabel.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -16),
            valueLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),

            progressTrack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            progressTrack.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -16),
            progressTrack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            progressTrack.heightAnchor.constraint(equalToConstant: 6),

            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            initialFill
        ])

        self.panel = p
    }

    private func positionTopRight(_ panel: NSPanel) {
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else { return }
        let x = visibleFrame.maxX - panel.frame.width - 20
        let y = visibleFrame.maxY - panel.frame.height - 20
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
