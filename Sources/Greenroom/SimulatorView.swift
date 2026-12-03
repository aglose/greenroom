import AppKit
import AVFoundation

/// What a person did in a simulator's view, with positions as fractions of the device's screen so the same
/// gesture can be sent to devices of other sizes.
enum SimulatorInput {
    case touch(String, CGPoint)          // down | move | up, position
    case wheel(CGPoint, CGFloat)
    case command(String)                 // back, key NAME ...
    case text(String)
}

extension Simulator {
    func perform(_ input: SimulatorInput) {
        onPerform?(input)
        let size = deviceSize
        // A path an agent laid out goes on when the person does its step (Highlights).
        highlights?.person(input, device: size)
        func px(_ f: CGPoint) -> (CGFloat, CGFloat) {
            (min(max(f.x * size.width, 0), max(size.width - 1, 0)), min(max(f.y * size.height, 0), max(size.height - 1, 0)))
        }
        switch input {
        case .touch(let kind, let f):
            guard size.width > 0 else { return }
            if kind == "down" { activity.touched() }
            let (x, y) = px(f)
            send(String(format: "touch %@ %.1f %.1f", kind, x, y))
        case .wheel(let f, let dy):
            guard size.width > 0 else { return }
            let (x, y) = px(f)
            send(String(format: "wheel %.1f %.1f %.3f", x, y, dy))
        case .command(let c):
            // Back at the end of a swipe the engine was told of finishes that swipe (the app's predictive animation
            // completes); elsewhere, a mirrored device or one the swipe was not on, it is the plain Back it was.
            if c == "back", backSwipeOpen {
                backSwipeOpen = false
                send("backgesture commit")
            } else {
                send(c)
            }
        case .text(let t): type(t)
        }
    }
}

/// Shows one simulator's screen, fitted into the view, and sends the mouse, scroll wheel and keyboard to it.
/// Positions go to the engine in device pixels, whatever size the picture is drawn at.
final class SimulatorView: NSView {
    private let display = AVSampleBufferDisplayLayer()
    private let message = NSTextField(labelWithString: "")
    private(set) var simulator: Simulator?
    private var touching = false
    private let caption = NSTextField(labelWithString: "")
    /// Where an agent says this simulator stands (`Simulator.status`), or its live agent/mute state, under the caption.
    private let statusLabel = NSTextField(labelWithString: "")
    /// Who owns this simulator, what its agent is doing, and its quick-mute/takeover state.
    struct TileBadge: Equatable {
        var harnessMark: String?
        var harnessName: String?
        var sessionTitle: String?
        var shortcut: Int?
        var agentActivity: String?
        var isDriving = false
        var isTakenOver = false
        var isGloballyPaused = false
        var canTakeOver = false
        var isAudioMuted = false
        var isAudioOff = false
    }
    var tileBadge = TileBadge() {
        didSet {
            guard tileBadge != oldValue else { return }
            updateCaption()
            updateOutline()
            updateChips()
            needsLayout = true
        }
    }
    var onToggleMute: (() -> Void)?
    var onToggleTakeOver: (() -> Void)?
    var onSwapSkin: ((String?) -> Void)?
    var onAddSkin: (() -> Void)?
    /// The session and worktree this simulator runs, for the caption's tooltip; asked only when what it names changes.
    var describe: ((Simulator) -> String?)?
    /// The device's menu asks for a new name (the window shows the sheet).
    var onRename: ((SimulatorView) -> Void)?
    /// The device's menu cleared the status: the sidebar's row shows it too.
    var onStatusCleared: (() -> Void)?
    /// Where input goes. Unset, it goes to this view's own simulator.
    var route: ((SimulatorInput, SimulatorView) -> Void)?
    /// Called when the view is clicked, before the click is sent.
    var onSelect: ((SimulatorView) -> Void)?
    /// A caption under the picture and an outline when chosen: for views shown side by side.
    var showsCaption = false { didSet { needsLayout = true } }
    var isChosen = false { didSet { updateOutline() } }
    /// Areas to point out on the picture, in device pixels: boxes (differences in content) and filled areas
    /// (differing pixels). Set by a comparison.
    var boxes: [CGRect] = [] { didSet { needsLayout = true } }
    var areas: [CGRect] = [] { didSet { needsLayout = true } }
    /// The inspector's node, outlined in the accent colour.
    var outlined: CGRect? { didSet { needsLayout = true } }
    /// The inspector's node under the pointer, outlined lightly, and every node's box with "show all bounds"
    /// (InspectorMarks). Device pixels.
    var hovered: CGRect? { didSet { if hovered != oldValue { syncInspectorMarks() } } }
    var allBounds: [CGRect] = [] { didSet { if allBounds != oldValue { syncInspectorMarks() } } }
    /// The inspector's nodes recomposing now (Compose layer, counts on).
    var hotBounds: [CGRect] = [] { didSet { if hotBounds != oldValue { syncInspectorMarks() } } }
    private var inspectorMarks: InspectorMarks?
    /// While inspecting, the pointer picks nodes and touches are not sent to the app.
    var inspecting = false { didSet { updateTracking() } }
    var onPoint: ((Int, Int) -> Void)?
    /// While inspecting: the pointer left the picture.
    var onPointLeft: (() -> Void)?
    /// While inspecting: a click, after `onPoint` (a comment is pinned to what was clicked).
    var onPick: ((Int, Int) -> Void)?
    /// Extra text at the end of the caption (the Diagnostics pane's live fps); empty for none.
    var captionExtra = "" { didSet { if captionExtra != oldValue { updateCaption(detail: false) } } }
    /// The quick sign-in this screen offers (SignInOffers), shown as a button over the screen's bottom; nil for none.
    var quickSignIn: QuickSignInButton.Model? {
        didSet {
            if (quickSignIn == nil) != (oldValue == nil) || quickSignIn?.offer != oldValue?.offer { refreshQuickSignIn() }
        }
    }
    private var quickSignInButton: QuickSignInButton?
    /// On a side-by-side canvas: the body and caption move the device, the grip at its bottom right resizes it, and
    /// the button at its top left closes it. The grid does the moving and sizing; the view reports the gesture.
    var arrangeable = false { didSet { if arrangeable != oldValue { updateTracking(); updateChips() } } }
    weak var arranger: SimulatorGrid?
    private let closeChip = CornerButton()
    private let gripChip = ChipImage()
    private let muteChip = CornerButton()
    private let takeOverChip = CornerButton()
    private var gripRect = CGRect.zero
    /// The device as it takes clicks while arranged: its body, chips and caption, not the padding around them, so a
    /// device overlapping another does not take the clicks meant for the one underneath.
    private var bodyRect = CGRect.zero
    /// A press on the body or grip: it becomes a move or a resize only once the pointer has travelled a few points,
    /// so a click (to choose the device) leaves the stage as it is.
    private var pressed: (event: NSEvent, at: CGPoint, resizing: Bool)?
    /// Whether the pointer is over this device and no device in front of it (set by the grid, which knows the order).
    var hovering = false { didSet { if hovering != oldValue { updateChips() } } }
    private enum Arranging { case move, resize }
    private var arranging: Arranging?
    private let outlineLayer = CAShapeLayer()
    /// The status bar and gesture handle over the app, and the cover of an app in the background (SystemBars.swift).
    private let barsLayer = SystemBarsLayer()
    /// What of the bars is drawn now (SystemBarsCheck).
    var barsDrawn: (status: Bool, handle: Bool) { barsLayer.drawn }
    private var clockObserver: NSObjectProtocol?
    private var shownObserver: NSObjectProtocol?
    /// Whether this view holds the bars' clock (SystemBarsClock): while it draws a status bar.
    private var usesClock = false {
        didSet { if usesClock != oldValue { SystemBarsClock.use(usesClock) } }
    }
    /// A press at the screen's left or right edge: Back once it moves inward, as Android's gesture navigation has it,
    /// or a touch after all once it goes another way. `sent`: the touch's down went to the app.
    private var edgePress: (start: CGPoint, sent: Bool)?
    private var edgeBack = false
    /// The predictive back swipe the engine was told of (`backgesture start`, apksim 0.80.0): from which edge, where the
    /// app said Back goes ("home", "activity" or "app", nil until it answers), how far it has gone (0 to 1) and when its
    /// progress was last sent.
    private var backSwipe: (right: Bool, target: String?, progress: CGFloat, sent: CFTimeInterval)?
    /// A press on a three-button bar: the button it went down on ("" between them), which acts if it lifts there.
    private var navPress: String?
    /// A press on the status bar, which is the system's: the shade comes down when it moves down, or on a click.
    private var statusPress: CGPoint?
    /// A new urgent notification over the top of the screen, and the shade (NotificationShade.swift).
    private var headsUpView: HeadsUpView?
    private var shadeView: NotificationShadeView?
    private var quickSettings = QuickSettings()
    private var notificationsObserver: NSObjectProtocol?
    /// Over a picture that stopped coming: the engine ended the screen stream and has not sent it again yet (#216).
    /// The app may well run on, and agents still see it: only this picture is old.
    private let staleNotice = NSView()
    private let staleLabel = NSTextField(labelWithString: "Picture paused · reconnecting…")
    private var pictureObserver: NSObjectProtocol?
    var staleNoticeShown: Bool { !staleNotice.isHidden }
    /// What is over the picture now, for a check.
    var headsUpShown: HeadsUpView? { headsUpView }
    var shadeShown: NotificationShadeView? { shadeView }
    var barsButtonsDrawn: Bool { barsLayer.drawnButtons }
    var barsIconsDrawn: Int { barsLayer.drawnIcons }
    /// The three-button bar's Home: the window's Home, which knows a device several apps share (Workbench `home`).
    var onHome: (() -> Void)?
    private var tracking: NSTrackingArea?
    private let boxLayer = CAShapeLayer()
    private let areaLayer = CAShapeLayer()
    // The device's body: a metal rim, a black bezel, a camera, and a ring while chosen.
    private let rimLayer = CAGradientLayer()
    private let bezelLayer = CALayer()
    private let cameraLayer = CALayer()
    private let ringLayer = CALayer()
    private let hingeLayer = CAGradientLayer()
    /// The screen while the app starts: the device's shape, softly breathing, until the first picture fades in.
    private let placeholderLayer = CALayer()
    private var waitingForFirstFrame = false
    /// The next layout moves the body to its new place and shape rather than jumping (set by the grid, and by a
    /// rotation or device change).
    var animateLayout = false
    private var morphOnce = false
    private var lastSize = CGSize.zero

