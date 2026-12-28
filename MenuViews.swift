// Slider rows for the menu: a title and value on one line, a full-width slider below.

import AppKit

/// Control Center style slider. Brightness fills with white; warmth shows a colour scale with a knob.
final class PillSlider: NSView {
    enum Style { case brightness, warmth }
    let style: Style
    var value: Double = 1 { didSet { needsDisplay = true; setAccessibilityValue(value) } }
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.4 } }
    /// (value, true when the mouse button is released)
    var onChange: ((Double, Bool) -> Void)?

    init(_ style: Style) {
        self.style = style
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(style == .brightness ? "Brightness" : "Warmth")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        let x = min(max(value, 0), 1) * (bounds.width - h)           // left edge of the knob
        let track = NSBezierPath(roundedRect: bounds, xRadius: h / 2, yRadius: h / 2)
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        switch style {
        case .brightness:
            NSColor.labelColor.withAlphaComponent(0.15).setFill()
            bounds.fill()
            NSColor.white.setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: x + h, height: h), xRadius: h / 2, yRadius: h / 2).fill()
        case .warmth:
            NSGradient(colors: [NSColor(red: 1, green: 0.66, blue: 0.34, alpha: 1),
                                NSColor(red: 1, green: 0.86, blue: 0.68, alpha: 1),
                                NSColor(red: 0.95, green: 0.97, blue: 1, alpha: 1)])?.draw(in: bounds, angle: 0)
        }
        NSGraphicsContext.restoreGraphicsState()
        // Outline, so the white fill stays visible on a light menu.
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: h / 2, yRadius: h / 2)
        NSColor.labelColor.withAlphaComponent(0.2).setStroke()
        edge.stroke()

        if style == .brightness {
            let conf = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [NSColor(white: 0.35, alpha: 1)]))
            if let sun = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: nil)?.withSymbolConfiguration(conf) {
                sun.draw(in: NSRect(x: (h - sun.size.width) / 2, y: (h - sun.size.height) / 2, width: sun.size.width, height: sun.size.height))
            }
        }
        let knob = NSBezierPath(ovalIn: NSRect(x: x, y: 0, width: h, height: h).insetBy(dx: 1.5, dy: 1.5))
        if style == .warmth || x > h * 0.8 {                          // keep the sun visible near 0 %
            NSColor.white.setFill()
            knob.fill()
            NSColor.black.withAlphaComponent(style == .warmth ? 0.35 : 0.15).setStroke()
            knob.lineWidth = 1
            knob.stroke()
        }
    }

    private func update(from e: NSEvent, done: Bool) {
        guard let window else { return }
        // Outside the menu, an event can belong to another window or to none (screen coordinates).
        let p = e.window === window ? e.locationInWindow
            : window.convertPoint(fromScreen: e.window?.convertPoint(toScreen: e.locationInWindow) ?? e.locationInWindow)
        let h = bounds.height
        value = min(max((convert(p, from: nil).x - h / 2) / (bounds.width - h), 0), 1)
        onChange?(value, done)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Follows the mouse until the button is released, also outside the slider and the menu.
    override func mouseDown(with e: NSEvent) {
        guard isEnabled else { return }
        update(from: e, done: false)
        while true {
            guard let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: Date(timeIntervalSinceNow: 0.25), inMode: .eventTracking, dequeue: true) else {
                if NSEvent.pressedMouseButtons & 1 == 0 {       // the release went elsewhere
                    onChange?(value, true)
                    return
                }
                continue
            }
            let done = next.type == .leftMouseUp
            update(from: next, done: done)
            if done { return }
        }
    }
}

/// Insets match the text and separators of normal menu items.
class SliderRow: NSView {
    /// Menus indent their text only when an item has a check mark.
    static var left: CGFloat = 30
    static let right: CGFloat = 16
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let slider: PillSlider

    init(_ text: String, bold: Bool, style: PillSlider.Style) {
        slider = PillSlider(style)
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 56))
        autoresizingMask = [.width]
        title.stringValue = text
        title.font = bold ? .systemFont(ofSize: 13, weight: .semibold) : .menuFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .right
        [title, detail, slider].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width - Self.left - Self.right
        let dw = min(detail.intrinsicContentSize.width + 4, w / 2)
        title.frame = NSRect(x: Self.left - 2, y: 33, width: w - dw, height: 17)
        detail.frame = NSRect(x: bounds.width - Self.right - dw + 2, y: 33, width: dw, height: 17)
        slider.frame = NSRect(x: Self.left, y: 6, width: w, height: 22)
    }
    func setDetail(_ s: String) { detail.stringValue = s; needsLayout = true }

    var menuItem: NSMenuItem {
        let it = NSMenuItem()
        it.view = self
        return it
    }
}

final class BrightnessRow: SliderRow {
    var onChange: ((Double) -> Void)?
    private var note = ""

    init(_ name: String) {
        super.init(name, bold: true, style: .brightness)
        slider.onChange = { [weak self] v, _ in
            self?.updateDetail()
            self?.onChange?(v)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(level: Double, note: String = "", enabled: Bool = true) {
        self.note = note
        slider.value = level
        slider.isEnabled = enabled
        updateDetail()
    }
    private func updateDetail() {
        setDetail(slider.isEnabled ? "\(note)\(Int((slider.value * 100).rounded()))%" : "Checking…")
    }
}

/// 4000 K (warm, left) to 6500 K (neutral, right). Applies when the mouse button is released.
final class WarmthRow: SliderRow {
    static let range = 4000.0...6500.0
    var onCommit: ((Int) -> Void)?

    init() {
        super.init("Warmth", bold: false, style: .warmth)
        slider.onChange = { [weak self] v, done in
            guard let self else { return }
            let k = Int(((Self.range.lowerBound + v * 2500) / 100).rounded()) * 100
            self.setDetail("\(k)K")
            if done { self.onCommit?(k) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ d: ExternalDisplay) {
        slider.value = (Double(d.activeCCT ?? 6500) - Self.range.lowerBound) / 2500
        setDetail(d.activeCCT.map { "\($0)K" } ?? (d.isFactory ? "Original" : "Other profile"))
    }
}
