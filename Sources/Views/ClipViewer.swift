import AppKit
import ImageIO
import SwiftUI

// MARK: - The viewer

/// A clip, big, the moment it is clicked.
///
/// The picture grows out of its own thumbnail into the middle of a softly
/// dimmed screen, the way Quick Look does, and goes back into the thumbnail
/// when it is closed: by a click beside it, Esc, Space or ⌘W. There is no
/// window to manage and no smaller preview in between.
///
/// Text clips open the same way, as a reading card, so "look at this" means one
/// thing everywhere in the app.
///
/// One borderless panel covers the screen the thumbnail is on. The flight is a
/// pair of Core Animation layers; once it has landed, a scroll view with the
/// full-size picture takes over at exactly the same place and does the zooming.
@MainActor
final class ClipViewer: NSObject, NSWindowDelegate {
    private(set) static var current: ClipViewer?

    /// True from the click until the closing animation starts. The palette asks,
    /// so that it does not take losing the keyboard to us as a click elsewhere.
    static var isPresented: Bool { current.map { $0.phase != .closing } ?? false }

    enum Phase { case opening, open, closing }

    private(set) var phase: Phase = .opening
    let clipID: UUID
    let model: ClipViewerModel
    let panel: ViewerPanel

    private let item: ClipboardItem
    private let stage: StageView
    private let dim = NSView()
    private let flight = FlightView()
    fileprivate let scrollView = NSScrollView()
    private let picture = PictureView()
    private var card: NSHostingView<AnyView>?
    private var bar: NSHostingView<AnyView>?
    private weak var sourceWindow: NSWindow?
    private var pointSize: CGSize = .zero
    private var openedAt = Date()
    private var decoding: Task<ImageHeader.Decoded, Never>?

    static let cornerRadius: CGFloat = 12

    // MARK: Opening

    /// Opens `item`, or closes it when it is the one already open.
    static func show(_ item: ClipboardItem) {
        // A menu opened before the lock came down can still be clicked after.
        guard !AppLock.shared.isLocked else { return }
        if let current, current.phase != .closing {
            if current.clipID == item.id {
                current.close()
                return
            }
            current.tearDown()
        } else {
            // A second click while the last one is still flying home.
            current?.tearDown()
        }
        let viewer = ClipViewer(item: item)
        current = viewer
        viewer.present()
    }

    static func dismiss() { current?.close() }

    /// Gone at once, with no flight home: the lock has come down.
    static func vanish() { current?.tearDown() }

    private init(item: ClipboardItem) {
        self.item = item
        clipID = item.id
        model = ClipViewerModel(item: item)

        let anchor = ViewerAnchorView.find(item.id)
        let screen = anchor?.window?.screen
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        stage = StageView(frame: CGRect(origin: .zero, size: frame.size))
        panel = ViewerPanel(contentRect: frame)
        sourceWindow = anchor?.window
        super.init()

        panel.delegate = self
        panel.setAccessibilityLabel(item.displayTitle)
        panel.sharingType = AppSettings.shared.hideFromScreenCapture ? .none : .readOnly
        panel.contentView = stage
        panel.onKey = { [weak self] event in self?.handle(event) ?? false }
        stage.onClick = { [weak self] point in self?.clicked(at: point) }

        dim.frame = stage.bounds
        dim.autoresizingMask = [.width, .height]
        dim.wantsLayer = true
        dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        dim.layer?.opacity = 0
        stage.addSubview(dim)

        // A screen unplugged, or its resolution changed: the panel no longer
        // fits what it covers, and could keep the keyboard out of sight.
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screensChanged() { close() }

    private func present() {
        Track.event("viewer_open", ["kind": item.type.rawValue])
        if item.type == .image, let data = item.imageData, let size = ImageHeader.pointSize(of: data) {
            pointSize = size
            buildPicture(data: data)
        } else {
            buildCard()
        }
        buildBar()

        // The panel must take the keyboard without activating CopyWell: opened
        // from the palette, the app being typed into has to stay in front, or
        // it loses the selection the clip was meant to replace.
        panel.makeKeyAndOrderFront(nil)
        stage.layoutSubtreeIfNeeded()
        ViewerState.shared.liftedID = clipID

        fade(dim, to: 1, duration: 0.28)
        if card != nil { openCard() } else { openPicture() }
        if let bar {
            bar.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                bar.animator().alphaValue = 1
            }
        }
    }

