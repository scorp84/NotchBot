import SwiftUI
import AppKit
import Combine

enum NotchMode {
    case collapsed, peek, expanded

    var shape: NotchShape {
        NotchShape(topCornerRadius: 6, bottomCornerRadius: self == .collapsed ? 14 : 22)
    }
}
enum NotchTab { case agents, resources }

/// The main notch window controller.
///
/// The panel is a fixed, transparent canvas, top-aligned and big enough for the
/// largest state. It does not resize for animation. Its x is the bar's horizontal
/// placement. The visible shape stays centered in the canvas, so moving the panel
/// moves the bar and every hit target together. Only the SwiftUI notch shape morphs
/// between sizes (one spring drives width, height and corner radii together), which
/// keeps the animation on the render server instead of resizing a window every frame.
/// Everything outside the visible shape lets clicks through to the apps below.
///
/// Three sizes:
/// - **Collapsed**: wings either side of the camera. Narrow when nothing is going on,
///   wider while agents are busy.
/// - **Peek**: a short drop-down banner when an agent finishes or needs you.
/// - **Expanded**: the agent list or the resource queue, with a bounded scroll area.
class NotchWindow: NSObject {
    private enum DragArm {
        case idle
        case armed(startScreenX: CGFloat, startOffset: CGFloat)
        case dragging(startScreenX: CGFloat, startOffset: CGFloat)
    }

    private var panel: NotchPanel!
    private(set) var viewModel: NotchViewModel!
    private let store: AgentStore
    private var placement = NotchPlacement.centered
    private var drag: DragArm = .idle
    private var cancellables = Set<AnyCancellable>()
    private var peekWork: DispatchWorkItem?
    private var mouseTimer: Timer?
    private var rightClickMonitor: Any?
    private var dragMonitor: Any?
    private var outsideSince: Date?
    private var insideSince: Date?
    private var settingsMenuOpen = false
    private var trackingMenu = false

    /// Presents the menu-bar menu at a screen point. Set by the app delegate.
    var onOpenSettings: ((NSPoint) -> Void)?

    static let morph = Animation.spring(response: 0.42, dampingFraction: 0.82)

    private let shadowPadding: CGFloat = 24
    static let navigationHeight: CGFloat = 28
    static let navigationGap: CGFloat = 8
    private let expandedWidth: CGFloat = 440
    private let peekWidth: CGFloat = 400
    private let busyWings: CGFloat = 222
    private let quietWings: CGFloat = 196
    private let maxRows = 6
    private var resourceHeight: CGFloat = 220
    private var screenSize: CGSize = .zero

    private var trayInsets: CGFloat {
        viewModel.notchHeight + 8 + Self.navigationHeight + Self.navigationGap + 14
    }

    private var trayLimit: CGFloat {
        min(trayInsets + 406, screenSize.height - shadowPadding)
    }

