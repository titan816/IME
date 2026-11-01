import Cocoa
import ZhuyinEngine

/// A lightweight floating bar presenting associative phrase suggestions (聯想詞).
/// Features frosted-glass aesthetics, orientation synchronization, and keyboard navigation.
public final class AssociativeBarWindow: NSPanel {
    private let visualEffectView = NSVisualEffectView()
    private let containerStack = NSStackView()
    private let badgeLabel = NSTextField(labelWithString: "✦ 聯想")
    private let hintLabel = NSTextField(labelWithString: "⇧方向鍵 · ␣採納")
    private let itemsStack = NSStackView()
    private var pillViews: [AssociativePillView] = []
    private var currentCaretRect: NSRect = .zero

    public private(set) var candidates: [String] = []
    public private(set) var selectedIndex: Int = 0

    public var orientation: CandidateOrientation = .horizontal {
        didSet {
            guard orientation != oldValue else { return }
            applyOrientation()
            if !candidates.isEmpty {
                rebuildPills()
                updateWindowFrame()
            }
        }
    }

    public var onCandidateSelected: ((String) -> Void)?

    public init(orientation: CandidateOrientation? = nil) {
        let initialOrientation = orientation ?? HaoZhuyinPreferences.shared.candidateOrientation
        self.orientation = initialOrientation
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        animationBehavior = .none

        setupViews()
    }

    private func setupViews() {
        visualEffectView.material = .popover
        visualEffectView.state = .active
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 10
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 1.0
        visualEffectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.25).cgColor

        contentView = visualEffectView

        containerStack.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(containerStack)