    /// Where the thumbnail is now, in the stage's coordinates. Nothing when it
    /// has been scrolled away, or its window has closed.
    private var sourceRect: CGRect? {
        guard let rect = ViewerAnchorView.find(clipID)?.screenRect, panel.frame.intersects(rect) else { return nil }
        return rect.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
    }

    private var reducedMotion: Bool { Motion.isReduced }

    // MARK: The picture

    /// Room for the picture. The margins above and below are the same, so it
    /// sits in the true middle, and the bar fits in the lower one.
    private var room: CGRect { stage.bounds.insetBy(dx: 56, dy: 92) }

    /// What "fitted" means here: as large as the room allows. A small picture is
    /// brought up to a readable size, but never past three times its own.
    static func fittedZoom(for size: CGSize, in room: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        let fit = min(room.width / size.width, room.height / size.height)
        let readable = min(3, max(1, 520 / max(size.width, size.height)))
        return min(fit, readable)
    }

    var fitted: CGFloat { Self.fittedZoom(for: pointSize, in: room.size) }

    private var restingRect: CGRect {
        let size = CGSize(width: pointSize.width * fitted, height: pointSize.height * fitted)
        return CGRect(x: stage.bounds.midX - size.width / 2, y: stage.bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    private func buildPicture(data: Data) {
        // The thumbnail is in memory already, so the picture leaves at once; the
        // full one is decoded beside it and slips in as soon as it is ready.
        let quick = item.thumbnailImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        flight.frame = stage.bounds
        flight.image = quick
        stage.addSubview(flight)

        picture.frame = CGRect(origin: .zero, size: pointSize)
        picture.image = quick
        picture.onDoubleClick = { [weak self] point in self?.toggleFit(at: point) }
        picture.canPan = { [weak self] in self?.isZoomedPastScreen ?? false }

        let clip = CenteringClipView()
        clip.drawsBackground = false
        clip.onEmptyClick = { [weak self] in self?.close() }
        scrollView.contentView = clip
        scrollView.documentView = picture
        scrollView.frame = stage.bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.allowsMagnification = true
        scrollView.minMagnification = min(0.05, fitted)
        scrollView.maxMagnification = 16
        scrollView.isHidden = true
        stage.addSubview(scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(zoomChanged),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)

        model.zoomIn = { [weak self] in self?.zoom(by: 1.25) }
        model.zoomOut = { [weak self] in self?.zoom(by: 0.8) }
        model.fit = { [weak self] in self?.fitToScreen() }
        model.actualSize = { [weak self] in self?.setZoom(1) }
        setZoom(fitted, animated: false)

        let decoding = Task.detached(priority: .userInitiated) {
            // Closed again before its turn came.
            Task.isCancelled ? ImageHeader.Decoded(image: nil) : ImageHeader.decode(data)
        }
        self.decoding = decoding
        Task { [weak self] in
            let decoded = await decoding.value
            guard let self, self.phase != .closing, let image = decoded.image else { return }
            self.flight.image = image
            self.picture.image = image
        }
    }

    private func openPicture() {
        let target = restingRect
        guard !reducedMotion, let source = sourceRect else {
            // No thumbnail to come from, or motion is not wanted: it arrives
            // where it will stay.
            flight.place(target, radius: Self.cornerRadius)
            let start = reducedMotion ? target : target.insetBy(dx: target.width * 0.04, dy: target.height * 0.04)
            flight.fly(from: start, fromRadius: Self.cornerRadius, to: target, toRadius: Self.cornerRadius,
                       fade: (0, 1), spring: .init(duration: 0.3, bounce: 0)) { [weak self] in self?.landed() }
            return
        }
        flight.fly(from: source, fromRadius: Theme.Metric.corner, to: target, toRadius: Self.cornerRadius,
                   fade: nil, spring: .init(duration: 0.42, bounce: 0.17)) { [weak self] in self?.landed() }
    }

    private func landed() {
        guard phase == .opening else { return }
        phase = .open
        scrollView.isHidden = false
        flight.isHidden = true
    }

    // MARK: The reading card

    private func buildCard() {
        let width = min(720, stage.bounds.width - 120)
        let height = ClipReadingCard.height(for: item, width: width, limit: room.height)
        let root = AnyView(
            ClipReadingCard(item: item)
                .frame(width: width, height: height)
                .tint(ThemeManager.shared.accentColor)
                .dynamicTypeSize(AppSettings.shared.textSize.dynamicTypeSize)
                .environment(\.layoutDirection, AppSettings.layoutDirection)
        )
        let host = NSHostingView(rootView: root)
        host.appearance = ThemeManager.shared.palette.appearance.flatMap { NSAppearance(named: $0) }
        host.frame = CGRect(x: (stage.bounds.width - width) / 2, y: (stage.bounds.height - height) / 2,
                            width: width, height: height).integral
        host.wantsLayer = true
        host.layer?.cornerRadius = 16
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        stage.addSubview(host)
        card = host
    }

    private func openCard() {
        moveCard(opening: true) { [weak self] in
            guard let self, self.phase == .opening else { return }
            self.phase = .open
        }
    }

    private func moveCard(opening: Bool, completion: @escaping @MainActor () -> Void) {
        guard let card, let layer = card.layer else { return completion() }
        let small: CATransform3D
        if reducedMotion {
            small = CATransform3DIdentity
        } else if let source = sourceRect {
            small = Self.transform(taking: card.frame, to: source, anchor: layer.anchorPoint)
        } else {
            let inset = card.frame.insetBy(dx: card.frame.width * 0.04, dy: card.frame.height * 0.04)
            small = Self.transform(taking: card.frame, to: inset, anchor: layer.anchorPoint)
        }
        let shown = layer.presentation() ?? layer
        let from = opening ? small : shown.transform
        let to = opening ? CATransform3DIdentity : small
        let fromOpacity: Float = opening ? 0 : shown.opacity

        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        let move = CASpringAnimation(perceptualDuration: opening ? 0.4 : 0.3, bounce: opening ? 0.14 : 0)
        move.keyPath = "transform"
        move.fromValue = NSValue(caTransform3D: from)
        move.toValue = NSValue(caTransform3D: to)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = opening ? 1 : 0
        fade.duration = opening ? 0.16 : 0.24
        // The view keeps its place; only the picture of it moves. AppKit owns
        // the transform of a layer-backed view and would undo a real change.
        if !opening {
            layer.opacity = 0
            move.fillMode = .forwards
            move.isRemovedOnCompletion = false
        }
        layer.add(move, forKey: "move")
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    /// The transform that draws a layer with frame `frame` where `target` is.
    static func transform(taking frame: CGRect, to target: CGRect, anchor: CGPoint) -> CATransform3D {
        guard frame.width > 0, frame.height > 0 else { return CATransform3DIdentity }
        let sx = target.width / frame.width, sy = target.height / frame.height
        let tx = target.minX - frame.minX - anchor.x * frame.width * (1 - sx)
        let ty = target.minY - frame.minY - anchor.y * frame.height * (1 - sy)
        return CATransform3DConcat(CATransform3DMakeScale(sx, sy, 1), CATransform3DMakeTranslation(tx, ty, 0))
    }

    // MARK: The bar

    private func buildBar() {
        model.isPicture = card == nil
        model.close = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: AnyView(
            ClipViewerBar(model: model, maxWidth: min(680, stage.bounds.width - 80))
                .environment(\.colorScheme, .dark)
                .environment(\.layoutDirection, AppSettings.layoutDirection)
                .tint(ThemeManager.shared.accentColor)
        ))
        host.appearance = NSAppearance(named: .darkAqua)
        host.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(host)
        NSLayoutConstraint.activate([
            host.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            host.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -26),
        ])
        bar = host
    }

    // MARK: Closing

    /// A click on the stage itself: beside the picture, or anywhere while it is
    /// still on its way.
    private func clicked(at point: CGPoint) {
        // The second half of a double-click on the thumbnail is not a request
        // to put it back.
        guard Date().timeIntervalSince(openedAt) > min(NSEvent.doubleClickInterval, 0.4) else { return }
        if phase == .opening, card == nil, restingRect.contains(point) { return }
        close()
    }

    func close() { close(returningFocus: true) }

    private func close(returningFocus: Bool) {
        guard phase != .closing else { return }
        let wasOpening = phase == .opening
        phase = .closing
        Track.event("viewer_close", ["kind": item.type.rawValue, "seconds": Int(Date().timeIntervalSince(openedAt))])
        panel.ignoresMouseEvents = true
        picture.letGo()
        // Opened from the menu, whose popover is gone by now, the viewer was
        // the last of CopyWell on screen.
        DispatchQueue.main.async { AppLock.shared.left() }

        // The keyboard goes back at once, not when the animation is over: in the
        // palette the next arrow key belongs to the list.
        if returningFocus {
            if let sourceWindow, sourceWindow.isVisible { sourceWindow.makeKey() }
        } else {
            QuickPastePanel.shared.viewerLostFocus()
        }

        fade(dim, to: 0, duration: 0.26)
        if let bar {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                bar.animator().alphaValue = 0
            }
        }

        if card != nil {
            moveCard(opening: false) { [weak self] in self?.tearDown() }
            return
        }

        let start = wasOpening ? flight.currentRect
            : picture.convert(picture.bounds, to: stage)
        flight.isHidden = false
        scrollView.isHidden = true
        if !reducedMotion, returningFocus, let source = sourceRect {
            flight.fly(from: start, fromRadius: Self.cornerRadius, to: source, toRadius: Theme.Metric.corner,
                       fade: nil, spring: .init(duration: 0.32, bounce: 0)) { [weak self] in self?.tearDown() }
        } else {
            let end = reducedMotion ? start : start.insetBy(dx: start.width * 0.04, dy: start.height * 0.04)
            flight.fly(from: start, fromRadius: Self.cornerRadius, to: end, toRadius: Self.cornerRadius,
                       fade: (1, 0), spring: .init(duration: 0.24, bounce: 0)) { [weak self] in self?.tearDown() }
        }
    }