    init(store: AgentStore) {
        self.store = store
        super.init()

        let screen = Self.notchScreen()
        screenSize = screen.frame.size
        let dims = Self.detectNotch(screen: screen)
        viewModel = NotchViewModel(notchWidth: dims.width, notchHeight: dims.height, shadowPadding: shadowPadding)
        let collapsed = size(for: .collapsed)
        placement = NotchPlacement.load(from: .standard)
            .clamped(screenFrame: screen.frame, shapeWidth: collapsed.width)
        viewModel.shapeSize = collapsed

        panel = NotchPanel(
            contentRect: canvasFrame(on: screen),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.ignoresMouseEvents = true

        let hostingView = NSHostingView(rootView: NotchContentView(
            viewModel: viewModel,
            store: store,
            onSelect: { [weak self] in self?.select($0) },
            onResourceHeight: { [weak self] in self?.updateResourceHeight($0) },
            onOpenSettings: { [weak self] in self?.onOpenSettings?(NSEvent.mouseLocation) }
        ))
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: panel.frame.size)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
        panel.orderFrontRegardless()

        // Grow / shrink as sessions, plan meters or connect buttons come and go.
        Publishers.CombineLatest4(
            store.$sessions
                .map { s in (s.count, s.contains { $0.state != .idle }) }
                .removeDuplicates { $0 == $1 },
            store.$cursorConnected.removeDuplicates(),
            store.$claudeConnected.removeDuplicates(),
            store.$plans.map(\.count).removeDuplicates()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.morph(to: self?.viewModel.mode ?? .collapsed) }
        .store(in: &cancellables)

        store.onPeek = { [weak self] event in self?.peek(event) }

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        // SwiftUI row menus can extend well outside the visible notch.
        for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] note in
                    self?.trackingMenu = note.name == NSMenu.didBeginTrackingNotification
                    if self?.trackingMenu == true { self?.outsideSince = nil }
                }
                .store(in: &cancellables)
        }

        startMouseWatch()
        startRightClickWatch()
        startDragWatch()
    }

    // MARK: - Geometry

    /// Prefer the built-in display (the one with the notch).
    private static func notchScreen() -> NSScreen {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private static func detectNotch(screen: NSScreen) -> (width: CGFloat, height: CGFloat) {
        // A display without a camera cutout needs no empty island between the wings.
        guard screen.safeAreaInsets.top > 0 else { return (0, 30) }
        var width: CGFloat = 185
        if let topLeft = screen.auxiliaryTopLeftArea, let topRight = screen.auxiliaryTopRightArea {
            width = screen.frame.width - topLeft.width - topRight.width + 4
        }
        return (width, screen.safeAreaInsets.top)
    }

    private func expandedHeight(rows: Int, connectRow: Bool, planRows: Int) -> CGFloat {
        let list: CGFloat = rows == 0 ? 56 : CGFloat(rows) * 40 + CGFloat(rows - 1) * 2
        // Header-to-list gap is already the +6. Plan rows add their own block plus the gap under it.
        let plans: CGFloat = planRows == 0 ? 0 : CGFloat(planRows) * 18 + CGFloat(planRows - 1) * 2 + 6
        return trayInsets + 22 + 6 + plans + list + (connectRow ? 28 : 0)
    }

    private func updateResourceHeight(_ height: CGFloat) {
        guard height > 0, viewModel.mode == .expanded, viewModel.tab == .resources else { return }
        resourceHeight = ceil(height)
        morph(to: .expanded)
    }

    /// The size of the visible black shape for a mode.
    private func size(for mode: NotchMode) -> CGSize {
        switch mode {
        case .collapsed:
            let wings = store.isBusy || !store.sessions.isEmpty ? busyWings : quietWings
            return CGSize(width: viewModel.notchWidth + wings, height: viewModel.notchHeight)
        case .peek:
            return CGSize(width: peekWidth, height: viewModel.notchHeight + 50)
        case .expanded:
            let rows = min(store.sessions.count, maxRows)
            let connect = !store.cursorConnected || !store.claudeConnected
            let height = viewModel.tab == .resources
                ? trayInsets + resourceHeight
                : expandedHeight(rows: rows, connectRow: connect, planRows: store.plans.count)
            return CGSize(width: min(expandedWidth, screenSize.width - 2 * NotchPlacement.edgeMargin),
                          height: min(height, trayLimit))
        }
    }

    /// Fixed canvas, top-aligned. Wide and tall enough for every state, plus room for the shadow.
    /// x is the bar's horizontal placement. The visible shape stays centered in this rect.
    private func canvasFrame(on screen: NSScreen) -> NSRect {
        let sf = screen.frame
        let w = max(expandedWidth, peekWidth, viewModel.notchWidth + busyWings) + shadowPadding * 2
        let h = trayLimit + shadowPadding
        return NSRect(x: sf.midX - w / 2 + placement.centerOffset, y: sf.maxY - h, width: w, height: h)
    }

    /// Where the visible shape currently is, in screen coordinates.
    private var shapeRect: NSRect {
        let s = viewModel.shapeSize
        let f = panel.frame
        return NSRect(x: f.midX - s.width / 2, y: f.maxY - s.height, width: s.width, height: s.height)
    }

    private func hitsShape(_ point: NSPoint) -> Bool {
        let rect = shapeRect
        guard rect.contains(point) else { return false }
        let local = CGPoint(x: point.x - rect.minX, y: rect.maxY - point.y)
        return viewModel.mode.shape.path(in: CGRect(origin: .zero, size: rect.size)).contains(local)
    }

    /// Top `notchHeight` points of the visible shape. Collapsed, that is the whole bar.
    /// The peek banner and the expanded tray sit below it, so their controls stay tappable.
    private var grabBand: NSRect {
        let shape = shapeRect
        let height = viewModel.notchHeight
        return NSRect(x: shape.minX, y: shape.maxY - height, width: shape.width, height: height)
    }

    /// Pulls an edge-parked bar inward when the shape about to show is wider.
    /// Moves the panel when that changes the origin, or when a new notch size changes the canvas.
    private func reclamp(shapeWidth: CGFloat) {
        let screen = Self.notchScreen()
        placement = placement.clamped(screenFrame: screen.frame, shapeWidth: shapeWidth)
        let frame = canvasFrame(on: screen)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true, animate: false)
    }

    private func morph(to mode: NotchMode) {
        let target = size(for: mode)
        guard viewModel.mode != mode || viewModel.shapeSize != target else { return }
        reclamp(shapeWidth: target.width)
        withAnimation(Self.morph) {
            viewModel.mode = mode
            viewModel.shapeSize = target
        }
    }

    @objc private func screensChanged() {
        let screen = Self.notchScreen()
        screenSize = screen.frame.size
        let dims = Self.detectNotch(screen: screen)
        viewModel.notchWidth = dims.width
        viewModel.notchHeight = dims.height
        let target = size(for: viewModel.mode)
        reclamp(shapeWidth: target.width)
        viewModel.shapeSize = target
    }

    // MARK: - Mouse

    /// Polls the pointer (cheap, and immune to lost enter/exit events): lets clicks through
    /// outside the shape, opens on hover, and closes shortly after the pointer leaves.
    private func startMouseWatch() {
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.mouseTick() }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer
    }

    /// Right-click opens settings unless the resource list handles the click.
    private func startRightClickWatch() {
        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            guard let self, !self.settingsMenuOpen, let open = self.onOpenSettings else { return event }
            let point = NSEvent.mouseLocation
            guard self.hitsShape(point) else { return event }
            // Let waiting rows present their own reorder menu.
            if self.viewModel.isExpanded, self.viewModel.tab == .resources, !self.grabBand.contains(point) {
                return event
            }
            // Menu tracking must not start inside the monitor.
            DispatchQueue.main.async { open(point) }
            return nil
        }
    }

    /// Left-drag on the grab band slides the bar. Events pass through so a click can still tap.
    private func startDragWatch() {
        dragMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            self?.handleDrag(event)
            return event
        }
    }

    private func handleDrag(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            guard event.clickCount < 2 else { return }
            guard case .idle = drag else { return }
            let point = NSEvent.mouseLocation
            guard grabBand.contains(point) else { return }
            drag = .armed(startScreenX: point.x, startOffset: placement.centerOffset)
        case .leftMouseDragged:
            switch drag {
            case .idle:
                return
            case .armed(let startX, let startOffset):
                let dx = NSEvent.mouseLocation.x - startX
                guard abs(dx) >= NotchPlacement.dragThreshold else { return }
                drag = .dragging(startScreenX: startX, startOffset: startOffset)
                NSCursor.closedHand.push()
                applyDrag(startOffset + dx)
            case .dragging(let startX, let startOffset):
                applyDrag(startOffset + (NSEvent.mouseLocation.x - startX))
            }
        case .leftMouseUp:
            switch drag {
            case .dragging:
                let screen = Self.notchScreen()
                placement = placement.snapped().clamped(
                    screenFrame: screen.frame,
                    shapeWidth: viewModel.shapeSize.width
                )
                panel.setFrame(canvasFrame(on: screen), display: true, animate: false)
                panel.ignoresMouseEvents = false
                placement.save(to: .standard)
                NSCursor.closedHand.pop()
                drag = .idle
            case .armed:
                drag = .idle
            case .idle:
                break
            }
        default:
            break
        }
    }

    private func applyDrag(_ offset: CGFloat) {
        let screen = Self.notchScreen()
        placement = NotchPlacement(centerOffset: offset).clamped(
            screenFrame: screen.frame,
            shapeWidth: viewModel.shapeSize.width
        )
        panel.setFrame(canvasFrame(on: screen), display: true, animate: false)
        panel.ignoresMouseEvents = false
    }

    /// Shows `menu` with its top-left at `screenPoint`. Blocks until it closes.
    func popUp(_ menu: NSMenu, at screenPoint: NSPoint) {
        guard let view = panel.contentView, !settingsMenuOpen else { return }
        settingsMenuOpen = true
        outsideSince = nil
        let windowPoint = panel.convertFromScreen(NSRect(origin: screenPoint, size: .zero)).origin
        let viewPoint = view.convert(windowPoint, from: nil)
        menu.popUp(positioning: nil, at: viewPoint, in: view)
        settingsMenuOpen = false
    }

    private func mouseTick() {
        if case .dragging = drag {
            panel.ignoresMouseEvents = false
            return
        }

        // The menu hangs below the notch, outside the shape. Leave the tray
        // where it is until the menu closes.
        if settingsMenuOpen || trackingMenu { return }

        let p = NSEvent.mouseLocation
        // The grace area keeps the tray open, but must never intercept clicks below it.
        let hit = hitsShape(p)
        let inside = hit || (viewModel.isExpanded && mouseInside)
        if panel.ignoresMouseEvents == hit { panel.ignoresMouseEvents = !hit }

        if inside {
            outsideSince = nil
            if insideSince == nil { insideSince = Date() }
            // A short dwell so sweeping past the menu bar doesn't pop it open.
            if viewModel.mode != .expanded, Date().timeIntervalSince(insideSince!) > 0.08 { expand() }
        } else {
            insideSince = nil
            guard viewModel.mode == .expanded else { return }
            if outsideSince == nil { outsideSince = Date() }
            if Date().timeIntervalSince(outsideSince!) > 0.35 { collapse() }
        }
    }

    private var mouseInside: Bool {
        shapeRect.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation)
    }

    // MARK: - Expand / Peek / Collapse

    func expand() {
        peekWork?.cancel()
        outsideSince = nil
        guard viewModel.mode != .expanded else { return }
        if viewModel.mode == .peek || !store.waiting.isEmpty { viewModel.tab = .agents }
        viewModel.peek = nil
        morph(to: .expanded)
    }

    private func select(_ tab: NotchTab) {
        viewModel.tab = tab
        morph(to: .expanded)
    }

    func open(_ tab: NotchTab, preview: Bool = false) {
        peekWork?.cancel()
        viewModel.peek = nil
        select(tab)
        // Give the pointer time to travel from the status menu. The preview
        // stays open until the first visit, then behaves like a normal tray.
        outsideSince = preview ? .distantFuture : Date().addingTimeInterval(3)
    }

    #if DEBUG
    /// Export only NotchBot's own native view for inspection while the display sleeps.
    func writePreviewPNG(to path: String) {
        guard let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        do { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        catch { NSLog("Resource preview export failed: %@", error.localizedDescription) }
    }
    #endif

    func collapse() {
        guard viewModel.mode != .collapsed else { return }
        morph(to: .collapsed)
        viewModel.peek = nil
    }

    /// Drop down a short banner, then tuck it away again unless the user hovers it.
    func peek(_ event: PeekEvent) {
        guard viewModel.mode != .expanded else { return }
        viewModel.peek = event
        morph(to: .peek)

        peekWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.hitsShape(NSEvent.mouseLocation), self.viewModel.mode == .peek else { return }
            self.collapse()
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (event.kind == .finished ? 4.5 : 7), execute: work)
    }

    // MARK: - Show / Hide / Destroy

    func hide() { panel.orderOut(nil) }
    func show() { panel.orderFrontRegardless() }
    var isVisible: Bool { panel.isVisible }

    func destroy() {
        mouseTimer?.invalidate()
        mouseTimer = nil
        if let rightClickMonitor {
            NSEvent.removeMonitor(rightClickMonitor)
            self.rightClickMonitor = nil
        }
        if let dragMonitor {
            NSEvent.removeMonitor(dragMonitor)
            self.dragMonitor = nil
        }
        if case .dragging = drag {
            NSCursor.closedHand.pop()
            drag = .idle
        }
        cancellables.removeAll()
        NotificationCenter.default.removeObserver(self)
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }
}

/// Observable state shared between NotchWindow and SwiftUI views.
class NotchViewModel: ObservableObject {
    @Published var mode: NotchMode = .collapsed
    @Published var tab: NotchTab = .agents
    @Published var peek: PeekEvent?
    @Published var shapeSize: CGSize = .zero
    @Published var notchWidth: CGFloat
    @Published var notchHeight: CGFloat
    let shadowPadding: CGFloat

    var isExpanded: Bool { mode == .expanded }

    init(notchWidth: CGFloat = 185, notchHeight: CGFloat = 32, shadowPadding: CGFloat = 20) {
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
        self.shadowPadding = shadowPadding
    }
}
