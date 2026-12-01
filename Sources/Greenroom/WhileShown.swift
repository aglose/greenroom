import AppKit

/// Holds a view in the window only while it can be seen: taken out when this view or one above it is hidden, put
/// back when it shows again. For sliders and switches, and for SwiftUI views that have one.
///
/// macOS 26 draws the knob of a slider or a switch through SwiftUI's renderer, which takes about 116 MB of graphics
/// memory to do it, whatever the size of the control or of the window, and gives it back a second later. It draws
/// every one of them again each time the system says something about the screens or the power changed (the Dock
/// growing by an icon is enough), and a hidden one, or one in a closed window, as well: four sliders in panes nobody
/// had opened were 116 MB at launch and 108 MB more at each such change. One that is in no window is not drawn.
/// `--surface-check` holds the window to that.
final class WhileShown: NSView {
    let content: NSView
    private var edges: [NSLayoutConstraint] = []
    private let sizesItself: Bool

    /// `sizesItself`: this view asks for the size its content asks for, held in the window or not, as a control in
    /// a stack does. Without it the size comes from the constraints put on this view.
    init(_ content: NSView, sizesItself: Bool = true) {
        self.content = content
        self.sizesItself = sizesItself
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        edges = [content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
                 content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor)]
        if sizesItself {
            for way in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
                setContentHuggingPriority(content.contentHuggingPriority(for: way), for: way)
                setContentCompressionResistancePriority(content.contentCompressionResistancePriority(for: way), for: way)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        sizesItself ? content.intrinsicContentSize : NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    private func settle() {
        let shown = window != nil && !isHiddenOrHasHiddenAncestor
        if shown, content.superview !== self {
            addSubview(content)
            NSLayoutConstraint.activate(edges)
        } else if !shown, content.superview === self {
            content.removeFromSuperview()   // its constraints to this view go with it, and come back when it does
        } else {
            return
        }
        // Tab goes from view to view along a chain AppKit works out once, when the window first shows. A view in
        // it that is taken out and freed (the Connect screen's SwiftUI views are; a slider that is kept is not)
        // leaves the view before it leading nowhere, and Tab no longer came round the window. So the chain is
        // worked out again here, which takes a millisecond or two. Views that come and go without this (a pill
        // rebuilt, the palette) can still end it until the next time.
        window?.recalculateKeyViewLoop()
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); settle() }
    override func viewDidHide() { super.viewDidHide(); settle() }
    override func viewDidUnhide() { super.viewDidUnhide(); settle() }
}