    private func tearDown() {
        phase = .closing
        decoding?.cancel()
        picture.letGo()
        NotificationCenter.default.removeObserver(self)
        panel.delegate = nil
        panel.orderOut(nil)
        if ViewerState.shared.liftedID == clipID { ViewerState.shared.liftedID = nil }
        if Self.current === self { Self.current = nil }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Another app, another window: the viewer never stays behind on top of
        // whatever the person has moved on to.
        close(returningFocus: false)
    }

    private func fade(_ view: NSView, to value: Float, duration: TimeInterval) {
        guard let layer = view.layer else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = (layer.presentation() ?? layer).opacity
        animation.toValue = value
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.opacity = value
        layer.add(animation, forKey: "fade")
    }

    // MARK: Zoom

    private var isZoomedPastScreen: Bool {
        pointSize.width * scrollView.magnification > stage.bounds.width + 1
            || pointSize.height * scrollView.magnification > stage.bounds.height + 1
    }

    func setZoom(_ value: CGFloat, around point: CGPoint? = nil, animated: Bool = true) {
        let clamped = min(max(value, scrollView.minMagnification), scrollView.maxMagnification)
        let visible = scrollView.documentVisibleRect
        let center = point ?? CGPoint(x: visible.midX, y: visible.midY)
        if animated, !reducedMotion, phase == .open {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                scrollView.animator().setMagnification(clamped, centeredAt: center)
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.zoomChanged() }
            })
            model.zoom = clamped
        } else {
            scrollView.setMagnification(clamped, centeredAt: center)
            zoomChanged()
        }
    }

    private func zoom(by factor: CGFloat) { setZoom(model.zoom * factor) }
    private func fitToScreen() { setZoom(fitted) }

    private func toggleFit(at point: CGPoint) {
        if abs(scrollView.magnification - fitted) < 0.01 {
            // Actual size, or twice as close when it is shown at that already.
            setZoom(fitted < 0.99 ? 1 : fitted * 2, around: point)
        } else {
            fitToScreen()
        }
    }

    @objc private func zoomChanged() {
        model.zoom = scrollView.magnification
        picture.zoom = scrollView.magnification
        picture.window?.invalidateCursorRects(for: picture)
    }

    // MARK: Keys

    /// Matched on key codes, not characters, so the shortcuts work on any
    /// keyboard layout (on a Russian one "W" types "Ц").
    func handle(_ event: NSEvent) -> Bool {
        let command = event.modifierFlags.contains(.command)
        switch (event.keyCode, command) {
        case (53, _), (49, false): close()                 // Esc, Space
        case (13, true), (16, true): close()               // ⌘W, ⌘Y
        case (24, true), (69, true): model.zoomIn?()       // ⌘= / ⌘+ (keypad)
        case (27, true), (78, true): model.zoomOut?()      // ⌘- (and keypad)
        case (29, true): model.actualSize?()               // ⌘0
        case (25, true): model.fit?()                      // ⌘9
        case (8, true):                                    // ⌘C
            // With words selected, ⌘C means those words.
            if let text = panel.firstResponder as? NSTextView, text.selectedRange().length > 0 { return false }
            model.copyClip()
        default: return false
        }
        return true
    }
}