        NSLayoutConstraint.activate([
            containerStack.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            containerStack.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
            containerStack.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            containerStack.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor)
        ])

        // Elegant header badge
        badgeLabel.font = NSFont.systemFont(ofSize: 11, weight: .bold)
        badgeLabel.textColor = NSColor.systemPurple
        badgeLabel.isSelectable = false
        badgeLabel.isEditable = false
        badgeLabel.alignment = .center

        // Elegant shortcut instruction hint label
        hintLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        hintLabel.textColor = NSColor.secondaryLabelColor.withAlphaComponent(0.85)
        hintLabel.isSelectable = false
        hintLabel.isEditable = false
        hintLabel.alignment = .center

        itemsStack.distribution = .fill

        containerStack.addArrangedSubview(badgeLabel)
        containerStack.addArrangedSubview(itemsStack)
        containerStack.addArrangedSubview(hintLabel)

        applyOrientation()
    }

    private func applyOrientation() {
        switch orientation {
        case .horizontal:
            containerStack.orientation = .horizontal
            containerStack.alignment = .centerY
            containerStack.spacing = 8
            containerStack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)

            itemsStack.orientation = .horizontal
            itemsStack.alignment = .centerY
            itemsStack.spacing = 5

        case .vertical:
            containerStack.orientation = .vertical
            containerStack.alignment = .leading
            containerStack.spacing = 5
            containerStack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

            itemsStack.orientation = .vertical
            itemsStack.alignment = .leading
            itemsStack.spacing = 3
        }
    }

    /// Displays the associative candidate list at the given caret rectangle.
    public func show(candidates: [String], at caretRect: NSRect) {
        guard !candidates.isEmpty else {
            hide()
            return
        }

        // Synchronize orientation with latest user preference
        let prefOrientation = HaoZhuyinPreferences.shared.candidateOrientation
        if self.orientation != prefOrientation {
            self.orientation = prefOrientation
        }

        self.currentCaretRect = caretRect
        self.candidates = candidates
        self.selectedIndex = 0

        rebuildPills()
        updateSelectionHighlight()
        updateWindowFrame()
        orderFrontRegardless()
    }

    public func hide() {
        orderOut(nil)
        candidates.removeAll()
        selectedIndex = 0
    }

    public func selectNext() {
        guard !candidates.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % candidates.count
        updateSelectionHighlight()
    }

    public func selectPrevious() {
        guard !candidates.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + candidates.count) % candidates.count
        updateSelectionHighlight()
    }

    public func selectIndex(_ index: Int) {
        guard index >= 0 && index < candidates.count else { return }
        selectedIndex = index
        updateSelectionHighlight()
    }

    public func currentCandidate() -> String? {
        guard selectedIndex >= 0 && selectedIndex < candidates.count else { return nil }
        return candidates[selectedIndex]
    }

    private func rebuildPills() {
        itemsStack.arrangedSubviews.forEach {
            itemsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        pillViews.removeAll()

        let isVert = (orientation == .vertical)
        for (i, cand) in candidates.enumerated() {
            let pill = AssociativePillView(index: i + 1, text: cand, isVertical: isVert)
            pill.onSelect = { [weak self] in
                guard let self = self else { return }
                self.selectedIndex = i
                self.onCandidateSelected?(cand)
            }
            itemsStack.addArrangedSubview(pill)
            pillViews.append(pill)
        }
    }

    private func updateSelectionHighlight() {
        for (idx, pill) in pillViews.enumerated() {
            pill.isSelected = (idx == selectedIndex)
        }
    }

    private func updateWindowFrame() {
        let targetSize = containerStack.fittingSize
        setContentSize(targetSize)

        var effectiveCaretRect = currentCaretRect
        if effectiveCaretRect.origin.x <= 10 && effectiveCaretRect.origin.y <= 10 {
            effectiveCaretRect = NSRect(origin: NSEvent.mouseLocation, size: CGSize(width: 20, height: 20))
        }

        let screenFrame = (NSScreen.screens.first { $0.frame.contains(effectiveCaretRect.origin) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        // Calculate positioning relative to effectiveCaretRect (Cocoa bottom-left coordinates)
        var origin = NSPoint(
            x: effectiveCaretRect.origin.x,
            y: effectiveCaretRect.origin.y - targetSize.height - 6
        )

        if origin.x + targetSize.width > screenFrame.maxX {
            origin.x = screenFrame.maxX - targetSize.width - 8
        }
        if origin.x < screenFrame.minX {
            origin.x = screenFrame.minX + 8
        }
        if origin.y < screenFrame.minY {
            // Flip above caret if bottom of screen clips
            origin.y = effectiveCaretRect.origin.y + effectiveCaretRect.height + 6
        }

        setFrameOrigin(origin)
    }
}

// MARK: - Pill View for Individual Associative Phrase

private final class AssociativePillView: NSView {
    private let badgeLabel = NSTextField(labelWithString: "")
    private let textLabel = NSTextField(labelWithString: "")
    private let isVertical: Bool

    var onSelect: (() -> Void)?

    var isSelected: Bool = false {
        didSet {
            updateAppearance()
        }
    }

    init(index: Int, text: String, isVertical: Bool = false) {
        self.isVertical = isVertical
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true

        badgeLabel.stringValue = "\(index)"
        badgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        badgeLabel.textColor = NSColor.secondaryLabelColor
        badgeLabel.isSelectable = false
        badgeLabel.isEditable = false
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        textLabel.stringValue = text
        textLabel.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        textLabel.textColor = NSColor.labelColor
        textLabel.isSelectable = false
        textLabel.isEditable = false
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(badgeLabel)
        addSubview(textLabel)

        if isVertical {
            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                badgeLabel.widthAnchor.constraint(equalToConstant: 16),

                textLabel.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 6),
                textLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
                textLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                textLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
                textLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),

                heightAnchor.constraint(equalToConstant: 28)
            ])
        } else {
            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

                textLabel.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 4),
                textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                textLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                textLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
                textLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),

                heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
            ])
        }

        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return bounds.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }

    private func updateAppearance() {
        if isSelected {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
            badgeLabel.textColor = NSColor.white.withAlphaComponent(0.85)
            textLabel.textColor = NSColor.white
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            badgeLabel.textColor = NSColor.secondaryLabelColor
            textLabel.textColor = NSColor.labelColor
        }
    }
}

