import AppKit

public enum SelectionMode {
    case area
    /// An area that stays on screen after the drag until Return, Enter, the start button or a
    /// scroll over it confirms it, or a new drag replaces it: the region a scrolling capture
    /// follows. The window under the pointer is highlighted, and a click with no drag selects
    /// the area it covers. It opens on the area `previousWindow` covers now, as a window
    /// selection, while that window is among `windows`; otherwise on `previous`, the last
    /// scrolling capture's region; either way already waiting to be started.
    case scrollingArea(
        previous: ScrollRegion?, previousWindow: CGWindowID?, windows: [CapturableWindow])
    case window(windows: [CapturableWindow])
    /// An area that stays on screen, with a bar of `choices` over it, until one is picked. It
    /// opens on `previous`, the area last picked from the bar.
    case modeBar(previous: ScrollRegion?, choices: [ModeChoice])
    /// The area to record: one that stays on screen until Return, Enter or its Record button
    /// confirms it. A click with no drag selects the area the window under it covers, `F` the
    /// whole display under the pointer. It opens on `previous`, the last recorded area.
    case recordingArea(previous: ScrollRegion?, windows: [CapturableWindow])

    /// Modes that drag a rectangle.
    var isArea: Bool {
        switch self {
        case .area, .scrollingArea, .modeBar, .recordingArea: true
        case .window: false
        }
    }

    /// Modes whose rectangle stays on screen after the drag, to be moved, resized or replaced.
    var settles: Bool {
        switch self {
        case .scrollingArea, .modeBar, .recordingArea: true
        case .area, .window: false
        }
    }

    /// The windows a press can pick, highlighted under the pointer.
    var windows: [CapturableWindow] {
        switch self {
        case .window(let windows), .recordingArea(_, let windows),
            .scrollingArea(_, _, let windows):
            windows
        case .area, .modeBar: []
        }
    }

    /// Modes where a click with no drag selects the area of the window under it.
    var picksWindows: Bool {
        switch self {
        case .scrollingArea, .recordingArea: true
        case .area, .window, .modeBar: false
        }
    }
}

/// One capture mode on the mode bar.
public struct ModeChoice: Sendable {
    public let id: UInt32
    public let title: String
    /// An SF Symbol name.
    public let symbol: String
    /// The mode's hotkey as shown, e.g. `⌘⇧4`; nil when unbound.
    public let shortcut: String?
    /// Runs on the selected area, so is unavailable while nothing is selected.
    public let usesArea: Bool

    public init(id: UInt32, title: String, symbol: String, shortcut: String?, usesArea: Bool) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.usesArea = usesArea
    }
}

public enum SelectionResult {
    case area(DisplayStill, pixelRect: CGRect)
    /// Recording-area or scrolling-area mode, confirmed by Return, Enter or the start button on
    /// the area a click on `window` selected, unmoved and unresized: a window recording or a
    /// scrolling window. Any other area there finishes as `area`.
    case windowArea(CapturableWindow, DisplayStill, pixelRect: CGRect)
    /// Scrolling-area or mode-bar mode, started by the user scrolling over the selection: they
    /// scroll. `window` is the window whose area a click selected, while the selection is still
    /// exactly that area; nil for a drawn, moved or resized area, and always from the mode bar.
    case scrolledArea(DisplayStill, pixelRect: CGRect, window: CapturableWindow?)
    case window(CapturableWindow)
    /// A choice from the mode bar that runs on the selected area.
    case chosenArea(id: UInt32, DisplayStill, pixelRect: CGRect)
    /// A choice from the mode bar that ignores the area: the overlay stays up, so the next
    /// `run` presents the same stills in that mode.
    case chosen(id: UInt32)
    case cancelled
}

/// One borderless window per display showing that display's frozen still. Area mode drags a
/// rectangle (Space held moves it); scrolling-area mode keeps the rectangle until Return, Enter,
/// its start button or a scroll over it, and highlights the window a click would select; mode-bar
/// mode keeps it under a bar of capture modes until one is picked;
/// window mode highlights the window under the cursor; recording-area mode keeps the rectangle
/// until Return, Enter or its Record button, and highlights the window a click would select. A
/// rectangle kept on screen moves when dragged from inside and resizes when dragged by an edge or
/// corner. Esc cancels.
///
/// `cover` puts the windows up clear before the stills exist, so a press made while they are
/// taken lands on the overlay instead of the window beneath, where it would activate that app and
/// cancel the capture; `run` fills them and honours that press.
@MainActor
public final class SelectionOverlay {
    private var windows: [OverlayWindow] = []
    private var continuation: CheckedContinuation<SelectionResult, Never>?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    /// The outcome when the overlay finished before `run` waited on it.
    private var result: SelectionResult?
    /// What `run` waits for before taking the keys from the frontmost app, which can change how
    /// its windows and menus show: that app's window stills, still being taken while the overlay
    /// shows.
    public var takesKeysAfter: (() async -> Void)?

    public init() {}

