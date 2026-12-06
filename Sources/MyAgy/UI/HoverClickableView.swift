import AppKit

/// Pure AppKit lightweight hover + click view base class.
/// Consolidates NSTrackingArea, cursor rects, hit-tested mouseUp, and safe hover reset on hide/detach.
class HoverClickableView: NSView {
    private(set) var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    var isClickEnabled: Bool = true {
        didSet {
            if !isClickEnabled && isHovered {
                isHovered = false
                hoverStateDidChange()
            }
        }
    }

    var showsPointingHandCursor: Bool = false
    var onTap: (() -> Void)?

    override var isHidden: Bool {
        didSet {
            if isHidden && isHovered {
                isHovered = false
                hoverStateDidChange()
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil && isHovered {
            isHovered = false
            hoverStateDidChange()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        if showsPointingHandCursor && isClickEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isClickEnabled else { return }
        isHovered = true
        hoverStateDidChange()
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        hoverStateDidChange()
    }

    override func mouseUp(with event: NSEvent) {
        guard isClickEnabled else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }

    func hoverStateDidChange() {}
}
