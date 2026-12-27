import AppKit

@MainActor
enum DepartmentViews {
    static func label(_ text: String, font: NSFont = Typography.text,
                      color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    static func wrapped(_ text: String, color: NSColor = .labelColor, selectable: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: ReadingType.bodySize)
        label.textColor = color
        label.isSelectable = selectable
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    static func row(_ views: [NSView], spacing: CGFloat = Spacing.small) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    static func column(
        _ views: [NSView], spacing: CGFloat = Spacing.small, insets: NSEdgeInsets = NSEdgeInsets()
    ) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = spacing
        stack.edgeInsets = insets
        for view in views {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -insets.left - insets.right).isActive = true
        }
        return stack
    }

    static func spacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        return spacer
    }

    static func pin(_ child: NSView, in parent: NSView, inset: CGFloat = 0) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
        ])
    }

    static func line() -> NSView {
        let line = ChromeRuleView()
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    static let pause = StatusIndicator(token: "PAUSE", symbolName: "pause.fill", spokenName: "已暫停", tone: .exited)
}

@MainActor
final class DepartmentSurface: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var stroke: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat

    init(fill: NSColor? = nil, stroke: NSColor? = nil, radius: CGFloat = 0) {
        self.fill = fill
        self.stroke = stroke
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill?.cgColor
            layer?.borderColor = stroke?.cgColor
            layer?.borderWidth = stroke == nil ? 0 : 1
            layer?.cornerRadius = radius
            layer?.masksToBounds = radius > 0
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
class DepartmentButton: NSButton {
    var onPress: (() -> Void)?
    var isProminent = false {
        didSet {
            guard isProminent != oldValue else { return }
            updateProminentStyle()
        }
    }

    override var isEnabled: Bool {
        didSet {
            if isProminent && isEnabled != oldValue { updateProminentStyle() }
        }
    }

    private var spacedSymbol: String?

    init(_ title: String, symbol: String? = nil, action: (() -> Void)? = nil) {
        self.onPress = action
        super.init(frame: .zero)
        self.title = title
        target = self
        self.action = #selector(press)
        bezelStyle = .rounded
        controlSize = .small
        font = Typography.text
        imagePosition = .imageLeading
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        setAccessibilityLabel(title)
        focusRingType = .exterior
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setSpacedSymbol(_ name: String, spacing: CGFloat = 4) {
        let key = "\(name):\(spacing)"
        guard spacedSymbol != key else { return }
        spacedSymbol = key
        let source = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        guard let source else { return }
        let padded = NSImage(size: NSSize(width: source.size.width + spacing, height: source.size.height),
                             flipped: false) { _ in
            source.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        padded.isTemplate = true
        symbolConfiguration = nil
        imageHugsTitle = true
        image = padded
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        guard isProminent && isEnabled else { return size }
        return NSSize(width: size.width + 12, height: max(24, size.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        if isProminent && isEnabled {
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            TechAccent.color.withAlphaComponent(isHighlighted ? 0.22 : 0.12).setFill()
            outline.fill()
            TechAccent.color.withAlphaComponent(0.50).setStroke()
            outline.stroke()
        }
        super.draw(dirtyRect)
    }

    private func updateProminentStyle() {
        let accented = isProminent && isEnabled
        isBordered = !accented
        contentTintColor = accented ? TechAccent.text : nil
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Typography.text, .foregroundColor: accented ? TechAccent.text : NSColor.labelColor,
        ])
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    @objc private func press() { onPress?() }
}

@MainActor
final class DepartmentFocusStack: NSStackView {
    var onEscape: (() -> Void)?
    var onScrollKey: ((UInt16) -> Bool)?
    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48:
            if event.modifierFlags.contains(.shift) {
                window?.selectPreviousKeyView(self)
            } else {
                window?.selectNextKeyView(self)
            }
        case 53:
            onEscape?()
        default:
            if onScrollKey?(event.keyCode) != true { super.keyDown(with: event) }
        }
    }
}