    /// Shows the overlay clear on every display, catching the pointer; nothing once it
    /// is up or finished.
    public func cover() {
        guard windows.isEmpty, result == nil else { return }
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            let window = OverlayWindow(
                displayID: displayID, frame: screen.frame,
                finish: { [weak self] result in self?.finish(result) },
                beginDrag: { [weak self] origin in
                    self?.clearSelections(except: origin) ?? false
                },
                wholeDisplay: { [weak self] in self?.finishWithDisplayUnderPointer() })
            windows.append(window)
            window.orderFrontRegardless()
        }
        NSCursor.crosshair.push()
        // Another app activating (it takes the keys, so Esc would never arrive) or a display
        // change (the stills no longer match the screens) must not strand the full-screen overlay.
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(.cancelled) }
            })
        workspaceObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let app =
                    note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app != .current else { return }
                MainActor.assumeIsolated { self?.finish(.cancelled) }
            })
    }

    /// Fills the overlay with `stills`, covering first if `cover` wasn't called, and waits for
    /// the selection.
    public func run(mode: SelectionMode, stills: [DisplayStill]) async -> SelectionResult {
        guard !stills.isEmpty else {
            close()
            return .cancelled
        }
        cover()
        if let result { return result }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            for window in windows {
                if let still = stills.first(where: { $0.displayID == window.displayID }) {
                    window.present(still: still, mode: mode)
                } else {
                    window.orderOut(nil)
                }
                if self.continuation == nil { break }  // a press made while covering finished it
            }
            // A selection reopened on another display takes the keys and the mode bar there.
            let settled = windows.first(where: \.overlayView.isSettled)
            if let settled { _ = clearSelections(except: settled.overlayView) }
            // On the next turn, once the stills are on screen under the pointer.
            DispatchQueue.main.async { [weak self] in self?.showPointer() }
            Task { await takeKeys(keying: settled) }
        }
    }

    /// Once `takesKeysAfter` is done, so the stills show the frontmost app as it was, gives the
    /// keys to `settled`, or else to the display under the pointer, leaving that app active.
    private func takeKeys(keying settled: OverlayWindow?) async {
        await takesKeysAfter?()
        guard continuation != nil else { return }
        let mouse = NSEvent.mouseLocation
        (settled ?? windows.first { $0.frame.contains(mouse) } ?? windows.first)?.makeKey()
        showPointer()
    }

    /// The pointer for the overlay under the mouse, as `OverlayView.showPointer` gives it.
    private func showPointer() {
        guard continuation != nil else { return }
        let mouse = NSEvent.mouseLocation
        windows.first { $0.isVisible && $0.frame.contains(mouse) }?.overlayView.showPointer()
    }

    /// Ends the waiting `run` cancelled but keeps the overlay up, so the next `run` presents the
    /// same stills in another mode.
    public func interrupt() {
        handOff(.cancelled)
    }

    /// Ends the waiting `run` with `result`, keeping the overlay up for the next.
    private func handOff(_ result: SelectionResult) {
        guard self.result == nil, let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: result)
    }

    /// Runs `body` with the windows out of its way, for an alert they would cover.
    public func aside<T>(_ body: () -> T) -> T {
        let shown = windows.filter(\.isVisible)
        for window in shown { window.orderOut(nil) }
        defer { for window in shown { window.orderFrontRegardless() } }
        return body()
    }

    /// Takes the overlay down, cancelled once it hasn't finished.
    public func close() {
        finish(.cancelled)
        dismiss()
    }

    /// Takes down windows a capture started by scrolling left up: it keeps them until its first
    /// frame, so wheel events land on the frozen screen rather than moving the page first.
    public func dismiss() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
    }

    /// One live selection: a drag starting on one display clears the others' settled rectangles
    /// and mode bars. True when one of them was settled, so the press counts as clearing it.
    private func clearSelections(except origin: OverlayView) -> Bool {
        var cleared = false
        for window in windows where window.overlayView !== origin {
            cleared = window.overlayView.clearSettledSelection() || cleared
        }
        return cleared
    }

    /// Finishes with the whole still of the display under the pointer, whichever window has the
    /// keys.
    private func finishWithDisplayUnderPointer() {
        let mouse = NSEvent.mouseLocation
        let shown = windows.filter(\.isVisible)
        (shown.first { $0.frame.contains(mouse) } ?? shown.first { $0.isKeyWindow })?
            .overlayView.finishWithWholeStill()
    }

    private func finish(_ result: SelectionResult) {
        if case .chosen = result { return handOff(result) }
        guard self.result == nil else { return }
        self.result = result
        if !windows.isEmpty { NSCursor.pop() }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        if case .scrolledArea = result {} else { dismiss() }
        continuation?.resume(returning: result)
        continuation = nil
    }
}

final class OverlayWindow: NSPanel {
    let displayID: CGDirectDisplayID
    let overlayView: OverlayView

    init(
        displayID: CGDirectDisplayID, frame: CGRect,
        finish: @escaping (SelectionResult) -> Void,
        beginDrag: @escaping (OverlayView) -> Bool,
        wholeDisplay: @escaping () -> Void
    ) {
        self.displayID = displayID
        overlayView = OverlayView(
            size: frame.size, finish: finish, beginDrag: beginDrag, wholeDisplay: wholeDisplay)
        // Non-activating: it takes the keys while the app in front stays active.
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        hidesOnDeactivate = false
        // Gone the moment it is ordered out: a panel otherwise fades out over about 300 ms,
        // still on top and taking events, so it would swallow the first wheel event a
        // scrolling capture posts at the page beneath.
        animationBehavior = .none
        level = .screenSaver
        // Clear until the still arrives; set explicitly, so the clear window still takes clicks.
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = false
        hasShadow = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        setFrame(frame, display: false)
        isReleasedWhenClosed = false
        contentView = overlayView
        initialFirstResponder = overlayView
        makeFirstResponder(overlayView)
    }

    override var canBecomeKey: Bool { true }

    /// Shows `still` in `mode`, on the display's frame as the still saw it, with the pointer at
    /// `mouse`, an AppKit global point.
    func present(
        still: DisplayStill, mode: SelectionMode, mouse: CGPoint = NSEvent.mouseLocation
    ) {
        setFrame(still.frame, display: false)
        overlayView.present(still: still, mode: mode, mouse: mouse)
    }
}