/// Which clip is out of its place, so that its thumbnail can stand empty while
/// the picture is away. Watched by the rows.
@MainActor
@Observable
final class ViewerState {
    static let shared = ViewerState()
    fileprivate(set) var liftedID: UUID?
}

// MARK: - The panel and the stage

final class ViewerPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        // Above the menu bar popover, which is one of the places it opens from.
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        setFrame(contentRect, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The whole screen, menu bar included.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Before the first responder, which may be a text view that would take
    /// Space for itself, and before the menu, whose ⌘Y would open the clip again.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

private final class StageView: NSView {
    var onClick: ((CGPoint) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick?(convert(event.locationInWindow, from: nil)) }
}

/// The picture in the air: one layer for the shadow, one for the image, moved
/// together.
private final class FlightView: NSView {
    struct Spring { var duration: Double; var bounce: Double }

    private let shade = CALayer()
    private let content = CALayer()

    var image: CGImage? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.contents = image
            CATransaction.commit()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        PictureStyle.apply(shade: shade, content: content)
        layer?.addSublayer(shade)
        layer?.addSublayer(content)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where the picture is this instant, mid-flight included.
    var currentRect: CGRect { (content.presentation() ?? content).frame }

    func place(_ rect: CGRect, radius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [shade, content] {
            layer.frame = rect
            layer.cornerRadius = radius
        }
        CATransaction.commit()
    }

    func fly(from: CGRect, fromRadius: CGFloat, to: CGRect, toRadius: CGFloat,
             fade: (Float, Float)?, spring: Spring, completion: @escaping @MainActor () -> Void) {
        place(to, radius: toRadius)
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        for layer in [shade, content] {
            func animate(_ key: String, _ a: Any, _ b: Any) {
                let animation = CASpringAnimation(perceptualDuration: spring.duration, bounce: spring.bounce)
                animation.keyPath = key
                animation.fromValue = a
                animation.toValue = b
                animation.duration = animation.settlingDuration
                layer.add(animation, forKey: key)
            }
            animate("position", CGPoint(x: from.midX, y: from.midY), CGPoint(x: to.midX, y: to.midY))
            animate("bounds", CGRect(origin: .zero, size: from.size), CGRect(origin: .zero, size: to.size))
            animate("cornerRadius", fromRadius, toRadius)
            layer.opacity = fade?.1 ?? 1
            if let fade {
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = fade.0
                animation.toValue = fade.1
                animation.duration = spring.duration
                layer.add(animation, forKey: "opacity")
            }
        }
        CATransaction.commit()
    }
}

/// How a picture is drawn, in flight and at rest: the same, or the hand-over
/// between the two would show.
@MainActor
private enum PictureStyle {
    static func apply(shade: CALayer, content: CALayer) {
        for layer in [shade, content] {
            // A plate behind pictures with transparency. Black writing on a
            // clear background would disappear into the dimmed screen.
            layer.backgroundColor = NSColor(white: 0.94, alpha: 1).cgColor
            layer.cornerCurve = .continuous
        }
        shade.shadowColor = NSColor.black.cgColor
        shade.shadowOpacity = 0.45
        shade.shadowRadius = 30
        shade.shadowOffset = CGSize(width: 0, height: -12)
        content.masksToBounds = true
        content.contentsGravity = .resizeAspectFill
        content.minificationFilter = .trilinear
    }
}

/// The picture at rest: the document of the scroll view, one point to a point.
private final class PictureView: NSView {
    private let shade = CALayer()
    private let content = CALayer()
    var onDoubleClick: ((CGPoint) -> Void)?
    var canPan: (() -> Bool)?
    private var dragOrigin: (mouse: CGPoint, bounds: CGPoint)?

    var image: CGImage? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.contents = image
            CATransaction.commit()
        }
    }

    /// Radius and shadow are drawn inside the zoomed document, so they are
    /// divided by the zoom to look the same at every one.
    var zoom: CGFloat = 1 {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in [shade, content] { layer.cornerRadius = ClipViewer.cornerRadius / max(zoom, 0.01) }
            shade.shadowRadius = 30 / max(zoom, 0.01)
            shade.shadowOffset = CGSize(width: 0, height: -12 / max(zoom, 0.01))
            CATransaction.commit()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        PictureStyle.apply(shade: shade, content: content)
        layer?.addSublayer(shade)
        layer?.addSublayer(content)
        layer?.masksToBounds = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = bounds
        content.frame = bounds
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        if canPan?() == true { addCursorRect(visibleRect, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let clip = superview as? NSClipView, canPan?() == true else { return }
        dragOrigin = (event.locationInWindow, clip.bounds.origin)
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragOrigin, let clip = superview as? NSClipView else { return }
        let scale = max(enclosingScrollView?.magnification ?? 1, 0.01)
        let target = CGPoint(x: dragOrigin.bounds.x - (event.locationInWindow.x - dragOrigin.mouse.x) / scale,
                             y: dragOrigin.bounds.y - (event.locationInWindow.y - dragOrigin.mouse.y) / scale)
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: target, size: clip.bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Ends a drag, wherever the mouse is: closed with Esc in the middle of
    /// one, the picture used to leave its closed hand behind.
    func letGo() {
        guard dragOrigin != nil else { return }
        dragOrigin = nil
        NSCursor.pop()
    }

    override func mouseUp(with event: NSEvent) {
        letGo()
        if event.clickCount == 2 { onDoubleClick?(convert(event.locationInWindow, from: nil)) }
    }
}

/// Keeps a picture smaller than the screen in the middle of it, instead of
/// pinned to the bottom-left corner, and says when the empty part is clicked.
private final class CenteringClipView: NSClipView {
    var onEmptyClick: (() -> Void)?

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onEmptyClick?() }
}

/// Reading an image's size without decoding it, and decoding it off the main
/// thread: a 5K screenshot takes long enough to be felt as a late click.
enum ImageHeader {
    struct Decoded: @unchecked Sendable { let image: CGImage? }

    static func pointSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        func scale(_ key: CFString) -> Double {
            guard let dpi = (properties[key] as? NSNumber)?.doubleValue, dpi > 0 else { return 1 }
            return dpi / 72
        }
        return CGSize(width: width / scale(kCGImagePropertyDPIWidth), height: height / scale(kCGImagePropertyDPIHeight))
    }

    /// Decoded, a picture takes four bytes a pixel whatever its file weighs. A
    /// poster of 20 000 by 20 000 would ask for 1.6 GB; 80 million pixels are
    /// more than any screen shows, and 320 MB at the most.
    static let mostPixels = 80_000_000.0

    /// The longest side to decode to, or nothing when it fits as it is.
    static func longestSide(width: Double, height: Double) -> Int? {
        guard width > 0, height > 0, width * height > mostPixels else { return nil }
        return Int(max(width, height) * (mostPixels / (width * height)).squareRoot())
    }

    static func decode(_ data: Data) -> Decoded {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return Decoded(image: nil) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        if let side = longestSide(width: width, height: height) {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary
            return Decoded(image: CGImageSourceCreateThumbnailAtIndex(source, 0, options))
        }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return Decoded(image: CGImageSourceCreateImageAtIndex(source, 0, options))
    }
}

