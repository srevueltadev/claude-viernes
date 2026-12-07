import Cocoa

// MARK: - Touch Bar or not

enum Hardware {
    /// Macs with a Touch Bar run TouchBarServer.
    static let hasTouchBar = ClaudePresence.processRunning(named: "TouchBarServer")
}

// MARK: - The island: Claude Viernes at the top of the screen
//
// For Macs without a Touch Bar (or anyone who'd rather have it on screen): a black pill at the top
// centre that hugs the notch, or stands in for one. Collapsed it shows the mascot and a few characters
// of status; hover or click it and it opens the same pages the Touch Bar has. It opens on its own while
// Claude needs you, and for a moment when Claude finishes. It never takes the keyboard, so slash
// commands still go to the app running Claude.

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class Island: NSObject {
    struct Geometry {
        var screen: NSScreen
        var band: CGFloat      // height of the menu bar / notch
        var notch: CGFloat     // width of the notch, 0 without one
        var hasNotch: Bool { notch > 0 }
    }

    let model: StatusModel
    let panel: IslandPanel
    let view: IslandView
    private let strip: [NSView]
    private let stripWidth: CGFloat
    private var stripTop: NSLayoutConstraint!
    private(set) var expanded = false
    private(set) var geometry: Geometry
    private var visible = false
    private var hovering = false
    private var pinned = false            // stays open while Claude needs you
    private var openUntil = 0.0           // opened on its own (done, preview) until then
    private var hoverWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?

    static let wing: CGFloat = 64         // room each side of the notch
    static let pillWidth: CGFloat = 250   // without a notch
    static let pad: CGFloat = 14

    init(model: StatusModel, pageHost: NSView, nav: NSView, pageWidth: CGFloat, navWidth: CGFloat) {
        self.model = model
        strip = [pageHost, nav]
        stripWidth = pageWidth + 8 + navWidth
        geometry = Self.currentGeometry()
        view = IslandView(model: model)
        panel = IslandPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 30),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .statusBar   // above the menu bar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = view
        view.island = self

        for v in strip {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
            v.isHidden = true
            v.alphaValue = 0
        }
        stripTop = pageHost.topAnchor.constraint(equalTo: view.topAnchor, constant: geometry.band + 6)
        NSLayoutConstraint.activate([
            stripTop,
            pageHost.leadingAnchor.constraint(equalTo: view.centerXAnchor, constant: -stripWidth / 2),
            nav.leadingAnchor.constraint(equalTo: pageHost.trailingAnchor, constant: 8),
            nav.centerYAnchor.constraint(equalTo: pageHost.centerYAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        layout(animate: false)
    }

    /// The screen with the notch (else the one with the menu bar) and its menu bar / notch size.
    static func currentGeometry() -> Geometry {
        let screens = NSScreen.screens
        if #available(macOS 12, *),
           let s = screens.first(where: { $0.safeAreaInsets.top > 0 }),
           let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            return Geometry(screen: s, band: s.safeAreaInsets.top, notch: max(0, s.frame.width - l.width - r.width))
        }
        let s = screens.first ?? NSScreen.main!
        let menuBar = s.frame.maxY - s.visibleFrame.maxY
        return Geometry(screen: s, band: menuBar >= 20 ? menuBar : 24, notch: 0)
    }

    @objc private func screensChanged() { layout(animate: false) }

    private var collapsedWidth: CGFloat { geometry.hasNotch ? geometry.notch + 2 * Self.wing : Self.pillWidth }

    private func layout(animate: Bool) {
        geometry = Self.currentGeometry()
        view.geometry = geometry
        stripTop.constant = geometry.band + 6
        let w = expanded ? max(collapsedWidth, stripWidth + 2 * Self.pad) : collapsedWidth
        let h = expanded ? geometry.band + 6 + 30 + 10 : geometry.band
        let sf = geometry.screen.frame
        let f = NSRect(x: (sf.midX - w / 2).rounded(), y: sf.maxY - h, width: w, height: h)
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(f, display: true)
            }
        } else {
            panel.setFrame(f, display: true)
        }
        view.needsDisplay = true
    }

    // MARK: Showing

    private var greeted = false

    func show() {
        visible = true
        panel.orderFrontRegardless()
        // The first time it appears, open for a moment so you notice where it lives.
        if !greeted {
            greeted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.peek(3) }
        }
    }

    func hide() {
        visible = false
        pinned = false
        openUntil = 0
        if expanded { setExpanded(false) }
        panel.orderOut(nil)
    }

    func tick() {
        // Open, the band is plain black and the pages below draw themselves.
        if visible, !expanded { view.advance() }
    }

    private func setExpanded(_ on: Bool) {
        guard on != expanded else { return }
        expanded = on
        if on {
            layout(animate: true)
            strip.forEach { $0.isHidden = false }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                strip.forEach { $0.animator().alphaValue = 1 }
            }
        } else {
            strip.forEach { $0.alphaValue = 0; $0.isHidden = true }
            layout(animate: true)
        }
        view.expandedChanged()
    }

    func expand() {
        collapseWork?.cancel()
        setExpanded(true)
    }

    /// Closes unless something keeps it open: the pointer over it, Claude waiting, or a timed peek.
    func collapseIfIdle() {
        guard !hovering, !pinned, CACurrentMediaTime() >= openUntil else { return }
        setExpanded(false)
    }

    private func scheduleCollapse(after secs: Double) {
        collapseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.collapseIfIdle() }
        collapseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: w)
    }

    /// Opens for a few seconds on its own (Done, animation previews).
    func peek(_ secs: Double) {
        openUntil = CACurrentMediaTime() + secs
        expand()
        scheduleCollapse(after: secs + 0.1)
    }

    func moodChanged(_ m: Mood) {
        switch m {
        case .waiting:
            pinned = true          // keep Yes / No in reach until Claude moves on
            expand()
        case .done:
            pinned = false
            if !FocusMode.isOn { peek(4) }   // a Focus is on: no popping up just to say it's done
        default:
            pinned = false
            scheduleCollapse(after: 0.4)
        }
    }

    // MARK: Pointer

    func pointerEntered() {
        hovering = true
        collapseWork?.cancel()
        guard !expanded else { return }
        hoverWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.hovering else { return }
            self.expand()
        }
        hoverWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: w)   // a pointer passing by doesn't open it
    }

    func pointerExited() {
        hovering = false
        hoverWork?.cancel()
        scheduleCollapse(after: 0.5)
    }

    func clickedBand() {
        if expanded {
            pinned = false
            openUntil = 0
            hovering = false
            setExpanded(false)
        } else {
            openUntil = CACurrentMediaTime() + 3   // stays open after a click even without hovering
            expand()
            scheduleCollapse(after: 3.1)
        }
    }
}