final class OverlayView: NSView {
    /// Nil while covering, before the still arrives.
    private var still: DisplayStill?
    private var mode: SelectionMode?
    private var image: NSImage?
    private let finish: (SelectionResult) -> Void
    private let beginDrag: (OverlayView) -> Bool
    /// Recording-area mode's `F`: finishes with the display under the pointer, which need not
    /// be this one.
    private let wholeDisplay: () -> Void
    /// A press made while covering, in global points: window mode takes the window under it.
    private var earlyPress: CGPoint?
    /// That press was released while covering too, so area modes end its drag once presented.
    private var releasedEarly = false
    private var anchor: CGPoint?
    private var current: CGPoint?
    private var cursor: CGPoint?
    private var moving = false
    private var hovered: CapturableWindow?
    /// A mode that picks windows: the window whose area a click (or reopening on it) selected,
    /// while the selection is still exactly that area.
    private var clickedWindow: CapturableWindow?
    /// A settling mode's drag is over: the selection waits to be used, moved or resized.
    private var settled = false
    /// The press that began the current drag cleared a settled selection, so a click ending it
    /// clears rather than cancels.
    private var pressClearedSelection = false
    /// A drag moving or resizing the settled selection: the edges it holds (none to move), the
    /// selection when it began, and where the press landed.
    private var reshaping: (grip: SelectionGrip, from: CGRect, press: CGPoint)?
    /// Mode-bar mode with nothing selected: the point the bar sits below, on the display it
    /// shows on; nil on the others.
    private var idlePoint: CGPoint?
    /// The mode-bar choice under the pointer.
    private var hoveredChoice: Int?
    static let startTitle = "Start Scrolling Capture  ↩"
    static let startButtonSize = CGSize(width: 220, height: 28)
    static let recordTitle = "Record  ↩"
    static let recordButtonSize = CGSize(width: 110, height: 28)
    static let choiceSize = CGSize(width: 96, height: 60)
    static let barInset: CGFloat = 6

    /// The still is drawn into this view's own layer once per `present`; the tint over it is up
    /// to four solid bands around the highlight, the crosshair two thin lines over those, and
    /// everything else is drawn into `chrome` in the rects of the marks that changed. A pointer
    /// move then repaints a loupe, not a display's worth of pixels, which kept WindowServer too
    /// busy to move the pointer smoothly. The bands and lines are plain colour layers, which the
    /// GPU composites as they are and moves without a repaint: a shape layer's even-odd path is
    /// rasterised on the CPU at the display's full resolution, and a drawn crosshair's two
    /// full-length strips dirty a rect as large as the display.
    private let dim = CALayer()
    private let dimBands = (0..<4).map { _ in CALayer() }
    private let crosshairLines = (0..<2).map { _ in CALayer() }
    private let dimHost = PassThroughView()
    private let chrome = PassThroughView()
    /// The marks `chrome` shows, as of the last `refresh`.
    private var shown: [Mark] = []

