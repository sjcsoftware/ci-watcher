import AppKit
import CIWatcherCore

@MainActor
final class WatcherApp: NSObject, NSApplicationDelegate {
    private let state: StripState
    private let coordinator: PollCoordinator
    private let navigator = BrowserNavigator(adapter: MacBrowser())
    private let hover: HoverCard
    private var pollTask: Task<Void, Never>?
    private var expiryTimer: Timer?
    private var status: NSStatusItem?
    private let strip = StripView()
    private var marks: [RunGroup.Identity: MarkView] = [:]

    override init() {
        let clock = SystemWatcherClock()
        let ignored = IgnoredRepositories.currentUser
        state = StripState(clock: clock, ignoredRepositories: ignored)
        coordinator = PollCoordinator(client: GitHubAPI(), clock: clock, ignoredRepositories: ignored)
        hover = HoverCard(clock: clock)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: 0)
        status.isVisible = false
        status.behavior = []
        if let button = status.button {
            // Give the native button an intrinsic height for its custom hit areas.
            button.image = NSImage(size: NSSize(width: 1, height: NSStatusBar.system.thickness),
                                   flipped: false) { _ in true }
            (button.cell as? NSButtonCell)?.highlightsBy = []
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityElement(false)
            button.addSubview(strip)
        }
        strip.autoresizingMask = [.height]
        self.status = status
        state.onRender = { [weak self] in self?.render($0) }
        pollTask = Task { [coordinator, weak self] in
            await coordinator.run { [weak self] update in
                self?.state.apply(update)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTask?.cancel()
        expiryTimer?.invalidate()
    }

    private func render(_ groups: [RunGroup]) {
        scheduleExpiry()
        guard let status, let button = status.button else { return }
        let ids = Set(groups.map(\.identity))
        for id in Set(marks.keys).subtracting(ids) {
            hover.hide(ifShowing: id)
            marks.removeValue(forKey: id)?.removeFromSuperview()
        }
        let width = max(0, groups.count * 28 - 4)
        let height = max(button.bounds.height, NSStatusBar.system.thickness)
        if groups.isEmpty, status.isVisible { status.isVisible = false }
        if status.length != CGFloat(width) { status.length = CGFloat(width) }
        if !groups.isEmpty, !status.isVisible { status.isVisible = true }
        let frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: height)
        if strip.frame != frame { strip.frame = frame }
        var order: [MarkView] = []
        for (index, group) in groups.enumerated() {
            let mark = marks[group.identity] ?? makeMark(group)
            mark.place(in: CGRect(x: CGFloat(index * 28), y: 0, width: 24, height: strip.bounds.height))
            mark.update(group)
            order.append(mark)
        }
        strip.setAccessibilityChildren(order)
        if let id = hover.shownID, let mark = marks[id] { hover.show(mark.group, under: mark) }
    }

    private func scheduleExpiry() {
        // A group remains visible through the exact five-minute cutoff.
        let fireDate = state.nextExpiration?.addingTimeInterval(0.001)
        if expiryTimer?.fireDate == fireDate { return }
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard let fireDate else { return }
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.expiryTimer = nil
                self?.state.apply(.renderCached)
            }
        }
        expiryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func statusClicked() {
        guard let event = NSApp.currentEvent,
              let window = strip.window else { return }
        let pointer = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let point = strip.convert(pointer, from: nil)
        guard let mark = marks.values.first(where: { $0.frame.contains(point) }) else { return }
        let secondary = event.type == .rightMouseUp || event.modifierFlags.contains(.control)
        handleClick(mark.group.identity, secondary ? .secondary : .primary)
    }

    private func handleClick(_ identity: RunGroup.Identity, _ click: StripState.Click) {
        hover.hide()
        if let snapshot = state.click(identity, click) {
            Task { [navigator] in await navigator.navigate(to: snapshot) }
        }
    }

    private func makeMark(_ group: RunGroup) -> MarkView {
        let mark = MarkView(group: group)
        mark.entered = { [weak self] mark in self?.hover.show(mark.group, under: mark) }
        mark.exited = { [weak self] mark in self?.hover.hide(ifShowing: mark.group.identity) }
        mark.clicked = { [weak self] mark, click in self?.handleClick(mark.group.identity, click) }
        marks[group.identity] = mark
        strip.addSubview(mark)
        return mark
    }
}

@MainActor
private final class StripView: NSView {
    // The native status button receives clicks. The marks only track hover and accessibility actions.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class MarkView: NSView {
    private(set) var group: RunGroup
    var entered: ((MarkView) -> Void)?
    var exited: ((MarkView) -> Void)?
    var clicked: ((MarkView, StripState.Click) -> Void)?
    private let icon = IconView()
    private var tracking: NSTrackingArea?

    init(group: RunGroup) {
        self.group = group
        super.init(frame: .zero)
        icon.wantsLayer = true
        icon.alphaValue = 0.92
        addSubview(icon)
        icon.autoresizingMask = [.width, .height]
        autoresizingMask = [.height]
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Open in browser", target: self, selector: #selector(openRun)),
            NSAccessibilityCustomAction(name: "Dismiss", target: self, selector: #selector(dismissRun))
        ])
        update(group)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ group: RunGroup) {
        self.group = group
        icon.color = group.markColor
        setAccessibilityLabel(group.accessibilityTitle)
    }

    func place(in frame: CGRect) {
        if self.frame != frame { self.frame = frame }
        if icon.frame != bounds { icon.frame = bounds }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        fade(to: 1)
        entered?(self)
    }

    override func mouseExited(with event: NSEvent) {
        fade(to: 0.92)
        exited?(self)
    }

    override func accessibilityPerformPress() -> Bool { openRun() }

    @objc private func openRun() -> Bool {
        clicked?(self, .primary)
        return true
    }

    @objc private func dismissRun() -> Bool {
        clicked?(self, .secondary)
        return true
    }

    private func fade(to opacity: CGFloat) {
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = 0.2
            icon.animator().alphaValue = opacity
        }
    }
}

@MainActor
private final class IconView: NSView {
    var color = NSColor.clear {
        didSet { if color != oldValue { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let path = Invertocat.path.copy() as! NSBezierPath
        let size = min(18, bounds.width, bounds.height - 2)
        guard size > 0 else { return }
        path.transform(using: AffineTransform(m11: size / 98, m12: 0, m21: 0, m22: size / 96,
                                              tX: bounds.midX - size / 2, tY: bounds.midY - size / 2))
        color.setFill()
        path.fill()
    }
}