final class IslandView: NSView {
    weak var island: Island?
    let model: StatusModel
    var geometry = Island.currentGeometry() { didSet { needsLayout = true } }
    private static let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let shortFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    /// The mascot animates every frame in a layer of its own; the black band and its text are
    /// redrawn only when the text changes (a few times a second at most).
    private var mascot: PartView!
    private var lastText = ""

    init(model: StatusModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        mascot = PartView { [unowned self] c, b in
            Renderer.draw(c, bounds: b, scene: self.model.scene(), compact: true)
        }
        addSubview(mascot)
    }

    /// Where the closed band shows the mascot.
    private var mascotRect: CGRect {
        let band = geometry.band
        let mh = max(16, band - 4), mw = (46 * mh / 30).rounded()
        return CGRect(x: 12, y: (band - mh) / 2, width: mw, height: mh)
    }

    override func layout() {
        super.layout()
        mascot.frame = mascotRect
    }

    /// Called every frame while the island is closed.
    func advance() {
        mascot.needsDisplay = true
        let (short, _) = model.shortStatus()
        let key = geometry.hasNotch ? short : short + "\n" + model.scene().title
        if key != lastText {
            lastText = key
            needsDisplay = true
        }
    }

    func expandedChanged() {
        mascot.isHidden = island?.expanded == true
        lastText = ""
        needsDisplay = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { island?.pointerEntered() }
    override func mouseExited(with event: NSEvent) { island?.pointerExited() }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y <= geometry.band { island?.clickedBand() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds
        let expanded = island?.expanded == true
        // Square top (flush with the screen edge), rounded bottom, like the notch.
        let radius = expanded ? 16 : min(11, r.height / 2)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: r.minX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        path.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: radius)
        path.closeSubpath()
        c.addPath(path)
        c.setFillColor(CGColor(gray: 0, alpha: 1))
        c.fillPath()

        // The band: mascot on the left, a few characters of status on the right.
        // Open, the page below already says it all, so the band stays plain black.
        guard !expanded else { return }
        // The mascot draws itself (see advance()).
        let band = geometry.band
        let scene = model.scene()
        let mw = mascotRect.width

        let (short, color) = model.shortStatus()
        var rightEdge = r.maxX - 12
        if !short.isEmpty {
            let s = NSAttributedString(string: short, attributes: [.font: Self.shortFont, .foregroundColor: color])
            let sz = s.size()
            rightEdge -= sz.width
            s.draw(at: NSPoint(x: rightEdge, y: (band - sz.height) / 2))
            rightEdge -= 8
        }
        // No notch in the way: the status word fits between them.
        if !geometry.hasNotch {
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let t = NSAttributedString(string: scene.title, attributes: [.font: Self.titleFont, .foregroundColor: NSColor.white, .paragraphStyle: para])
            let x = 12 + mw + 8
            let th = t.size().height
            t.draw(with: NSRect(x: x, y: (band - th) / 2, width: max(0, rightEdge - x), height: th),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}

/// The page switcher, clickable in the island even though the island never takes focus.
final class FirstClickSegmentedControl: NSSegmentedControl {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