    init(
        size: CGSize, finish: @escaping (SelectionResult) -> Void,
        beginDrag: @escaping (OverlayView) -> Bool, wholeDisplay: @escaping () -> Void
    ) {
        self.finish = finish
        self.beginDrag = beginDrag
        self.wholeDisplay = wholeDisplay
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for band in dimBands {
            band.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
            dim.addSublayer(band)
        }
        for line in crosshairLines {
            line.backgroundColor = NSColor.white.withAlphaComponent(0.6).cgColor
            dim.addSublayer(line)
        }
        dimHost.layer = dim  // layer-hosting: the bands are placed, never drawn by AppKit
        dimHost.wantsLayer = true
        chrome.wantsLayer = true
        chrome.topLeft = true  // the overlay's own coordinates, so marks need no conversion
        chrome.drawer = { [weak self] in self?.drawMarks() }
        for view in [dimHost, chrome] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows `still` in `mode`, then settles a press made while covering: window mode takes the
    /// window it landed on; area modes end its drag if it was already released. Presenting again
    /// after an interrupt starts over, with nothing selected.
    func present(still: DisplayStill, mode: SelectionMode, mouse: CGPoint) {
        defer { refresh() }
        if self.still != nil {
            earlyPress = nil
            releasedEarly = false
            pressClearedSelection = false
            moving = false
            hovered = nil
            idlePoint = nil
            hoveredChoice = nil
            clearSelection()
        }
        self.still = still
        self.mode = mode
        // The loupe and crosshair show at once, not from the first move. Only on this display;
        // NSMouseInRect counts its top row, which is at the frame's maxY.
        cursor =
            NSMouseInRect(mouse, still.frame, false)
            ? window.map { convert($0.convertPoint(fromScreen: mouse), from: nil) } : nil
        image = NSImage(cgImage: still.image, size: still.frame.size)
        needsDisplay = true
        chrome.needsDisplay = true
        shown = []
        if case .window(let list) = mode {
            if let earlyPress {
                finish(
                    list.first { $0.frame.contains(earlyPress) }.map { .window($0) } ?? .cancelled)
                return
            }
            updateHover()  // highlight appears before the mouse moves
        } else if releasedEarly {
            endDrag()
        } else if earlyPress == nil {
            switch mode {
            case .scrollingArea(_, let id?, let windows)
            where windows.contains(where: { $0.window.windowID == id }):
                // The window where it is now, on the display holding its centre only.
                if let reopened = windows.first(where: { $0.window.windowID == id }),
                    SelectionMath.reopensWindow(reopened.frame, on: still.frame)
                {
                    selectWindow(reopened)
                }
            case .scrollingArea(let previous?, _, _), .modeBar(let previous?, _),
                .recordingArea(let previous?, _):
                settle(previous, on: still)
            default: break
            }
            updateHover()
            if case .modeBar = mode, !settled { idlePoint = cursor }
        }
    }

    var isSettled: Bool { settled }

    /// Shows the last region waiting to be used, when it was on this display and still fits on
    /// it.
    private func settle(_ previous: ScrollRegion, on still: DisplayStill) {
        guard previous.displayID == still.displayID else { return }
        settle(previous.localPoints)
    }

    /// Makes `rect`, clipped to the display, the settled selection; false when too little of it
    /// is on the display.
    @discardableResult private func settle(_ rect: CGRect) -> Bool {
        let rect = rect.intersection(bounds)
        guard !rect.isNull, SelectionMath.isCapturable(rect) else { return false }
        anchor = rect.origin
        current = CGPoint(x: rect.maxX, y: rect.maxY)
        settled = true
        refresh()
        return true
    }

    override var isFlipped: Bool { true }  // top-left, matching the still's pixel rows
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var selection: CGRect? {
        guard let anchor, let current else { return nil }
        // Space-move can push the drag fully off the display, leaving nothing to draw or crop.
        let rect = SelectionMath.rect(from: anchor, to: current, within: bounds)
        return rect.isNull || rect.isEmpty ? nil : rect
    }

    /// The window under the global cursor; the one lookup behind both the highlight and a click.
    private func updateHover() {
        hovered = window(at: NSEvent.mouseLocation)
    }

    /// The mode's window at `global`, an AppKit point.
    private func window(at global: CGPoint) -> CapturableWindow? {
        mode?.windows.first { $0.frame.contains(global) }
    }

    /// The area a click would select in a mode that picks windows: the window under the pointer
    /// as its rect in this view, while nothing is selected or while the pointer is where a press
    /// starts a new selection rather than using the settled one; nil otherwise.
    private var hoveredArea: CGRect? {
        guard mode?.picksWindows == true, reshaping == nil, let still, let hovered else {
            return nil
        }
        if anchor != nil {
            guard settled, let cursor,
                SelectionMath.pressStartsNewSelection(
                    at: cursor, settled: selection, startButton: startButton)
            else { return nil }
        }
        guard let pixels = SelectionMath.windowArea(hovered.frame, in: still) else { return nil }
        return DisplayGeometry.localPoints(forPixelRect: pixels, scale: still.scale)
    }

    /// A click with no drag in a mode that picks windows: the area the window under `press`
    /// covers becomes the selection, settled. False when there is no window there.
    private func selectWindow(at press: CGPoint) -> Bool {
        guard let still,
            let hit = window(
                at: DisplayGeometry.appKitRect(
                    forLocalPoints: CGRect(origin: press, size: .zero), displayFrame: still.frame
                ).origin)
        else { return false }
        return selectWindow(hit)
    }

    /// Settles the area `window` covers on this display as the selection, remembered as that
    /// window's; false when too little of it is on the display.
    @discardableResult private func selectWindow(_ window: CapturableWindow) -> Bool {
        guard let still, let pixels = SelectionMath.windowArea(window.frame, in: still),
            settle(DisplayGeometry.localPoints(forPixelRect: pixels, scale: still.scale))
        else { return false }
        clickedWindow = window
        return true
    }

    /// Finishes with this display's whole still.
    func finishWithWholeStill() {
        guard let still else { return }
        finish(
            .area(
                still,
                pixelRect: CGRect(x: 0, y: 0, width: still.image.width, height: still.image.height))
        )
    }

    // MARK: Events

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        cursor = point
        updateHover()
        hoveredChoice = choiceIndex(at: point)
        updatePointer(at: point)
        refresh()
    }

    /// Shows the pointer for where the mouse is now, without waiting for it to move: a cursor
    /// set while the overlay was still being ordered in, or before Excerpt was active, only
    /// takes once a later event makes the window server look again.
    func showPointer() {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if mode?.settles == true { updatePointer(at: point) } else { NSCursor.current.set() }
    }