// MARK: - The bar

@MainActor
@Observable
final class ClipViewerModel {
    let item: ClipboardItem
    var isPicture = true
    var zoom: CGFloat = 1
    var showsText = false
    private(set) var copied = false
    private(set) var copiedText = false
    @ObservationIgnored var zoomIn: (() -> Void)?
    @ObservationIgnored var zoomOut: (() -> Void)?
    @ObservationIgnored var fit: (() -> Void)?
    @ObservationIgnored var actualSize: (() -> Void)?
    @ObservationIgnored var close: (() -> Void)?

    init(item: ClipboardItem) { self.item = item }

    var recognisedText: String? {
        guard let text = item.extractedText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    var link: URL? {
        guard item.type == .url, let address = item.url else { return nil }
        return URL(string: address)
    }

    func copyClip() {
        guard let content = item.pasteContent else { return }
        PasteService.write(content)
        ClipboardStore.shared.recordUse(item)
        Track.event("clip_copy", ["source": "viewer", "kind": item.type.rawValue])
        flash { $0.copied = $1 }
    }

    func copyRecognisedText() {
        guard let recognisedText else { return }
        PasteService.write(.text(recognisedText))
        Track.event("recognised_text_copy", ["source": "viewer"])
        flash { $0.copiedText = $1 }
    }

    /// Shows a tick for a moment.
    private func flash(_ set: @escaping @MainActor (ClipViewerModel, Bool) -> Void) {
        withAnimation(Motion.quick) { set(self, true) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self else { return }
            withAnimation(Motion.quick) { set(self, false) }
        }
    }
}

struct ClipViewerBar: View {
    let model: ClipViewerModel
    var maxWidth: CGFloat = 680

