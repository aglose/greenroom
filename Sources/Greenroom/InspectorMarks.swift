import AppKit

/// What the inspector draws on a simulator's picture besides the picked node (SimulatorView's `outlined`): the node
/// under the pointer or under the row the pointer is on, lightly, and with "show all bounds" a thin box round every
/// node seen, as Layout Inspector's layout bounds; on the Compose layer with counts on, an amber box round each node
/// recomposing now, as Layout Inspector highlights recompositions.
///
/// Two shape layers clipped to the picture, made by the view when there is first something to draw, as
/// HighlightOverlay is. A path of 500 boxes is a few hundred microseconds to make; it is made again only when the
/// boxes changed, and moved without animation when the picture moves.
final class InspectorMarks {
    /// The layer the marks are in (OffscreenCapture draws it over a screenshot).
    let root = CALayer()
    private let all = CAShapeLayer()
    private let hover = CAShapeLayer()
    private let hot = CAShapeLayer()
    private var drawn: (hover: CGRect?, all: [CGRect], hot: [CGRect], picture: CGRect, device: CGSize)?

    init(host: NSView) {
        root.masksToBounds = true
        all.fillColor = nil
        // Pink, as the difference marks are: seen on a light screen and a dark one alike, where white or black is not.
        all.strokeColor = Design.difference.withAlphaComponent(0.7).cgColor
        all.lineWidth = 1
        hover.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
        hover.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
        hover.lineWidth = 1.5
        hover.lineDashPattern = [4, 3]
        hot.fillColor = Design.warning.withAlphaComponent(0.22).cgColor
        hot.strokeColor = Design.warning.withAlphaComponent(0.9).cgColor
        hot.lineWidth = 1.5
        root.addSublayer(all)
        root.addSublayer(hot)
        root.addSublayer(hover)
        host.layer?.addSublayer(root)
    }

    /// Boxes in device pixels; `picture` is where the device's picture is drawn in the host.
    func update(hover h: CGRect?, all a: [CGRect], hot recomposing: [CGRect] = [], picture: CGRect, device: CGSize) {
        if let d = drawn, d.hover == h, d.all == a, d.hot == recomposing, d.picture == picture, d.device == device { return }
        let moved = drawn.map { $0.picture != picture || $0.device != device } ?? true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = picture
        for l in [all, hover, hot] { l.frame = root.bounds }
        func path(_ rects: [CGRect]) -> CGPath {
            let p = CGMutablePath()
            guard device.width > 0, device.height > 0 else { return p }
            let sx = picture.width / device.width, sy = picture.height / device.height
            // Half a point in, so a box at the screen's edge is seen whole.
            for q in rects { p.addRect(CGRect(x: q.minX * sx, y: q.minY * sy, width: q.width * sx, height: q.height * sy).insetBy(dx: 0.5, dy: 0.5)) }
            return p
        }
        if moved || drawn?.all != a { all.path = path(a) }
        if moved || drawn?.hover != h { hover.path = path(h.map { [$0] } ?? []) }
        if moved || drawn?.hot != recomposing { hot.path = path(recomposing) }
        CATransaction.commit()
        drawn = (h, a, recomposing, picture, device)
    }

    func remove() { root.removeFromSuperlayer() }
}