    /// Over a settled selection, the pointer shows what a press there does: move, resize, or
    /// start a new selection.
    private func updatePointer(at point: CGPoint) {
        guard mode?.settles == true else { return }
        if hoveredChoice != nil || startButton?.contains(point) == true {
            NSCursor.arrow.set()
        } else if settled, let selection, let grip = SelectionMath.grip(at: point, on: selection) {
            Self.pointer(for: grip).set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    private static func pointer(for grip: SelectionGrip) -> NSCursor {
        let position: NSCursor.FrameResizePosition
        switch grip {
        case []: return .openHand
        case [.top, .left]: position = .topLeft
        case [.top, .right]: position = .topRight
        case [.bottom, .left]: position = .bottomLeft
        case [.bottom, .right]: position = .bottomRight
        case .top: position = .top
        case .bottom: position = .bottom
        case .left: position = .left
        default: position = .right
        }
        return .frameResize(position: position, directions: .all)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if still == nil { earlyPress = NSEvent.mouseLocation }  // tracked as a drag meanwhile
        if case .window = mode {
            updateHover()
            finish(hovered.map { .window($0) } ?? .cancelled)  // a click on nothing cancels
            return
        }
        if let index = choiceIndex(at: point) {
            choose(choices[index])  // a press on an unavailable one does nothing
            return
        }
        if settled,
            !SelectionMath.pressStartsNewSelection(
                at: point, settled: selection, startButton: startButton)
        {
            // On the start button, or else on one of the selection's grips.
            if let button = startButton, button.contains(point) {
                confirm()
            } else if let selection, let grip = SelectionMath.grip(at: point, on: selection) {
                clickedWindow = nil  // moved or resized, it is an area
                reshaping = (grip, selection, point)
                if grip.isEmpty { NSCursor.closedHand.set() }
                refresh()
            }
            return
        }
        let clearedOther = beginDrag(self)
        pressClearedSelection = settled || clearedOther
        settled = false
        clickedWindow = nil
        anchor = point
        current = point
        refresh()
    }

    /// Clears a settled selection and the mode bar; reports whether there was a selection.
    func clearSettledSelection() -> Bool {
        idlePoint = nil
        refresh()
        guard settled else { return false }
        clearSelection()
        return true
    }

    /// Drops the selection and any settled state; the overlay stays up.
    func clearSelection() {
        settled = false
        clickedWindow = nil
        reshaping = nil
        anchor = nil
        current = nil
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        cursor = point
        if let reshaping {
            let rect = SelectionMath.adjust(
                reshaping.from, grip: reshaping.grip,
                by: CGSize(width: point.x - reshaping.press.x, height: point.y - reshaping.press.y),
                within: bounds)
            anchor = rect.origin
            current = CGPoint(x: rect.maxX, y: rect.maxY)
            refresh()
            return
        }
        if moving, let anchor, let current {
            let dx = point.x - current.x
            let dy = point.y - current.y
            self.anchor = CGPoint(x: anchor.x + dx, y: anchor.y + dy)
        }
        current = point
        refresh()
    }

    override func mouseUp(with event: NSEvent) {
        guard still != nil else {
            releasedEarly = earlyPress != nil
            return
        }
        if let reshaping {
            self.reshaping = nil
            if selection.map(SelectionMath.isCapturable) != true {  // resized to a sliver
                anchor = reshaping.from.origin
                current = CGPoint(x: reshaping.from.maxX, y: reshaping.from.maxY)
            }
            updatePointer(at: convert(event.locationInWindow, from: nil))
            refresh()
            return
        }
        endDrag()
    }

    /// Releases the drag: a capturable selection confirms, or settles in a settling mode.
    private func endDrag() {
        guard let mode, mode.isArea, !settled else { return }
        guard let selection, SelectionMath.isCapturable(selection) else {
            if case .modeBar = mode {
                // A click leaves nothing selected, with the bar below it.
                let press = anchor
                clearSelection()
                idlePoint = press
            } else if mode.picksWindows, let press = anchor, selectWindow(at: press) {
                // A click on a window selects the area it covers, settled.
            } else if pressClearedSelection, mode.settles {
                clearSelection()  // a click on a settled selection clears it
            } else {
                finish(.cancelled)  // a click or a sliver with nothing settled
            }
            return
        }
        if mode.settles {
            settled = true
            idlePoint = nil
            refresh()
        } else {
            confirm()
        }
    }

    /// The selection in its still's pixels; nil without a capturable one.
    private var selectedPixels: (still: DisplayStill, rect: CGRect)? {
        guard let still, let selection, SelectionMath.isCapturable(selection) else { return nil }
        return (
            still,
            DisplayGeometry.pixelRect(
                forLocalPoints: selection, scale: still.scale,
                imageSize: CGSize(width: still.image.width, height: still.image.height))
        )
    }

    /// Finishes with the selection cropped from the still.
    private func confirm(scrolled: Bool = false) {
        guard let picked = selectedPixels else { return }
        if scrolled {
            return finish(
                .scrolledArea(picked.still, pixelRect: picked.rect, window: clickedWindow))
        }
        if let clickedWindow {
            return finish(.windowArea(clickedWindow, picked.still, pixelRect: picked.rect))
        }
        finish(.area(picked.still, pixelRect: picked.rect))
    }

    // MARK: Mode bar

    private var choices: [ModeChoice] {
        if case .modeBar(_, let choices) = mode { choices } else { [] }
    }

    /// The mode bar's frame while it shows: over a settled selection, or below `idlePoint`
    /// while nothing is selected; nil during a drag and in other modes.
    private var bar: CGRect? {
        guard !choices.isEmpty, reshaping == nil else { return nil }
        let size = CGSize(
            width: CGFloat(choices.count) * Self.choiceSize.width + 2 * Self.barInset,
            height: Self.choiceSize.height + 2 * Self.barInset)
        if settled, let selection {
            return SelectionMath.barFrame(
                for: selection, cursor: .zero, size: size, in: visibleBounds)
        }
        guard anchor == nil, let idlePoint else { return nil }
        return SelectionMath.barFrame(for: nil, cursor: idlePoint, size: size, in: visibleBounds)
    }

    private func choiceFrame(_ index: Int, in bar: CGRect) -> CGRect {
        CGRect(
            origin: CGPoint(
                x: bar.minX + Self.barInset + CGFloat(index) * Self.choiceSize.width,
                y: bar.minY + Self.barInset),
            size: Self.choiceSize)
    }

    private func choiceIndex(at point: CGPoint) -> Int? {
        guard let bar, bar.contains(point) else { return nil }
        return choices.indices.first { choiceFrame($0, in: bar).contains(point) }
    }

    private func isAvailable(_ choice: ModeChoice) -> Bool {
        !choice.usesArea || (settled && selectedPixels != nil)
    }

    /// Runs `choice` on the selection, or without it; nothing while it is unavailable.
    private func choose(_ choice: ModeChoice) {
        guard isAvailable(choice) else { return }
        guard choice.usesArea else { return finish(.chosen(id: choice.id)) }
        if let picked = selectedPixels {
            finish(.chosenArea(id: choice.id, picked.still, pixelRect: picked.rect))
        }
    }

    /// A wheel over a settled scrolling or mode-bar selection starts a scrolling capture with
    /// the user scrolling. This first event lands on the overlay, so the page hasn't moved when
    /// the first frame is taken. Fingers resting on the trackpad send wheel events that move
    /// nothing; those aren't scrolling.
    override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaY != 0 || event.scrollingDeltaX != 0,
            settled, let mode, let selection,
            selection.contains(convert(event.locationInWindow, from: nil))
        else { return }
        switch mode {
        case .scrollingArea, .modeBar: break
        case .area, .window, .recordingArea: return
        }
        confirm(scrolled: true)
    }

    /// The screen's visible frame (clear of menu bar and Dock) in this view's top-left points:
    /// the space the HUD is laid out in, so the button sits where the HUD will.
    private var visibleBounds: CGRect {
        guard let still, let visible = window?.screen?.visibleFrame else { return bounds }
        let local = DisplayGeometry.localPoints(forAppKitRect: visible, displayFrame: still.frame)
        let clipped = local.intersection(bounds)
        return clipped.isNull || clipped.isEmpty ? bounds : clipped
    }

    /// The start button's title and size: Start Scrolling Capture, or Record; nil in modes
    /// without one.
    private var startButtonStyle: (title: String, size: CGSize)? {
        switch mode {
        case .scrollingArea: (Self.startTitle, Self.startButtonSize)
        case .recordingArea: (Self.recordTitle, Self.recordButtonSize)
        default: nil
        }
    }

    /// The start button's frame while a scrolling-area or recording-area selection waits; nil
    /// otherwise.
    private var startButton: CGRect? {
        guard let style = startButtonStyle, settled, reshaping == nil, let selection else {
            return nil
        }
        return SelectionMath.startButtonFrame(for: selection, size: style.size, in: visibleBounds)
    }

    override func keyDown(with event: NSEvent) {
        // F, by character so any layout's F: the display under the pointer, when recording.
        if case .recordingArea = mode,
            event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
            event.charactersIgnoringModifiers?.lowercased() == "f"
        {
            return wholeDisplay()
        }
        switch Int(event.keyCode) {
        case 53: finish(.cancelled)  // Esc
        case 49: moving = true  // Space
        case 36, 76:  // Return, Enter: the mode bar's first area choice, else start
            if let first = choices.first(where: \.usesArea) {
                choose(first)
            } else if settled {
                confirm()
            }
        default: super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if Int(event.keyCode) == 49 { moving = false }
    }

    // MARK: Drawing

    /// One thing drawn over the still, carrying everything its look depends on, so a mark that
    /// compares equal needs no repaint.
    private enum Mark: Equatable {
        case outline(CGRect, handles: Bool)
        case sizeLabel(CGRect, avoiding: CGRect?)
        case windowTarget(CGRect)
        case startButton(String, CGRect)
        case bar(CGRect, hovered: Int?, available: Bool)
        case loupe(CGPoint, in: CGRect)
    }

    /// Only the still: the rest is `dim` and `chrome`, over it.
    override func draw(_ dirtyRect: NSRect) {
        image?.draw(
            in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil
        )
    }

    /// The rect left clear of the tint, outlined.
    private var highlight: CGRect? {
        switch mode {
        case nil: return nil
        case .area, .modeBar: return selection
        case .scrollingArea, .recordingArea: return selection ?? hoveredArea
        case .window:
            guard let hovered, let window else { return nil }
            let local = window.convertFromScreen(hovered.frame)
            return CGRect(
                x: local.minX, y: bounds.height - local.maxY, width: local.width,
                height: local.height)
        }
    }

    /// What `chrome` shows now, in drawing order; nothing while covering.
    private var marks: [Mark] {
        guard still != nil, let mode else { return [] }
        var marks: [Mark] = []
        if let highlight {
            marks.append(.outline(highlight, handles: settled))
            if mode.isArea { marks.append(.sizeLabel(highlight, avoiding: startButton ?? bar)) }
        }
        if selection != nil, let target = hoveredArea { marks.append(.windowTarget(target)) }
        if let startButton, let style = startButtonStyle {
            marks.append(.startButton(style.title, startButton))
        }
        if let bar {
            marks.append(
                .bar(bar, hovered: hoveredChoice, available: settled && selectedPixels != nil))
        }
        if let loupe = loupePoint { marks.append(.loupe(loupe, in: loupeFrame(at: loupe))) }
        return marks
    }

    /// Where the loupe shows: while drawing or resizing; not while moving, nor over the bar.
    private var loupePoint: CGPoint? {
        guard let mode, mode.isArea, !settled || reshaping?.grip.isEmpty == false, let cursor,
            bar?.contains(cursor) != true
        else { return nil }
        guard let reshaping else { return cursor }
        // The press may have landed beside the edge it holds: the loupe shows the edge.
        let held = CGPoint(
            x: reshaping.grip.contains(.left)
                ? reshaping.from.minX + cursor.x - reshaping.press.x
                : reshaping.grip.contains(.right)
                    ? reshaping.from.maxX + cursor.x - reshaping.press.x : cursor.x,
            y: reshaping.grip.contains(.top)
                ? reshaping.from.minY + cursor.y - reshaping.press.y
                : reshaping.grip.contains(.bottom)
                    ? reshaping.from.maxY + cursor.y - reshaping.press.y : cursor.y)
        return CGPoint(
            x: min(max(held.x, bounds.minX), bounds.maxX),
            y: min(max(held.y, bounds.minY), bounds.maxY))
    }

    /// Where the crosshair crosses: at the loupe, until a selection is begun.
    private var crosshairPoint: CGPoint? { selection == nil ? loupePoint : nil }

    /// The rects `mark` paints, with room for strokes and antialiasing.
    private func frames(of mark: Mark) -> [CGRect] {
        let rects: [CGRect] =
            switch mark {
            case .outline(let rect, _): [rect.insetBy(dx: -5, dy: -5)]
            case .sizeLabel(let rect, let button): [sizeLabel(for: rect, avoiding: button).pill]
            case .windowTarget(let rect), .startButton(_, let rect), .bar(let rect, _, _): [rect]
            case .loupe(_, let frame): [frame]
            }
        return rects.map { $0.insetBy(dx: -2, dy: -2).integral }
    }

    /// Brings the tint and `chrome` up to date, repainting only the marks that changed.
    private func refresh() {
        let bands =
            still != nil && mode != nil
            ? Self.tint(
                around: highlight.map { dimHost.convert($0, from: self) }, in: dimHost.bounds)
            : []
        CATransaction.begin()
        CATransaction.setDisableActions(true)  // no implicit fade as the selection moves
        for (index, band) in dimBands.enumerated() {
            band.frame = index < bands.count ? bands[index] : .zero
        }
        let lines = crosshairPoint.map { point in
            [
                CGRect(x: point.x - 0.25, y: 0, width: 0.5, height: bounds.height),
                CGRect(x: 0, y: point.y - 0.25, width: bounds.width, height: 0.5),
            ].map { dimHost.convert($0, from: self) }
        }
        for (index, line) in crosshairLines.enumerated() {
            line.frame = lines?[index] ?? .zero
        }
        CATransaction.commit()
        let now = marks
        for mark in shown where !now.contains(mark) {
            frames(of: mark).forEach(chrome.setNeedsDisplay)
        }
        for mark in now where !shown.contains(mark) {
            frames(of: mark).forEach(chrome.setNeedsDisplay)
        }
        shown = now
    }

    /// The tint: `bounds` less `highlight`, as at most four rects that don't overlap — the full
    /// width below and above it, and its own height either side of it. All of `bounds` with no
    /// highlight, or one that misses it.
    static func tint(around highlight: CGRect?, in bounds: CGRect) -> [CGRect] {
        guard let highlight, case let clear = highlight.intersection(bounds), !clear.isNull,
            !clear.isEmpty
        else { return [bounds] }
        return [
            CGRect(
                x: bounds.minX, y: bounds.minY, width: bounds.width,
                height: clear.minY - bounds.minY),
            CGRect(
                x: bounds.minX, y: clear.maxY, width: bounds.width, height: bounds.maxY - clear.maxY
            ),
            CGRect(
                x: bounds.minX, y: clear.minY, width: clear.minX - bounds.minX, height: clear.height
            ),
            CGRect(
                x: clear.maxX, y: clear.minY, width: bounds.maxX - clear.maxX, height: clear.height),
        ].filter { !$0.isEmpty }
    }

    private func drawMarks() {
        guard let still else { return }
        // Only those in the rects being repainted: a loupe move needn't redraw the bar.
        for mark in shown where frames(of: mark).contains(where: chrome.needsToDraw) {
            switch mark {
            case .outline(let rect, let handles):
                NSColor.white.setStroke()
                let border = NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5))
                border.lineWidth = 1
                border.stroke()
                if handles { drawHandles(on: rect) }
            case .sizeLabel(let rect, let button): drawSizeLabel(for: rect, avoiding: button)
            case .windowTarget(let rect): drawWindowTarget(rect)
            case .startButton(let title, let rect): drawStartButton(title, in: rect)
            case .bar(let rect, _, _): drawBar(in: rect)
            case .loupe(let point, let frame): drawLoupe(at: point, in: frame, of: still)
            }
        }
    }