    private var paneWidth: CGFloat { min(maxWidth, 560) }

    var body: some View {
        VStack(spacing: 12) {
            if model.showsText, let text = model.recognisedText {
                recognised(text)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            controls
        }
        .padding(8)
        .animation(Motion.spring, value: model.showsText)
    }

    private var controls: some View {
        HStack(spacing: 2) {
            if model.isPicture {
                pictureControls
                separator
            }
            if let link = model.link {
                wordButton("arrow.up.right", L("Open Link")) { NSWorkspace.shared.open(link) }
            }
            if model.item.pasteContent != nil {
                wordButton(model.copied ? "checkmark" : "doc.on.doc", model.copied ? L("Copied") : L("Copy")) {
                    model.copyClip()
                }
            }
            separator
            iconButton("xmark", L("Close")) { model.close?() }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .glassSurface(in: Capsule())
        .fixedSize()
    }

    @ViewBuilder
    private var pictureControls: some View {
        if model.item.type == .image {
            wordButton("text.viewfinder", L("Text")) {
                model.showsText.toggle()
                if model.showsText { Track.event("recognised_text_open") }
            }
            .disabled(model.recognisedText == nil)
            .help(model.recognisedText == nil ? L("No text was found in this image.") : L("Recognised text"))
            separator
        }
        iconButton("minus", L("Zoom out")) { model.zoomOut?() }
        Button { model.actualSize?() } label: {
            Text(verbatim: "\(Int((model.zoom * 100).rounded()))%")
                .font(.callout.monospacedDigit())
                .contentTransition(.numericText())
                .animation(Motion.quick, value: model.zoom)
                .frame(minWidth: 46)
        }
        .buttonStyle(.hoverPlate(.white, hover: 0.14, press: 0.24, padding: 5, cornerRadius: 9))
        .help(L("Actual size"))
        iconButton("plus", L("Zoom in")) { model.zoomIn?() }
        iconButton("arrow.down.right.and.arrow.up.left", L("Fit to window")) { model.fit?() }
    }

    private var separator: some View {
        Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 18).padding(.horizontal, 5)
    }

    private func recognised(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L("Recognised text"), systemImage: "text.viewfinder")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 12)
                Button(model.copiedText ? L("Copied") : L("Copy Text")) { model.copyRecognisedText() }
                    .buttonStyle(.hoverPlate(.white, rest: 0.12, hover: 0.2, press: 0.28, padding: 6, cornerRadius: 9))
                    .font(.callout)
            }
            ReadingText(text: text, font: .systemFont(ofSize: 13), color: .white)
                .frame(height: ReadingText.height(of: text, font: .systemFont(ofSize: 13), width: paneWidth - 28, limit: 210))
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(width: paneWidth)
        // The pane lies on the picture itself. Over a white page the glass turned
        // pale grey and the white words on it were hard to read.
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func iconButton(_ symbol: String, _ tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 22, height: 20)
        }
        .buttonStyle(.hoverPlate(.white, hover: 0.14, press: 0.24, padding: 5, cornerRadius: 9))
        .help(tip)
        .accessibilityLabel(tip)
    }

    private func wordButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                Text(title).font(.callout)
            }
            .lineLimit(1)
            .frame(height: 20)
        }
        .buttonStyle(.hoverPlate(.white, hover: 0.14, press: 0.24, padding: 6, cornerRadius: 9))
    }
}