    /// What an agent points out on this screen (Highlights), drawn over the picture: made when there is first
    /// something to show, as most devices never have any.
    private var highlightOverlay: HighlightOverlay?
    private var highlightObserver: NSObjectProtocol?
    private var recorderObserver: NSObjectProtocol?
    /// Asks for a keyframe when the renderer loses its decoder, so a still screen comes back too (no new frame would
    /// otherwise arrive to notice it).
    private var flushObserver: NSObjectProtocol?
    deinit {
        if let o = recorderObserver { NotificationCenter.default.removeObserver(o) }
        if let o = flushObserver { NotificationCenter.default.removeObserver(o) }
        if let o = highlightObserver { NotificationCenter.default.removeObserver(o) }
        if let o = clockObserver { NotificationCenter.default.removeObserver(o) }
        if let o = shownObserver { NotificationCenter.default.removeObserver(o) }
        if let o = notificationsObserver { NotificationCenter.default.removeObserver(o) }
        if let o = pictureObserver { NotificationCenter.default.removeObserver(o) }
        if usesClock { SystemBarsClock.use(false) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { usesClock = false } else { needsLayout = true }   // a tile off screen keeps no clock going
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        recorderObserver = NotificationCenter.default.addObserver(forName: Recorder.didChange, object: nil, queue: .main) { [weak self] _ in self?.updateCaption(detail: false) }
        highlightObserver = NotificationCenter.default.addObserver(forName: Highlights.changed, object: nil, queue: .main) { [weak self] note in
            guard let self, let sim = self.simulator, note.object as AnyObject? === sim else { return }
            self.syncHighlights()
        }
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        display.videoGravity = .resizeAspect
        display.backgroundColor = NSColor.black.cgColor
        display.masksToBounds = true
        display.cornerCurve = .continuous
        ringLayer.borderColor = Design.accent.cgColor
        ringLayer.borderWidth = 3
        ringLayer.cornerCurve = .continuous
        ringLayer.shadowColor = Design.accent.cgColor
        ringLayer.shadowOpacity = 0.45
        ringLayer.shadowRadius = 22
        ringLayer.shadowOffset = .zero
        ringLayer.opacity = 0
        rimLayer.colors = [NSColor(white: 0.62, alpha: 1), NSColor(white: 0.24, alpha: 1), NSColor(white: 0.49, alpha: 1), NSColor(white: 0.19, alpha: 1)].map(\.cgColor)
        rimLayer.locations = [0, 0.38, 0.7, 1]
        rimLayer.startPoint = CGPoint(x: 0, y: 0)
        rimLayer.endPoint = CGPoint(x: 1, y: 1)
        rimLayer.cornerCurve = .continuous
        rimLayer.shadowColor = NSColor.black.cgColor
        rimLayer.shadowOpacity = 0.85
        rimLayer.shadowRadius = 34
        rimLayer.shadowOffset = CGSize(width: 0, height: -26)
        bezelLayer.backgroundColor = NSColor(srgbRed: 0.02, green: 0.02, blue: 0.024, alpha: 1).cgColor
        bezelLayer.cornerCurve = .continuous
        cameraLayer.backgroundColor = NSColor(srgbRed: 0.02, green: 0.02, blue: 0.024, alpha: 1).cgColor
        cameraLayer.borderColor = NSColor(white: 0.12, alpha: 1).cgColor
        cameraLayer.borderWidth = 1
        hingeLayer.colors = [NSColor(white: 0, alpha: 0.45).cgColor, NSColor(white: 1, alpha: 0.07).cgColor]
        hingeLayer.startPoint = CGPoint(x: 0, y: 0.5)
        hingeLayer.endPoint = CGPoint(x: 1, y: 0.5)
        placeholderLayer.backgroundColor = NSColor(srgbRed: 0.10, green: 0.105, blue: 0.12, alpha: 1).cgColor
        placeholderLayer.cornerCurve = .continuous
        placeholderLayer.isHidden = true
        for l in [ringLayer, rimLayer, bezelLayer, placeholderLayer, display, barsLayer, hingeLayer, cameraLayer] { layer?.addSublayer(l) }
        clockObserver = NotificationCenter.default.addObserver(forName: SystemBarsClock.tick, object: nil, queue: .main) { [weak self] _ in
            self?.barsLayer.updateClock()
        }
        shownObserver = NotificationCenter.default.addObserver(forName: SystemBarsShown.changed, object: nil, queue: .main) { [weak self] _ in
            self?.needsLayout = true
        }

        message.font = .systemFont(ofSize: 15, weight: .medium)
        message.textColor = Design.mute
        message.alignment = .center
        message.translatesAutoresizingMaskIntoConstraints = false
        addSubview(message)
        staleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        staleLabel.textColor = .white
        staleLabel.alignment = .center
        staleNotice.wantsLayer = true
        staleNotice.layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.9).cgColor
        staleNotice.layer?.borderColor = NSColor(white: 1, alpha: 0.22).cgColor
        staleNotice.layer?.borderWidth = 1
        staleNotice.isHidden = true
        staleNotice.addSubview(staleLabel)
        addSubview(staleNotice)
        caption.font = .systemFont(ofSize: 12, weight: .regular)
        caption.textColor = Design.mute
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingMiddle
        addSubview(caption)
        statusLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        statusLabel.textColor = Design.accent
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.wantsLayer = true
        statusLabel.layer?.cornerRadius = 9
        statusLabel.layer?.backgroundColor = Design.accent.withAlphaComponent(0.14).cgColor
        statusLabel.isHidden = true
        addSubview(statusLabel)
        for chip in [closeChip, gripChip, muteChip, takeOverChip] as [NSView] {
            chip.wantsLayer = true
            chip.layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.17, blue: 0.19, alpha: 0.96).cgColor
            chip.layer?.cornerRadius = Self.chip / 2
            chip.layer?.borderWidth = 1
            chip.layer?.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
            chip.alphaValue = 0
            chip.isHidden = true
            addSubview(chip)
        }
        let small = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
        closeChip.isBordered = false
        closeChip.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")?.withSymbolConfiguration(small)
        closeChip.contentTintColor = Design.ink
        closeChip.target = self
        closeChip.action = #selector(closeClicked)
        closeChip.setAccessibilityLabel("Close this simulator")
        let chipSym = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        muteChip.isBordered = false
        muteChip.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Mute audio")?.withSymbolConfiguration(chipSym)
        muteChip.contentTintColor = Design.ink
        muteChip.target = self
        muteChip.action = #selector(muteClicked)
        muteChip.setAccessibilityLabel("Mute or unmute this simulator")
        takeOverChip.isBordered = false
        takeOverChip.image = NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: "Take over from agent")?.withSymbolConfiguration(chipSym)
        takeOverChip.contentTintColor = Design.ink
        takeOverChip.target = self
        takeOverChip.action = #selector(takeOverClicked)
        takeOverChip.setAccessibilityLabel("Take over or hand back this simulator's agent")
        gripChip.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: "Resize")?.withSymbolConfiguration(small)
        gripChip.contentTintColor = Design.ink
        gripChip.imageScaling = .scaleNone
        areaLayer.fillColor = NSColor.systemPink.withAlphaComponent(0.28).cgColor
        boxLayer.fillColor = NSColor.systemOrange.withAlphaComponent(0.12).cgColor
        boxLayer.strokeColor = NSColor.systemOrange.cgColor
        boxLayer.lineWidth = 2
        outlineLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        outlineLayer.strokeColor = NSColor.controlAccentColor.cgColor
        outlineLayer.lineWidth = 2
        layer?.addSublayer(outlineLayer)
        layer?.addSublayer(areaLayer)
        layer?.addSublayer(boxLayer)
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    func show(_ sim: Simulator?, placeholder: String = "") {
        if sim !== simulator { quickSignIn = nil; showHome(nil) }
        simulator?.onSample = nil
        simulator?.onSize = nil
        simulator?.onBars = nil
        simulator = sim
        sim?.onBars = { [weak self] _ in self?.needsLayout = true }
        edgePress = nil
        edgeBack = false
        endBackSwipe(go: nil)
        navPress = nil
        statusPress = nil
        closeShade()
        headsUpView?.removeFromSuperview()
        headsUpView = nil
        if let o = notificationsObserver { NotificationCenter.default.removeObserver(o); notificationsObserver = nil }
        if let o = pictureObserver { NotificationCenter.default.removeObserver(o); pictureObserver = nil }
        if let sim {
            pictureObserver = NotificationCenter.default.addObserver(forName: Simulator.pictureChanged, object: sim, queue: .main) { [weak self] _ in
                self?.updateStaleNotice()
            }
        }
        updateStaleNotice()
        if let sim {
            notificationsObserver = NotificationCenter.default.addObserver(forName: Simulator.notificationsChanged, object: sim, queue: .main) { [weak self] note in
                self?.notificationsChanged(popped: note.userInfo?["headsUp"] as? DeviceNotification)
            }
        }
        barsLayer.showIcons(sim?.notifications.compactMap(\.icon) ?? [])
        display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        if let o = flushObserver { NotificationCenter.default.removeObserver(o); flushObserver = nil }
        if let sim {
            let renderer = display.sampleBufferRenderer
            flushObserver = NotificationCenter.default.addObserver(
                forName: AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification,
                object: renderer, queue: nil) { [weak sim] _ in
                if renderer.requiresFlushToResumeDecoding { sim?.requestKeyframe() }
            }
        }
        message.stringValue = sim == nil ? placeholder : Self.comingMessage(sim!)
        lastSize = .zero
        guard let sim else { placeholderLayer.isHidden = true; return }
        waitingForFirstFrame = true
        CATransaction.begin(); CATransaction.setDisableActions(true)
        display.opacity = 0
        placeholderLayer.isHidden = false
        placeholderLayer.opacity = 1
        CATransaction.commit()
        if !Design.reduceMotion {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.55
            breathe.duration = 1.1
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            placeholderLayer.add(breathe, forKey: "breathe")
        }
        let renderer = display.sampleBufferRenderer
        // After a flush the renderer can only start again from a keyframe: frames that depend on an earlier one are
        // dropped until it comes, instead of failing the renderer again.
        var awaitingKeyframe = false
        sim.onSample = { [weak self, weak sim] sample in
            // A renderer stops decoding when the system takes its decoder away (the display slept, the GPU changed)
            // without ever failing: it then accepts every frame and shows none, and the picture freezes. Either way
            // it needs a flush and a keyframe.
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
                awaitingKeyframe = true
                sim?.requestKeyframe()
            }
            if awaitingKeyframe {
                guard VideoDecoder.isKeyframe(sample) else { return }
                awaitingKeyframe = false
            }
            renderer.enqueue(sample)
            DispatchQueue.main.async {
                guard let self else { return }
                if !self.message.stringValue.isEmpty { self.message.stringValue = "" }
                if self.waitingForFirstFrame { self.firstFrameArrived() }
            }
        }
        sim.onSize = { [weak self] size in
            guard let self else { return }
            // A rotation or a device change: the body turns into its new shape instead of jumping.
            if self.lastSize.width > 0, size != self.lastSize { self.morphOnce = true }
            self.needsLayout = true
            self.updateCaption()
        }
        updateCaption()
        sim.requestKeyframe()
        sim.send("redraw")
        needsLayout = true
        window?.makeFirstResponder(self)
    }

    /// What stands over the picture of a simulator that is on its way: nothing once it runs.
    static func comingMessage(_ sim: Simulator) -> String {
        sim.state == .starting ? "Starting \(sim.name)…" : sim.state == .restarting ? "\(sim.name) is restarting…" : ""
    }

    func setMessage(_ text: String) { message.stringValue = text }

    /// The old picture dims under the notice, so it does not pass for the app as it is: on a dark app the notice
    /// alone was easy to miss. One that has not shown its first frame keeps the placeholder's fade.
    private func updateStaleNotice() {
        let stopped = simulator?.pictureStopped == true
        staleNotice.isHidden = !stopped
        if !waitingForFirstFrame { display.opacity = stopped ? 0.4 : 1 }
        needsLayout = true
    }

    /// The first picture cross-fades over the breathing placeholder.
    private func firstFrameArrived() {
        waitingForFirstFrame = false
        needsLayout = true   // the bars, which wait for the app's first picture
        let d = Design.reduceMotion ? 0.12 : 0.22 * Design.slow
        CATransaction.begin()
        CATransaction.setAnimationDuration(d)
        CATransaction.setCompletionBlock { [weak self] in
            self?.placeholderLayer.removeAnimation(forKey: "breathe")
            self?.placeholderLayer.isHidden = true
        }
        display.opacity = 1
        placeholderLayer.opacity = 0
        CATransaction.commit()
    }

    /// The device's size, or before its first picture, the size its kind of device usually has, so the body can
    /// stand on the stage while the app starts.
    private var effectiveSize: CGSize { simulator?.shape.size ?? .zero }

    /// A ring that fades at a device position: where an agent touched, so the person can follow it.
    func flashTouch(deviceX: Int, deviceY: Int) {
        guard let size = simulator?.deviceSize, size.width > 0, let host = layer else { return }
        let r = pictureRect
        let p = CGPoint(x: r.minX + CGFloat(deviceX) / size.width * r.width, y: r.minY + CGFloat(deviceY) / size.height * r.height)
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -16, y: -16, width: 32, height: 32), transform: nil)
        ring.position = p
        ring.fillColor = NSColor.systemPink.withAlphaComponent(0.35).cgColor
        ring.strokeColor = NSColor.systemPink.cgColor
        ring.lineWidth = 2
        host.addSublayer(ring)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.4
        grow.toValue = 1.5
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.6
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(group, forKey: "touch")
        CATransaction.commit()
    }

    /// What kind of body the device is drawn in.
    private var body: DeviceShape.Body { simulator?.shape.body ?? .phone }

    private var kindName: String {
        if let i = simulator?.options.firstIndex(of: "--device"), let d = simulator?.options.dropFirst(i + 1).first {
            return Workbench.title(d)
        }
        switch body {
        case .phone: return "Phone"
        case .fold: return "Foldable"
        case .watch: return "Watch"
        case .flat: return "Tablet"
        }
    }

    var isWatch: Bool { body == .watch }

    /// The caption says who the simulator is: the name it was given, else the branch or pull request it runs, else
    /// its APK; then the rest of those and the kind of device. The size in pixels is not in it (the tooltip has it):
    /// it took the room of what tells two sessions' simulators apart. `detail` is false when only the recording dot
    /// or the extra text changed, so the tooltip, which asks which session this is, is not made again each time.
    func updateCaption(detail: Bool = true) {
        guard let sim = simulator else {
            caption.attributedStringValue = NSAttributedString(); caption.toolTip = nil
            statusLabel.stringValue = ""; statusLabel.toolTip = nil; statusLabel.isHidden = true
            return
        }
        let text = NSMutableAttributedString()
        if Recorder.isRecording(sim) {
            text.append(NSAttributedString(string: "●  ", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Design.record]))
        }
        if let mark = tileBadge.harnessMark, sim.givenName == nil, sim.cellLabel == nil {
            let markColor: NSColor = tileBadge.isTakenOver || tileBadge.isGloballyPaused ? Design.warning : (tileBadge.isDriving ? Design.agent : Design.accent)
            text.append(NSAttributedString(string: "[\(mark)] ", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold), .foregroundColor: markColor]))
        }
        let first: String
        var rest: [String]
        if let cell = sim.cellLabel {
            // A matrix wall's cell: the kind of device is one of the things its cells differ in.
            first = kindName
            rest = [cell]
        } else {
            let runs = tileBadge.sessionTitle ?? sim.displayLabel ?? sim.name
            first = sim.givenName ?? runs
            rest = (sim.givenName == nil ? [] : [sim.displayLabel ?? sim.name]) + (tileBadge.shortcut.map { ["⌘\($0)"] } ?? []) + [kindName]
        }
        if !captionExtra.isEmpty { rest.append(captionExtra) }
        // On a device several apps share: which of them this is, or that none is in front.
        if let device = SharedDevice.of(sim) {
            let count = "\(device.apps.count) apps"
            if device.alone { rest.append("home screen") }
            else { rest.append(device.showsHome ? "home screen of \(count)" : (device.app(of: sim).map { "\($0.label), one of \(count)" } ?? count)) }
        }
        text.append(NSAttributedString(string: first, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Design.ink]))
        text.append(NSAttributedString(string: "   " + rest.joined(separator: " · "), attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: Design.mute]))
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.lineBreakMode = .byTruncatingMiddle
        text.addAttribute(.paragraphStyle, value: centred, range: NSRange(location: 0, length: text.length))
        caption.attributedStringValue = text
        let status: String
        let statusTone: NSColor
        if let explicit = sim.status, !explicit.isEmpty {
            status = explicit
            statusTone = Design.accent
        } else if tileBadge.isTakenOver {
            status = "You have control (agent paused)" + (tileBadge.isAudioMuted ? " · Muted" : "")
            statusTone = Design.warning
        } else if tileBadge.isGloballyPaused {
            status = "Agents paused" + (tileBadge.isAudioMuted ? " · Muted" : "")
            statusTone = Design.warning
        } else if let act = tileBadge.agentActivity, !act.isEmpty {
            let prefix = tileBadge.harnessName.map { "\($0): " } ?? ""
            status = prefix + act + (tileBadge.isAudioMuted ? " · Muted" : "")
            statusTone = tileBadge.isDriving ? Design.agent : Design.mute
        } else if tileBadge.isDriving {
            status = "\(tileBadge.harnessName ?? "Agent") is driving" + (tileBadge.isAudioMuted ? " · Muted" : "")
            statusTone = Design.agent
        } else if tileBadge.isAudioMuted {
            status = tileBadge.isAudioOff ? "Audio off" : "Muted"
            statusTone = Design.warning
        } else {
            status = ""
            statusTone = Design.accent
        }
        if statusLabel.stringValue != status || statusLabel.isHidden != status.isEmpty || statusLabel.textColor != statusTone {
            statusLabel.stringValue = status
            statusLabel.textColor = statusTone
            statusLabel.layer?.backgroundColor = statusTone.withAlphaComponent(0.14).cgColor
            statusLabel.isHidden = status.isEmpty
            needsLayout = true
        }
        guard detail else { return }
        let size = sim.deviceSize
        var lines = [sim.givenName, sim.displayLabel, sim.commit.map { "Commit \($0)" }, sim.status, describe?(sim)].compactMap { $0 }
        if let act = tileBadge.agentActivity { lines.append("Agent: \(act)") }
        if tileBadge.isTakenOver { lines.append("You have control (agent paused)") }
        if tileBadge.isAudioMuted { lines.append(tileBadge.isAudioOff ? "Audio off (--audio off)" : "Audio muted") }
        lines.append(size.width > 0 ? "\(kindName) · \(Int(size.width))×\(Int(size.height))" : kindName)
        lines.append((sim.apk.path as NSString).abbreviatingWithTildeInPath)
        caption.toolTip = lines.joined(separator: "\n")
        statusLabel.toolTip = status.isEmpty ? nil : status
    }

    /// The caption as a person reads it, and the status under it (for the checks).
    var captionText: String { caption.stringValue }
    var statusText: String { statusLabel.isHidden ? "" : statusLabel.stringValue }
    /// The caption's tooltip (for the checks).
    var captionTip: String { caption.toolTip ?? "" }
    /// Which of the corner's buttons are shown now: close, and the resize grip (for the checks).
    var cornerButtons: (close: Bool, grip: Bool) { (!closeChip.isHidden, !gripChip.isHidden) }

    private func updateOutline() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Design.arrive)
        let color: NSColor
        let opacity: Float
        if isChosen && showsCaption && simulator != nil {
            color = tileBadge.isTakenOver ? Design.warning : Design.accent
            opacity = 1
        } else if simulator != nil && tileBadge.isTakenOver {
            color = Design.warning
            opacity = 0.75
        } else if simulator != nil && tileBadge.isDriving && showsCaption {
            color = Design.agent
            opacity = 0.72
        } else {
            color = Design.accent
            opacity = 0
        }
        ringLayer.borderColor = color.cgColor
        ringLayer.shadowColor = color.cgColor
        ringLayer.opacity = opacity
        CATransaction.commit()
    }

    private func emit(_ input: SimulatorInput) {
        // Under a home screen the app is in the background: nothing the person does on the tile is its to take.
        if homeView != nil { return }
        if let route { route(input, self) } else { simulator?.perform(input) }
    }

    /// The home screen of a device several apps share, over the picture while none of them is in front (SharedDevice).
    private var homeView: HomeScreenView?
    var homeShown: HomeScreenView? { homeView }

    /// Lays the device's home screen over the picture, or takes it off (nil, or a device with an app in front).
    func showHome(_ device: SharedDevice?) {
        defer { updateCaption(detail: false) }   // it says which app of the device is in front, or that none is
        if device?.showsHome == true { closeShade() }   // the home screen, not the app, is under the shade now
        guard let device, device.showsHome else {
            homeView?.removeFromSuperview()
            homeView = nil
            return
        }
        let view = homeView ?? HomeScreenView(frame: pictureRect)
        if homeView == nil {
            addSubview(view, positioned: .below, relativeTo: closeChip)
            homeView = view
            needsLayout = true
        }
        view.onOpen = { [weak device] app in device?.open(app) }
        view.onPress = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
            self.onSelect?(self)
            if self.arrangeable { self.arranger?.raise(self) }
        }
        view.show(device)
    }

    /// Where the picture is drawn: the device's shape fitted into the view with a margin.
    private var pictureRect: CGRect {
        let size = effectiveSize
        var area = bounds.insetBy(dx: 28, dy: 24)
        area.size.height -= 30   // the caption
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return area }
        // First fit, then take the body's bezel and rim off the space and fit again.
        let first = min(area.width / size.width, area.height / size.height)
        let edge = 2 * (bezel(forShortSide: min(size.width, size.height) * first) + 3)
        let scale = max(0.01, min((area.width - edge) / size.width, (area.height - edge) / size.height))
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w.rounded(), height: h.rounded())
    }

    private func bezel(forShortSide side: CGFloat) -> CGFloat {
        switch body {
        case .watch: return max(8, side * 0.055)
        case .flat: return max(6, side * 0.018)
        default: return min(12, max(6, side * 0.028))
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        let size0 = simulator?.deviceSize ?? .zero
        if (animateLayout || morphOnce) && !Design.reduceMotion {
            CATransaction.setAnimationDuration(Design.move)
            CATransaction.setAnimationTimingFunction(Design.moveTiming())
        } else {
            CATransaction.setDisableActions(true)
        }
        morphOnce = false
        if size0.width > 0 { lastSize = size0 }
        // A flipped, layer-backed view's sublayers use its flipped coordinates.
        let r = pictureRect
        display.frame = r
        let hasDevice = simulator != nil
        let b = bezel(forShortSide: min(r.width, r.height))
        let screenR = simulator?.shape.screenRadius(short: min(r.width, r.height)) ?? 0
        display.cornerRadius = screenR
        placeholderLayer.frame = r
        placeholderLayer.cornerRadius = screenR
        homeView?.frame = r
        homeView?.cornerRadius = screenR
        let bezelRect = r.insetBy(dx: -b, dy: -b)
        bezelLayer.frame = bezelRect
        bezelLayer.cornerRadius = body == .watch ? bezelRect.width / 2 : screenR + b
        let rimRect = bezelRect.insetBy(dx: -3, dy: -3)
        rimLayer.frame = rimRect
        rimLayer.cornerRadius = body == .watch ? rimRect.width / 2 : screenR + b + 3
        rimLayer.shadowPath = CGPath.rounded(CGRect(origin: .zero, size: rimRect.size), radius: rimLayer.cornerRadius)
        let ringRect = rimRect.insetBy(dx: -3, dy: -3)
        ringLayer.frame = ringRect
        ringLayer.cornerRadius = rimLayer.cornerRadius + 3
        let cam = max(8, min(14, min(r.width, r.height) * 0.044))
        switch body {
        case .phone:
            if r.width > r.height {
                cameraLayer.frame = CGRect(x: r.minX + cam * 0.9, y: r.midY - cam / 2, width: cam, height: cam)
            } else {
                cameraLayer.frame = CGRect(x: r.midX - cam / 2, y: r.minY + cam * 0.9, width: cam, height: cam)
            }
        case .fold: cameraLayer.frame = CGRect(x: r.maxX - cam * 2.6, y: r.minY + cam * 1.1, width: cam, height: cam)
        default: cameraLayer.frame = .zero
        }
        cameraLayer.cornerRadius = cam / 2
        hingeLayer.frame = body == .fold ? CGRect(x: r.midX - 1, y: r.minY, width: 2, height: r.height) : .zero
        for l in [rimLayer, bezelLayer, cameraLayer, hingeLayer, display] as [CALayer] { l.isHidden = !hasDevice }
        barsLayer.frame = r
        barsLayer.cornerRadius = screenR
        let bars = waitingForFirstFrame ? nil : SystemBarsShown.filter(simulator?.bars)
        barsLayer.show(bars, size: r.size, device: simulator?.deviceSize ?? .zero, name: simulator?.effectiveLabel ?? "",
                       scale: window?.backingScaleFactor ?? 2)
        usesClock = (bars?.status ?? 0) > 0 && window != nil
        shadeView?.frame = r
        shadeView?.layer?.cornerRadius = screenR
        if let h = headsUpView {
            let u = ShadeStyle.unit(r.width), top = r.minY + CGFloat(simulator?.bars?.status ?? 0) * (size0.width > 0 ? r.width / size0.width : 0) + 6 * u
            h.frame = NSRect(x: r.minX + 8 * u, y: top, width: r.width - 16 * u, height: h.frame.height)
            h.frame.size.height = h.fittingSize.height
        }
        // The marks, from device pixels to where the picture is drawn.
        let size = simulator?.deviceSize ?? .zero
        func path(_ rects: [CGRect]) -> CGPath {
            let p = CGMutablePath()
            guard size.width > 0, size.height > 0 else { return p }
            let sx = r.width / size.width, sy = r.height / size.height
            for q in rects { p.addRect(CGRect(x: r.minX + q.minX * sx, y: r.minY + q.minY * sy, width: q.width * sx, height: q.height * sy)) }
            return p
        }
        areaLayer.frame = bounds
        boxLayer.frame = bounds
        outlineLayer.frame = bounds
        outlineLayer.path = path(outlined.map { [$0] } ?? [])
        areaLayer.path = path(areas)
        boxLayer.path = path(boxes)
        CATransaction.commit()
        // The caption reaches a little past the body on each side, not to the frame's edge: frames stand closer than
        // their padding once an arrangement is made smaller, and two captions then ran into each other.
        if !staleNotice.isHidden {
            // In the middle of the dimmed picture, as narrow as its words.
            let text = staleLabel.intrinsicContentSize
            let w = min(text.width.rounded(.up) + 32, r.width - 16), h: CGFloat = 32
            staleNotice.frame = CGRect(x: (r.midX - w / 2).rounded(), y: (r.midY - h / 2).rounded(), width: w, height: h)
            staleNotice.layer?.cornerRadius = h / 2
            staleLabel.frame = CGRect(x: 16, y: ((h - text.height) / 2).rounded(), width: w - 32, height: text.height)
        }
        caption.frame = CGRect(x: 16, y: rimRect.maxY + 12, width: max(bounds.width - 32, 0), height: 18)
        caption.isHidden = !hasDevice
        // The status under it, as wide as its words: in the padding the frame already has below the caption.
        let statusWidth = min(ceil(statusLabel.attributedStringValue.size().width) + 22, max(bounds.width - 32, 0))
        statusLabel.frame = CGRect(x: ((bounds.width - statusWidth) / 2).rounded(), y: caption.frame.maxY + 3, width: statusWidth, height: 18)
        // The chips sit just outside the body's corners; none takes a click on the screen itself.
        closeChip.frame = CGRect(x: rimRect.minX + 3 - Self.chip / 2, y: rimRect.minY + 3 - Self.chip / 2, width: Self.chip, height: Self.chip)
        muteChip.frame = CGRect(x: rimRect.maxX - 3 - Self.chip / 2, y: rimRect.minY + 3 - Self.chip / 2, width: Self.chip, height: Self.chip)
        takeOverChip.frame = CGRect(x: muteChip.frame.minX - Self.chip - 4, y: muteChip.frame.minY, width: Self.chip, height: Self.chip)
        gripChip.frame = CGRect(x: rimRect.maxX - 3 - Self.chip / 2, y: rimRect.maxY - 3 - Self.chip / 2, width: Self.chip, height: Self.chip)
        gripRect = gripChip.frame.insetBy(dx: -6, dy: -6)
        closeChip.blocked = r
        muteChip.blocked = r
        takeOverChip.blocked = r
        bodyRect = rimRect.union(closeChip.frame).union(muteChip.frame).union(takeOverChip.frame).union(gripRect).union(caption.frame)
        if !statusLabel.isHidden { bodyRect = bodyRect.union(statusLabel.frame) }
        placeQuickSignIn()
        updateOutline()
        updateChips()
        syncHighlights()
        syncInspectorMarks()
    }

    // MARK: Drawn off screen

    /// What a check's picture drawn off screen needs (OffscreenCapture: the screen is locked, and the window server
    /// gives no picture of the window): where the device's picture is, and its corners' radius, in this view.
    var offscreenPicture: (rect: CGRect, radius: CGFloat) {
        let r = pictureRect
        return (r, simulator?.shape.screenRadius(short: min(r.width, r.height)) ?? 0)
    }

    /// Hides the device's picture, which a video layer draws and Core Animation cannot draw off screen, and with
    /// `body` the rest of the device too, so that only what is over the picture is drawn; `restore` puts each back as
    /// it was.
    func offscreenHide(body: Bool) {
        let parts: [CALayer] = body ? [rimLayer, bezelLayer, ringLayer, hingeLayer, display, placeholderLayer] : [display, placeholderLayer]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in parts where offscreenHidden[ObjectIdentifier(l)] == nil {
            offscreenHidden[ObjectIdentifier(l)] = (l, l.isHidden)
            l.isHidden = true
        }
        CATransaction.commit()
    }

    func offscreenRestore() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (_, was) in offscreenHidden { was.layer.isHidden = was.hidden }
        offscreenHidden = [:]
        CATransaction.commit()
    }
    private var offscreenHidden: [ObjectIdentifier: (layer: CALayer, hidden: Bool)] = [:]

    /// The layers drawn over the picture: the inspector's outline, its hover and recomposing boxes, a comparison's
    /// boxes and areas, an agent's marks. Drawing the whole view again over a screenshot would draw it white.
    var offscreenMarks: [CALayer] {
        [barsLayer, outlineLayer, areaLayer, boxLayer] + [inspectorMarks?.root, highlightOverlay?.root, headsUpView?.layer, shadeView?.layer].compactMap { $0 }
    }

    private func syncInspectorMarks() {
        guard inspectorMarks != nil || hovered != nil || !allBounds.isEmpty || !hotBounds.isEmpty else { return }
        let marks = inspectorMarks ?? InspectorMarks(host: self)
        inspectorMarks = marks
        marks.update(hover: hovered, all: allBounds, hot: hotBounds, picture: pictureRect, device: simulator?.deviceSize ?? .zero)
    }

    /// Draws what an agent points out where the picture is now. Called when the marks change (several times a
    /// second while one follows a scroll) and when the view is laid out.
    private func syncHighlights() {
        let model = simulator?.highlights
        guard highlightOverlay != nil || model?.isShowing == true else { return }
        let overlay = highlightOverlay ?? HighlightOverlay(host: self)
        highlightOverlay = overlay
        let r = pictureRect
        overlay.update(model, HighlightOverlay.Place(picture: r, device: simulator?.deviceSize ?? .zero,
                                                     radius: simulator?.shape.screenRadius(short: min(r.width, r.height)) ?? 0, bounds: bounds))
    }

    /// The overlay, for a check that looks at where it drew.
    var highlightsDrawn: HighlightOverlay? { highlightOverlay }

    private static let chip: CGFloat = 22

    /// Shows, updates or takes away the quick sign-in button.
    func refreshQuickSignIn() {
        guard let m = quickSignIn, simulator != nil else {
            if let b = quickSignInButton {
                quickSignInButton = nil
                Design.animate(Design.snap, { b.animator().alphaValue = 0 }, done: { b.removeFromSuperview() })
            }
            return
        }
        let b = quickSignInButton ?? {
            let b = QuickSignInButton(frame: .zero)
            b.alphaValue = 0
            addSubview(b)
            quickSignInButton = b
            Design.animate(Design.arrive, { b.animator().alphaValue = 1 })
            return b
        }()
        b.set(m)
        placeQuickSignIn()
    }

    /// Centred near the bottom of the screen, above the app's navigation bar.
    private func placeQuickSignIn() {
        guard let b = quickSignInButton else { return }
        let r = pictureRect
        let size = b.fittingSize
        let w = min(size.width, r.width - 24)
        b.frame = CGRect(x: (r.midX - w / 2).rounded(), y: (r.maxY - size.height - max(16, r.height * 0.06)).rounded(), width: w, height: size.height)
    }

    /// Corner chips: close on hover, and resize on hover while arrangeable; audio mute and per-session agent takeover
    /// on hover, and pinned visible whenever muted, taken over, or actively driven by an agent. Close was shown only
    /// while arrangeable, as resize is: a simulator alone on the stage then had no close button on it at all.
    private func updateChips() {
        let hasSim = simulator != nil
        let arrangeOn = arrangeable && hasSim && (hovering || arranging != nil)
        // Called from every layout. Giving a chip its image again asks for another layout, so a pass that changed
        // nothing here must touch nothing: it did, and the view laid itself out without end, 30% to 90% of a core with
        // the screen still (the inspector's measurement found it).
        let state = ChipState(label: simulator?.effectiveLabel, arrangeOn: arrangeOn, hovering: hovering, badge: tileBadge)
        guard state != chipsApplied else { return }
        chipsApplied = state
        closeChip.toolTip = simulator.map { "Close \($0.effectiveLabel)" }
        gripChip.toolTip = "Drag to resize"
        let closeOn = hasSim && (hovering || arranging != nil)
        if closeOn { closeChip.isHidden = false }
        Design.animate(Design.snap, { self.closeChip.animator().alphaValue = closeOn ? 1 : 0 }, done: {
            if !(self.simulator != nil && (self.hovering || self.arranging != nil)) { self.closeChip.isHidden = true }
        })
        if arrangeOn { gripChip.isHidden = false }
        Design.animate(Design.snap, { self.gripChip.animator().alphaValue = arrangeOn ? 1 : 0 }, done: {
            if !(self.arrangeable && self.simulator != nil && (self.hovering || self.arranging != nil)) { self.gripChip.isHidden = true }
        })

        let chipSym = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        let muteOn = hasSim && (hovering || tileBadge.isAudioMuted)
        let muted = tileBadge.isAudioMuted
        muteChip.image = NSImage(systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                 accessibilityDescription: muted ? "Unmute audio" : "Mute audio")?.withSymbolConfiguration(chipSym)
        muteChip.contentTintColor = muted ? Design.warning : Design.ink
        muteChip.layer?.backgroundColor = (muted ? Design.warning.withAlphaComponent(0.22) : NSColor(srgbRed: 0.16, green: 0.17, blue: 0.19, alpha: 0.96)).cgColor
        muteChip.layer?.borderColor = (muted ? Design.warning.withAlphaComponent(0.55) : NSColor(white: 1, alpha: 0.16)).cgColor
        muteChip.toolTip = tileBadge.isAudioOff ? "Audio disabled at launch (--audio off)" : (muted ? "Unmute simulator audio" : "Mute simulator audio")
        if muteOn { muteChip.isHidden = false }
        Design.animate(Design.snap, { self.muteChip.animator().alphaValue = muteOn ? 1 : 0 }, done: {
            if !(self.simulator != nil && (self.hovering || self.tileBadge.isAudioMuted)) { self.muteChip.isHidden = true }
        })

        let takeOn = hasSim && tileBadge.canTakeOver && (hovering || tileBadge.isTakenOver || tileBadge.isDriving)
        let taken = tileBadge.isTakenOver
        let driving = tileBadge.isDriving && !taken
        takeOverChip.image = NSImage(systemSymbolName: taken ? "play.fill" : "hand.raised.fill",
                                     accessibilityDescription: taken ? "Hand back to agent" : "Take over from agent")?.withSymbolConfiguration(chipSym)
        takeOverChip.contentTintColor = taken ? Design.warning : Design.ink
        takeOverChip.layer?.backgroundColor = (taken
            ? Design.warning.withAlphaComponent(0.24)
            : (driving ? Design.agent.withAlphaComponent(0.88) : NSColor(srgbRed: 0.16, green: 0.17, blue: 0.19, alpha: 0.96))).cgColor
        takeOverChip.layer?.borderColor = (taken
            ? Design.warning.withAlphaComponent(0.6)
            : (driving ? Design.agent.withAlphaComponent(0.95) : NSColor(white: 1, alpha: 0.16))).cgColor
        takeOverChip.toolTip = taken
            ? "Hand Back: let \(tileBadge.harnessName ?? "the agent") act on this simulator again"
            : "Take Over: pause \(tileBadge.harnessName ?? "the agent") on this simulator"
        if takeOn { takeOverChip.isHidden = false }
        Design.animate(Design.snap, { self.takeOverChip.animator().alphaValue = takeOn ? 1 : 0 }, done: {
            if !(self.simulator != nil && self.tileBadge.canTakeOver && (self.hovering || self.tileBadge.isTakenOver || self.tileBadge.isDriving)) {
                self.takeOverChip.isHidden = true
            }
        })
    }

    /// What the chips were last made from.
    private struct ChipState: Equatable {
        var label: String?
        var arrangeOn: Bool, hovering: Bool
        var badge: TileBadge
    }
    private var chipsApplied: ChipState?

    @objc private func closeClicked() {
        if let sim = simulator { arranger?.close(sim) }
    }

    @objc private func muteClicked() { onToggleMute?() }

    @objc private func takeOverClicked() { onToggleTakeOver?() }

    @objc private func skinMenuClicked(_ sender: NSMenuItem) {
        onSwapSkin?(sender.representedObject as? String)
    }

    @objc private func addSkinMenuClicked() { onAddSkin?() }

    @objc private func tidyClicked() { arranger?.tidy() }
    @objc private func fitClicked() { arranger?.zoomToFit() }
    @objc private func spreadClicked() { arranger?.spread() }
    @objc private func renameClicked() { onRename?(self) }
    @objc private func clearStatusClicked() {
        simulator?.status = nil
        updateCaption()
        onStatusCleared?()
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { simulator != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? {
        guard let sim = simulator else { return nil }
        return ([kindName, sim.effectiveLabel] + (sim.status.map { [$0] } ?? [])).joined(separator: ", ")
    }

    /// What a drag does, for VoiceOver and Full Keyboard Access: move a step, larger or smaller, close, Tidy Up.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard arrangeable, let arranger, simulator != nil else { return nil }
        let step: CGFloat = 40
        func action(_ name: String, _ f: @escaping () -> Void) -> NSAccessibilityCustomAction {
            NSAccessibilityCustomAction(name: name) { f(); return true }
        }
        var actions = [
            action("Move left") { [weak self] in self.map { arranger.adjust($0, by: CGSize(width: -step, height: 0)) } },
            action("Move right") { [weak self] in self.map { arranger.adjust($0, by: CGSize(width: step, height: 0)) } },
            action("Move up") { [weak self] in self.map { arranger.adjust($0, by: CGSize(width: 0, height: -step)) } },
            action("Move down") { [weak self] in self.map { arranger.adjust($0, by: CGSize(width: 0, height: step)) } },
            action("Make larger") { [weak self] in self.map { arranger.adjust($0, scale: 1.15) } },
            action("Make smaller") { [weak self] in self.map { arranger.adjust($0, scale: 1 / 1.15) } },
            action("Close") { [weak self] in self?.closeClicked() },
        ]
        if arranger.isArranged { actions.append(action("Tidy Up") { arranger.tidy() }) }
        return actions
    }

    // MARK: Arranging on the canvas

    /// The view's size that holds a picture with this long side exactly, and where the picture's top left then is:
    /// the inverse of `pictureRect`, so the canvas can size a device by its picture.
    func cell(longSide: CGFloat) -> (size: CGSize, picture: CGPoint) {
        let s = effectiveSize
        let long = max(s.width, s.height)
        guard long > 0 else { return (CGSize(width: longSide * 0.46 + 80, height: longSide + 102), CGPoint(x: 40, y: 36)) }
        let pw = s.width * longSide / long, ph = s.height * longSide / long
        let edge = 2 * (bezel(forShortSide: min(pw, ph)) + 3)
        return (CGSize(width: (pw + edge + 56).rounded(.up), height: (ph + edge + 48 + 30).rounded(.up)), CGPoint(x: 28 + edge / 2, y: 24 + edge / 2))
    }

    /// The picture's long side as drawn now, and its place in this view.
    var pictureLongSide: CGFloat { let r = pictureRect; return max(r.width, r.height) }
    var pictureFrame: CGRect { pictureRect }

    /// The smallest a picture may be made on the canvas: big enough to read the app and hit its controls, a
    /// short side of at least 110 points and a long side of at least 240.
    var minimumLongSide: CGFloat {
        let s = effectiveSize
        guard s.width > 0, s.height > 0 else { return 240 }
        return max(240, 110 * max(s.width, s.height) / min(s.width, s.height))
    }

    private func cursor(at p: CGPoint) -> NSCursor {
        guard arrangeable, !inspecting, simulator != nil else { return .arrow }
        if arranging == .move { return .closedHand }
        if arranging == .resize || onGrip(p) {
            if #available(macOS 15, *) { return .frameResize(position: .bottomRight, directions: .all) }
            return .crosshair
        }
        if closeChip.frame.contains(p) || muteChip.frame.contains(p) || takeOverChip.frame.contains(p) || pictureRect.contains(p) { return .arrow }
        return .openHand
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(self, true)
        arranger?.refreshHover()
    }

    override func mouseExited(with event: NSEvent) {
        if inspecting { onPointLeft?() }
        onHover?(self, false)
        arranger?.refreshHover()
        if arranging == nil { NSCursor.arrow.set() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let sim = simulator, sim.cellLabel == nil || arrangeable, !pictureRect.contains(convert(event.locationInWindow, from: nil)) else { return nil }
        let menu = NSMenu()
        if !tileBadge.isAudioOff {
            menu.addItem(withTitle: tileBadge.isAudioMuted ? "Unmute Audio" : "Mute Audio", action: #selector(muteClicked), keyEquivalent: "").target = self
        }
        if tileBadge.canTakeOver {
            menu.addItem(withTitle: tileBadge.isTakenOver ? "Hand Back to Agent" : "Take Over from Agent", action: #selector(takeOverClicked), keyEquivalent: "").target = self
        }
        if onSwapSkin != nil {
            let skinItem = NSMenuItem(title: "Skin", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let current = sim.activeSkin
            let none = sub.addItem(withTitle: "None", action: #selector(skinMenuClicked(_:)), keyEquivalent: "")
            none.target = self
            none.representedObject = nil
            none.state = current == nil ? .on : .off
            let skins = LaunchSettings.cachedSkins
            if !skins.isEmpty {
                sub.addItem(.separator())
                for s in skins {
                    let m = sub.addItem(withTitle: s.label, action: #selector(skinMenuClicked(_:)), keyEquivalent: "")
                    m.target = self
                    m.representedObject = s.name
                    m.state = current == s.name ? .on : .off
                }
            }
            if onAddSkin != nil {
                sub.addItem(.separator())
                let add = sub.addItem(withTitle: "Add Skin…", action: #selector(addSkinMenuClicked), keyEquivalent: "")
                add.target = self
            }
            skinItem.submenu = sub
            menu.addItem(skinItem)
        }
        if !menu.items.isEmpty, (sim.cellLabel == nil && onRename != nil) || arrangeable { menu.addItem(.separator()) }
        if sim.cellLabel == nil, onRename != nil {
            menu.addItem(withTitle: "Rename…", action: #selector(renameClicked), keyEquivalent: "").target = self
            if sim.status != nil { menu.addItem(withTitle: "Clear Status", action: #selector(clearStatusClicked), keyEquivalent: "").target = self }
        }
        if arrangeable {
            menu.addItem(withTitle: "Close \(sim.effectiveLabel)", action: #selector(closeClicked), keyEquivalent: "").target = self
            if arranger?.canZoom == true || arranger?.isArranged == true { menu.addItem(.separator()) }
            if arranger?.hasOverlap == true { menu.addItem(withTitle: "Spread", action: #selector(spreadClicked), keyEquivalent: "").target = self }
            if arranger?.canZoom == true { menu.addItem(withTitle: "Zoom to Fit", action: #selector(fitClicked), keyEquivalent: "").target = self }
            if arranger?.isArranged == true { menu.addItem(withTitle: "Tidy Up", action: #selector(tidyClicked), keyEquivalent: "").target = self }
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// The event's position as a fraction of the picture, clamped to it.
    private func fraction(_ event: NSEvent) -> CGPoint? {
        guard let size = simulator?.deviceSize, size.width > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let r = pictureRect
        guard r.width > 0, r.height > 0 else { return nil }
        return CGPoint(x: min(max((p.x - r.minX) / r.width, 0), 1), y: min(max((p.y - r.minY) / r.height, 0), 1))
    }

    private func touch(_ kind: String, _ event: NSEvent) {
        if let f = fraction(event) { emit(.touch(kind, f)) }
    }

    private func updateTracking() {
        if let tracking { removeTrackingArea(tracking) }
        // Entering and leaving always (the matrix wall runs the cell under the pointer at full rate); moves and the
        // cursor while inspecting or arranging.
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        if inspecting || arrangeable { options.formUnion([.mouseMoved, .cursorUpdate]) }
        let t = NSTrackingArea(rect: .zero, options: options, owner: self)
        addTrackingArea(t)
        tracking = t
        if !inspecting { outlined = nil; hovered = nil; allBounds = []; hotBounds = [] }
    }

    /// The pointer came onto the view (true) or left it (false).
    var onHover: ((SimulatorView, Bool) -> Void)?

    private func point(_ event: NSEvent, picked: Bool = false) {
        guard let f = fraction(event), let size = simulator?.deviceSize, pictureRect.contains(convert(event.locationInWindow, from: nil)) else {
            onPointLeft?()
            return
        }
        onPoint?(Int(f.x * size.width), Int(f.y * size.height))
        if picked { onPick?(Int(f.x * size.width), Int(f.y * size.height)) }
    }

    override func mouseMoved(with event: NSEvent) {
        if inspecting { point(event); return }
        if arrangeable {
            if !hovering { arranger?.refreshHover() }
            cursor(at: convert(event.locationInWindow, from: nil)).set()
        }
    }

    /// The resize grip's area, less the screen: a touch on the screen's corner stays a touch.
    private func onGrip(_ p: CGPoint) -> Bool { gripRect.contains(p) && !pictureRect.contains(p) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard arrangeable, arranger?.isArranged == true, let superview else { return super.hitTest(point) }
        let p = convert(point, from: superview)
        // A note an agent put beside a mark can hang over the body's edge: its buttons are still the device's.
        return bodyRect.contains(p) || highlightOverlay?.noteFrames.contains { $0.contains(p) } == true ? super.hitTest(point) : nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onSelect?(self)
        if inspecting { point(event, picked: true); return }
        let p = convert(event.locationInWindow, from: nil)
        if arrangeable { arranger?.raise(self) }
        if arrangeable, onGrip(p) || !pictureRect.contains(p) {
            pressed = (event, p, onGrip(p))
            if pressed!.resizing { cursor(at: p).set() }
            return
        }
        guard pictureRect.contains(p) else { return }
        // An app in the background: the click brings it back, and is not the app's.
        if simulator?.bars?.background == true { emit(.command("resume")); return }
        if let f = fraction(event), let bars = simulator?.bars, homeView == nil {
            let deviceHeight = simulator?.deviceSize.height ?? 0
            // Three buttons: the bar takes every touch on it, as a phone's does (apksim's SystemBars.buttonTouch, which
            // acts only in its own window: Greenroom's engines are headless).
            if bars.onNavBar(f, deviceHeight: deviceHeight) {
                navPress = bars.button(at: f, deviceHeight: deviceHeight) ?? ""
                return
            }
            // The status bar is the system's: pulled down, or clicked, it brings the shade.
            if bars.status > 0, deviceHeight > 0, f.y < CGFloat(bars.status) / deviceHeight {
                statusPress = f
                return
            }
            // With gestures, Back swipes in from either edge; three-button navigation has no such gesture.
            if !bars.buttons, f.x < Self.edge || f.x > 1 - Self.edge {
                edgePress = (f, false)
                edgeBack = false
                return
            }
        }
        touching = true
        touch("down", event)
    }

    /// How far in from the left or right of the screen a press starts Back, as a part of the screen's width: about
    /// 14 dp on a phone, a little less than Android's own 24 dp, so what an app has at its edge still takes a click.
    private static let edge: CGFloat = 0.035

    /// A press at the screen's edge that moved: Back once it has gone inward farther than it went up or down, else a
    /// touch after all, which starts where the press did. Once it is Back, the app is told of the swipe as it goes
    /// (`backgesture`), so its predictive back animation follows the pointer.
    private func edgeDragged(_ event: NSEvent) {
        guard let press = edgePress, let f = fraction(event) else { return }
        if press.sent { touch("move", event); return }
        let inward = press.start.x < 0.5 ? f.x - press.start.x : press.start.x - f.x
        if edgeBack { moveBackSwipe(inward: inward, at: f); return }
        let across = abs(f.y - press.start.y)
        if inward > 0.06, inward > across {
            edgeBack = true
            startBackSwipe(at: press.start, right: press.start.x >= 0.5)
            moveBackSwipe(inward: inward, at: f)
        } else if across > 0.03 || inward < -0.01 {
            edgePress = (press.start, true)
            touching = true
            emit(.touch("down", press.start))
            touch("move", event)
        }
    }

    /// The press at the edge ended: Back (or, brought back to the edge, not), or the touch it was, or a tap where it
    /// was pressed.
    private func edgeReleased(_ event: NSEvent) {
        guard let press = edgePress else { return }
        edgePress = nil
        if edgeBack {
            edgeBack = false
            let f = fraction(event) ?? press.start
            let inward = press.start.x < 0.5 ? f.x - press.start.x : press.start.x - f.x
            endBackSwipe(go: inward > 0.04)
        } else if press.sent {
            touch("up", event)
            touching = false
        } else {
            emit(.touch("down", press.start))
            emit(.touch("up", press.start))
        }
    }

    /// The point of the device's screen, in its pixels, at a fraction of it.
    private func devicePoint(_ f: CGPoint) -> CGPoint {
        let size = simulator?.deviceSize ?? .zero
        return CGPoint(x: min(max(f.x, 0), 1) * size.width, y: min(max(f.y, 0), 1) * size.height)
    }

    /// A back swipe begins: the app is told where it starts, and answers where Back would go. Only the simulator the
    /// person swiped on: a mirrored one gets the plain Back at the end (`perform`).
    private func startBackSwipe(at f: CGPoint, right: Bool) {
        guard let sim = simulator, homeView == nil else { return }
        backSwipe = (right, nil, 0, 0)
        let p = devicePoint(f)
        sim.send(String(format: "backgesture start %.0f %.0f %@", p.x, p.y, right ? "right" : "left")) { [weak self, weak sim] answer in
            // An engine before 0.80.0 knows no such command: the swipe ends in a plain Back.
            guard let self, let sim, self.simulator === sim, self.backSwipe != nil, answer.contains("target=") else { return }
            sim.backSwipeOpen = true
            self.backSwipe?.target = answer.contains("target=home") ? "home" : answer.contains("target=activity") ? "activity" : "app"
            self.previewBack()
        }
    }

    /// The swipe moved: its progress, 0 to 1 over a third of the screen's width as Android counts it, at most every 8 ms
    /// (the app draws at 120 Hz at most).
    private func moveBackSwipe(inward: CGFloat, at f: CGPoint) {
        guard var swipe = backSwipe, let sim = simulator else { return }
        swipe.progress = max(0, min(1, inward / 0.35))
        let now = CACurrentMediaTime()
        if now - swipe.sent >= 0.008 {
            swipe.sent = now
            let p = devicePoint(f)
            sim.send(String(format: "backgesture progress %.0f %.0f %.3f", p.x, p.y, swipe.progress))
        }
        backSwipe = swipe
        previewBack()
    }

    /// Back that leaves the app (to home) shows the screen shrinking under the pointer, as Android's back-to-home
    /// preview does; Back the app takes itself is the app's own animation, in its frames.
    private func previewBack() {
        guard let swipe = backSwipe, swipe.target == "home" else { return }
        let k = swipe.progress, scale = 1 - 0.12 * k
        let t = CGAffineTransform(translationX: (swipe.right ? -1 : 1) * pictureRect.width * 0.04 * k, y: 0).scaledBy(x: scale, y: scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [display, barsLayer] as [CALayer] { l.setAffineTransform(t) }
        CATransaction.commit()
    }

    /// The swipe ended: Back (`go`), or not (the pointer came back to the edge), or nothing more to say (nil: the view
    /// shows another simulator). Back goes through `perform` as the person's Back, so a recording, a mirrored device
    /// and a device several apps share hear it as one; on this simulator it is `backgesture commit`.
    private func endBackSwipe(go: Bool?) {
        guard backSwipe != nil else { return }
        backSwipe = nil
        if let sim = simulator {
            if go == true {
                // Not told yet where Back goes (the answer is on its way, or the engine is older): this swipe is
                // ended, and the Back is a plain one.
                if !sim.backSwipeOpen { sim.send("backgesture cancel") }
                emit(.command("back"))
            } else if sim.backSwipeOpen || go == false {
                sim.backSwipeOpen = false
                sim.send("backgesture cancel")
            }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Design.reduceMotion ? 0 : 0.2)
        for l in [display, barsLayer] as [CALayer] { l.setAffineTransform(.identity) }
        CATransaction.commit()
    }

    /// One of the three buttons was clicked: Back and Home as the device's own, Recents nothing, as in apksim's window
    /// for a single app (Greenroom's device of several apps has its home screen and no recents).
    private func navButtonClicked(_ button: String) {
        switch button {
        case "back": emit(.command("back"))
        case "home": if let onHome { onHome() } else { emit(.command("home")) }
        default: break
        }
    }

    // MARK: Notifications

    /// The simulator's notifications changed: the status bar's icons, the shade if it is down, and a new urgent one
    /// over the top of the screen.
    private func notificationsChanged(popped: DeviceNotification?) {
        guard let sim = simulator else { return }
        barsLayer.showIcons(sim.notifications.compactMap(\.icon))
        shadeView?.show(sim.notifications, settings: quickSettings)
        if let n = popped, shadeView == nil, homeView == nil, sim.bars?.background != true { showHeadsUp(n) }
    }

    private func showHeadsUp(_ n: DeviceNotification) {
        headsUpView?.removeFromSuperview()
        let v = HeadsUpView(n, app: simulator?.effectiveLabel ?? "", width: pictureRect.width)
        v.onOpen = { [weak self] n in self?.simulator?.openNotification(n) }
        v.onGone = { [weak self, weak v] in if let self, self.headsUpView === v { self.headsUpView = nil } }
        addSubview(v, positioned: .below, relativeTo: closeChip)
        headsUpView = v
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// Brings the shade down over the screen: the notifications as last read, read again, and the quick settings as the
    /// engine has them.
    func openShade() {
        guard let sim = simulator, sim.state == .running, shadeView == nil, homeView == nil else { return }
        headsUpView?.dismiss()
        let v = NotificationShadeView(frame: pictureRect)
        v.layer?.masksToBounds = true
        v.onOpen = { [weak self, weak sim] n in sim?.openNotification(n); self?.closeShade() }
        v.onAction = { [weak sim] n, i in sim?.notificationAction(n, i) }
        v.onDismiss = { [weak sim] n in sim?.dismissNotification(n) }
        v.onTile = { [weak self, weak sim, weak v] tile, on in
            guard let self, let sim else { return }
            var q = self.quickSettings
            sim.setTile(tile, on: on, in: &q)
            self.quickSettings = q
            v?.show(sim.notifications, settings: q)
        }
        v.onClose = { [weak self] in self?.closeShade() }
        addSubview(v, positioned: .below, relativeTo: closeChip)
        shadeView = v
        quickSettings.dnd = sim.doNotDisturb
        v.show(sim.notifications, settings: quickSettings)
        needsLayout = true
        sim.readNotifications()
        sim.readQuickSettings { [weak self, weak v, weak sim] q in
            guard let self, let v, let sim, self.shadeView === v else { return }
            self.quickSettings = q
            v.show(sim.notifications, settings: q)
        }
    }

    func closeShade() {
        shadeView?.removeFromSuperview()
        shadeView = nil
    }

    override func mouseDragged(with event: NSEvent) {
        if let press = pressed, arranging == nil {
            let p = convert(event.locationInWindow, from: nil)
            guard hypot(p.x - press.at.x, p.y - press.at.y) >= 3 else { return }
            arranging = press.resizing ? .resize : .move
            cursor(at: p).set()
            arranger?.beginArranging(self, at: press.event, resizing: press.resizing)
        }
        if arranging != nil { arranger?.continueArranging(self, at: event); return }
        if edgePress != nil { edgeDragged(event); return }
        if navPress != nil { return }
        if let start = statusPress {
            if let f = fraction(event), f.y - start.y > 0.04 { statusPress = nil; openShade() }
            return
        }
        if touching { touch("move", event) }
    }

    override func mouseUp(with event: NSEvent) {
        if pressed != nil, arranging == nil { pressed = nil; return }   // a click on the body: chosen, nothing moved
        pressed = nil
        if arranging != nil {
            arranging = nil
            arranger?.endArranging(self)
            cursor(at: convert(event.locationInWindow, from: nil)).set()
            updateChips()
            return
        }
        if edgePress != nil { edgeReleased(event); return }
        if let pressed = navPress {
            navPress = nil
            if let f = fraction(event), let bars = simulator?.bars, bars.button(at: f, deviceHeight: simulator?.deviceSize.height ?? 0) == pressed {
                navButtonClicked(pressed)
            }
            return
        }
        if statusPress != nil { statusPress = nil; openShade(); return }
        if touching { touch("up", event); touching = false }
    }

    override func scrollWheel(with event: NSEvent) {
        // With ⌘ the wheel makes the whole arrangement smaller or larger (the grid); without, it is the app's.
        if event.modifierFlags.contains(.command), let arranger, arranger.canZoom { arranger.scrollWheel(with: event); return }
        guard let f = fraction(event) else { return }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 24 : event.scrollingDeltaY
        if dy != 0 { emit(.wheel(f, dy)) }
    }

    private static let keys: [UInt16: String] = [
        51: "DEL", 117: "FORWARD_DEL", 36: "ENTER", 76: "ENTER", 48: "TAB", 53: "ESCAPE",
        123: "DPAD_LEFT", 124: "DPAD_RIGHT", 125: "DPAD_DOWN", 126: "DPAD_UP",
        115: "MOVE_HOME", 119: "MOVE_END", 116: "PAGE_UP", 121: "PAGE_DOWN",
    ]

    override func keyDown(with event: NSEvent) {
        guard simulator != nil else { return }
        let flags = event.modifierFlags
        if flags.contains(.command) { super.keyDown(with: event); return }
        if shadeView != nil, event.keyCode == 53 { closeShade(); return }   // Escape puts the shade away
        if let name = Self.keys[event.keyCode] {
            if name == "ESCAPE" { emit(.command("back")); return }
            var command = "key \(name) 1"
            if flags.contains(.shift) { command += " shift" }
            if flags.contains(.option) || flags.contains(.control) { command += " ctrl" }   // Option: by word, as the engine's own window maps it
            emit(.command(command))
        } else if flags.contains(.control), let c = event.charactersIgnoringModifiers?.uppercased(), c.count == 1,
                  c.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) {
            emit(.command("key \(c) 1 ctrl"))
        } else if let text = event.characters, !text.isEmpty {
            emit(.text(text))
        }
    }

    /// ⌘V: the Mac clipboard's text, typed into the app.
    @objc func paste(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty { emit(.text(text)) }
    }
}

/// The close button: never takes a click on the device's screen (`blocked`), which it slightly overlaps.
final class CornerButton: NSButton {
    var blocked = CGRect.zero
    override func hitTest(_ point: NSPoint) -> NSView? { blocked.contains(point) ? nil : super.hitTest(point) }
}

/// An image that lets clicks through to the view under it (the resize grip: the device's view handles the drag).
final class ChipImage: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