    /// The window a click would select while another selection is settled: a dashed outline, so
    /// it doesn't read as the selection.
    private func drawWindowTarget(_ rect: CGRect) {
        NSColor.white.withAlphaComponent(0.8).setStroke()
        let outline = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
        outline.lineWidth = 2
        outline.setLineDash([6, 4], count: 2, phase: 0)
        outline.stroke()
    }

    /// Squares at the corners and edge midpoints of a settled selection: what can be dragged.
    private func drawHandles(on rect: CGRect) {
        let side: CGFloat = 7
        for x in [rect.minX, rect.midX, rect.maxX] {
            for y in [rect.minY, rect.midY, rect.maxY] where x != rect.midX || y != rect.midY {
                let handle = NSBezierPath(
                    rect: CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side))
                NSColor.white.setFill()
                handle.fill()
                NSColor.black.withAlphaComponent(0.5).setStroke()
                handle.lineWidth = 1
                handle.stroke()
            }
        }
    }

    /// Each choice as its symbol over its title and hotkey; an unavailable one is dimmed, the
    /// one under the pointer lit.
    private func drawBar(in frame: CGRect) {
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 12, yRadius: 12).fill()
        for (index, choice) in choices.enumerated() {
            let cell = choiceFrame(index, in: frame)
            let available = isAvailable(choice)
            if available, index == hoveredChoice {
                NSColor.white.withAlphaComponent(0.18).setFill()
                NSBezierPath(roundedRect: cell.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8)
                    .fill()
            }
            let ink = NSColor.white.withAlphaComponent(available ? 1 : 0.35)
            let configuration = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [ink]))
            if let symbol = NSImage(
                systemSymbolName: choice.symbol, accessibilityDescription: choice.title)?
                .withSymbolConfiguration(configuration)
            {
                let size = symbol.size
                symbol.draw(
                    in: CGRect(
                        x: cell.midX - size.width / 2, y: cell.minY + 18 - size.height / 2,
                        width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                    hints: nil)
            }
            drawCentred(
                choice.title, font: .systemFont(ofSize: 11, weight: .medium), color: ink,
                midX: cell.midX, top: cell.minY + 31)
            if let shortcut = choice.shortcut {
                drawCentred(
                    shortcut, font: .systemFont(ofSize: 10),
                    color: ink.withAlphaComponent(ink.alphaComponent * 0.55), midX: cell.midX,
                    top: cell.minY + 45)
            }
        }
    }

    private func drawCentred(
        _ string: String, font: NSFont, color: NSColor, midX: CGFloat, top: CGFloat
    ) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let text = string as NSString
        text.draw(
            at: CGPoint(x: midX - text.size(withAttributes: attributes).width / 2, y: top),
            withAttributes: attributes)
    }

    private func drawStartButton(_ title: String, in frame: CGRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: frame, xRadius: frame.height / 2, yRadius: frame.height / 2)
            .fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let text = title as NSString
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
            withAttributes: attributes)
    }

    private static let sizeLabelAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
        .foregroundColor: NSColor.white,
    ]

    private func drawSizeLabel(for rect: CGRect, avoiding button: CGRect?) {
        let label = sizeLabel(for: rect, avoiding: button)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: label.pill, xRadius: 4, yRadius: 4).fill()
        label.text.draw(at: label.origin, withAttributes: Self.sizeLabelAttributes)
    }

    /// The selection's size as text, where it is drawn and the pill behind it: below the
    /// selection's bottom-right corner, unless that would cover `button`.
    private func sizeLabel(for rect: CGRect, avoiding button: CGRect?)
        -> (text: NSString, origin: CGPoint, pill: CGRect)
    {
        let text = "\(Int(rect.width)) × \(Int(rect.height))" as NSString
        let size = text.size(withAttributes: Self.sizeLabelAttributes)
        var origin = CGPoint(
            x: rect.maxX - size.width - 8, y: min(rect.maxY + 6, bounds.height - size.height - 6))
        var pill = CGRect(origin: origin, size: size).insetBy(dx: -6, dy: -3)
        if let button, pill.intersects(button) {
            // Above the selection instead, else inside its top edge.
            origin.y = rect.minY - 6 - size.height
            if origin.y < 3 { origin.y = rect.minY + 6 }
            pill = CGRect(origin: origin, size: size).insetBy(dx: -6, dy: -3)
        }
        return (text, origin, pill)
    }

    static let loupeDiameter: CGFloat = 240
    static let loupeMagnification: CGFloat = 6
    /// Clear space between the cursor and the loupe, across and down.
    static let loupeGap: CGFloat = 20

    /// The loupe's circle's bounds: diagonally off the cursor, on the side away from the
    /// selection (below and right without one), flipped to stay on the display.
    private func loupeFrame(at point: CGPoint) -> CGRect {
        let diameter = Self.loupeDiameter
        let gap = Self.loupeGap
        func origin(_ at: CGFloat, before: Bool, limit: CGFloat) -> CGFloat {
            let (low, high) = (at - gap - diameter, at + gap)
            return before ? (low < 0 ? high : low) : (high + diameter > limit ? low : high)
        }
        return CGRect(
            x: origin(
                point.x, before: selection.map { point.x < $0.midX } ?? false, limit: bounds.width),
            y: origin(
                point.y, before: selection.map { point.y < $0.midY } ?? false, limit: bounds.height),
            width: diameter, height: diameter)
    }

    /// The frozen pixels around `point`, magnified with `point` at the centre of `frame`, and a
    /// crosshair over it; black beyond the display.
    private func drawLoupe(at point: CGPoint, in frame: CGRect, of still: DisplayStill) {
        let magnification = Self.loupeMagnification
        let reach = Self.loupeDiameter / magnification / 2
        let source = DisplayGeometry.pixelRect(
            forLocalPoints: CGRect(origin: point, size: .zero).insetBy(dx: -reach, dy: -reach),
            scale: still.scale,
            imageSize: CGSize(width: still.image.width, height: still.image.height))
        guard let crop = still.image.cropping(to: source) else { return }
        // Where those whole pixels fall, which rounding and the display's edge put off centre.
        let covered = DisplayGeometry.localPoints(forPixelRect: source, scale: still.scale)
        let target = CGRect(
            x: frame.midX + (covered.minX - point.x) * magnification,
            y: frame.midY + (covered.minY - point.y) * magnification,
            width: covered.width * magnification, height: covered.height * magnification)
        NSGraphicsContext.saveGraphicsState()
        let circle = NSBezierPath(ovalIn: frame)
        circle.addClip()
        NSColor.black.setFill()
        frame.fill()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSImage(cgImage: crop, size: target.size).draw(
            in: target, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil
        )
        // White edged in black, to show on any pixels.
        for (width, color) in [(3, NSColor.black.withAlphaComponent(0.85)), (1, .white)]
            as [(CGFloat, NSColor)]
        {
            color.setFill()
            let lines = NSBezierPath()
            lines.appendRect(
                CGRect(x: frame.midX - width / 2, y: frame.minY, width: width, height: frame.height)
            )
            lines.appendRect(
                CGRect(x: frame.minX, y: frame.midY - width / 2, width: frame.width, height: width))
            lines.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setStroke()
        circle.lineWidth = 2
        circle.stroke()
    }
}

/// A layer over the overlay that never takes the pointer, so every event reaches the
/// `OverlayView` beneath; draws through `drawer` when it has one.
final class PassThroughView: NSView {
    var drawer: (() -> Void)?
    var topLeft = false

    override var isFlipped: Bool { topLeft }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { drawer?() }
}