// MARK: - The reading card

/// A clip that is not a picture: its words, large enough to read, in a card of
/// their own size.
struct ClipReadingCard: View {
    let item: ClipboardItem

    private static let headerHeight: CGFloat = 66
    private static let swatchHeight: CGFloat = 150

    static func font(for item: ClipboardItem) -> NSFont {
        let size = 14 * AppSettings.shared.textSize.metricScale
        return item.type == .code ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
    }

    static func message(for item: ClipboardItem) -> String? {
        if item.type == .image { return L("The stored file for this clip could not be read.") }
        if item.isSensitive { return L("This item is stored encrypted and is not shown in previews.") }
        return nil
    }

    static func height(for item: ClipboardItem, width: CGFloat, limit: CGFloat) -> CGFloat {
        if message(for: item) != nil { return 210 }
        let text = ReadingText.height(of: item.displayBody, font: font(for: item), width: width - 48, limit: limit)
        let swatch = item.type == .color ? swatchHeight : 0
        return min(max(headerHeight + swatch + text + 44, 200), limit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ClipBadge(item: item, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.type.displayName).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .frame(height: Self.headerHeight)

            Divider()

            if let message = Self.message(for: item) {
                EmptyStateView(icon: item.isSensitive ? "lock" : "photo.badge.exclamationmark",
                               title: item.displayTitle, message: message)
            } else {
                if item.type == .color {
                    Color(clip: item.displayBody)
                        .frame(height: Self.swatchHeight)
                }
                ReadingText(text: item.displayBody, font: Self.font(for: item), color: .labelColor)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.elevated)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let app = item.sourceApp { parts.append(app) }
        parts.append(item.createdAt.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened, locale: LanguageBundle.locale)))
        return parts.joined(separator: " · ")
    }
}

/// Selectable text in a real text view. SwiftUI's `Text` lays the whole string
/// out at once, and a copied log file of a few megabytes stops the app; this
/// lays out what is on screen.
struct ReadingText: NSViewRepresentable {
    let text: String
    let font: NSFont
    let color: NSColor

    static func height(of text: String, font: NSFont, width: CGFloat, limit: CGFloat) -> CGFloat {
        // Enough of the text to fill any screen; the rest cannot change the answer.
        let sample = String(text.prefix(6000)) as NSString
        let box = sample.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return min(max(ceil(box.height) + 8, 24), limit)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.drawsBackground = false
            view.textContainerInset = .zero
            view.textContainer?.lineFragmentPadding = 0
            view.layoutManager?.allowsNonContiguousLayout = true
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text { view.string = text }
        view.font = font
        view.textColor = color
    }
}

// MARK: - Where the picture comes from

/// Marks a thumbnail on screen, so the viewer knows where to grow from and
/// where to go back to, however the clip was opened: by a click, Space or a menu.
final class ViewerAnchorView: NSView {
    @MainActor private static let all = NSHashTable<ViewerAnchorView>.weakObjects()

    var clipID: UUID?

    override init(frame: NSRect) {
        super.init(frame: frame)
        Self.all.add(self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The thumbnail's place on the screen; nothing when it cannot be seen.
    var screenRect: CGRect? {
        guard let window, window.isVisible, window.occlusionState.contains(.visible) || window.isKeyWindow,
              !isHiddenOrHasHiddenAncestor, bounds.width > 0 else { return nil }
        let seen = visibleRect
        guard seen.height >= bounds.height * 0.5 else { return nil }
        return window.convertToScreen(convert(bounds, to: nil))
    }

    /// The same clip can be listed in the window, the palette and the menu bar
    /// at once. The one in front is the one that was used.
    @MainActor
    static func find(_ id: UUID) -> ViewerAnchorView? {
        let candidates = all.allObjects.filter { $0.clipID == id && $0.screenRect != nil }
        return candidates.first { $0.window?.isKeyWindow == true }
            ?? candidates.max { ($0.window?.level.rawValue ?? 0) < ($1.window?.level.rawValue ?? 0) }
    }
}

private struct ViewerAnchor: NSViewRepresentable {
    let id: UUID

    func makeNSView(context: Context) -> ViewerAnchorView {
        let view = ViewerAnchorView(frame: .zero)
        view.clipID = id
        return view
    }

    func updateNSView(_ view: ViewerAnchorView, context: Context) { view.clipID = id }
}

private struct ViewerSource: ViewModifier {
    let id: UUID

    func body(content: Content) -> some View {
        content
            .opacity(ViewerState.shared.liftedID == id ? 0 : 1)
            .background(ViewerAnchor(id: id))
    }
}

extension View {
    /// The clip's thumbnail or badge: where the viewer opens from.
    func viewerSource(_ id: UUID) -> some View { modifier(ViewerSource(id: id)) }
}
