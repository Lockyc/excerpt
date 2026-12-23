import AppKit
import ExcerptCore

/// The rendered frame, fitted to the view, with every blur's outline over it: drawn under the
/// blur tool, selected with a click, moved from inside and resized by its handles, the selection's item bar above it. Blur rects are master
/// pixels with a top-left origin, as `BlurRenderer` takes them for the master's frame; the view
/// is flipped, so view and master share that orientation and differ only by the fit's offset
/// and zoom.
@MainActor
final class RecordingFrameView: NSView {
    static let gutter: CGFloat = 12
    /// The shortest drag that counts and the smallest blur, in points.
    private static let minimumDrag = 4.0

    let pixelSize: CGSize
    /// The frame at the playhead as the primary renders it; nil when it couldn't be decoded.
    var image: CGImage? {
        didSet { needsDisplay = true }
    }
    var blurs: [RecordingBlur] = [] {
        didSet { needsDisplay = true }
    }
    var playhead: Double = 0 {
        didSet { needsDisplay = true }
    }
    var selection: Int? {
        didSet { needsDisplay = true }
    }
    var tool: Tool = .select {
        didSet { updateCursor() }
    }
    var isEnabled = true
    let itemBar = ItemBar()
    /// A blur drawn, in master pixels with a top-left origin.
    var onDraw: (CGRect) -> Void = { _ in }
    /// Blur `index` moved or resized to a rect of master pixels, once, on release.
    var onReshape: (Int, CGRect) -> Void = { _, _ in }
    var onSelect: (Int?) -> Void = { _ in }
    /// A key the view doesn't handle itself; true when it was used.
    var onKey: (NSEvent) -> Bool = { _ in false }

    /// A blur being moved (`edges` empty) or resized. Its outline follows the drag; the frame
    /// renders it again on release.
    private struct Reshape {
        let index: Int
        let edges: RectEdges
        /// Where the press was, in view points.
        let start: CGPoint
        /// The blur's rect as pressed and as dragged, in master pixels.
        let before: CGRect
        var rect: CGRect
    }
    private var reshaping: Reshape?
    private var drawing: (anchor: CGPoint, current: CGPoint)?

    init(pixelSize: CGSize) {
        self.pixelSize = pixelSize
        super.init(frame: .zero)
        itemBar.isHidden = true
        addSubview(itemBar)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the frame is drawn: the master's aspect fitted inside the gutter.
    var imageRect: CGRect {
        let area = bounds.insetBy(dx: Self.gutter, dy: Self.gutter)
        guard pixelSize.width > 0, pixelSize.height > 0, area.width > 0, area.height > 0 else {
            return .zero
        }
        let zoom = min(area.width / pixelSize.width, area.height / pixelSize.height)
        let size = CGSize(width: pixelSize.width * zoom, height: pixelSize.height * zoom)
        return CGRect(
            x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width,
            height: size.height)
    }

    /// View points per master pixel.
    private var zoom: CGFloat { imageRect.width / max(pixelSize.width, 1) }

    /// A rect of master pixels where it is drawn in the view.
    func viewRect(_ pixels: CGRect) -> CGRect {
        let image = imageRect
        return CGRect(
            x: image.minX + pixels.minX * zoom, y: image.minY + pixels.minY * zoom,
            width: pixels.width * zoom, height: pixels.height * zoom)
    }

    /// A rect of the view as master pixels.
    func pixelRect(_ view: CGRect) -> CGRect {
        let image = imageRect
        let zoom = max(zoom, .ulpOfOne)
        return CGRect(
            x: (view.minX - image.minX) / zoom, y: (view.minY - image.minY) / zoom,
            width: view.width / zoom, height: view.height / zoom)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = imageRect
        context.saveGState()
        // The view is flipped; the image is drawn upright.
        context.translateBy(x: 0, y: rect.maxY + rect.minY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.restoreGState()

        for (i, blur) in blurs.enumerated() {
            let shown = blur.span?.contains(playhead) ?? true
            let rect = viewRect(reshaping?.index == i ? reshaping!.rect : blur.rect)
            let path = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = i == selection ? 2 : 1
            if !shown { path.setLineDash([4, 3], count: 2, phase: 0) }
            (i == selection ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.8))
                .setStroke()
            path.stroke()
            guard i == selection else { continue }
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(2)
            for handle in Gestures.handles(of: rect, minimumSide: Handles.minimumSide) {
                Handles.draw(at: handle.point, radius: Handles.radius, in: context)
            }
        }
        if let drawing {
            let path = NSBezierPath(rect: Self.rect(drawing.anchor, drawing.current))
            path.lineWidth = 1
            NSColor.controlAccentColor.setStroke()
            path.stroke()
        }
    }

    override func layout() {
        super.layout()
        placeItemBar()
    }

    /// Above the selected blur, left-aligned with it; below it when there is no room above;
    /// kept inside the view. Hidden while a blur is being drawn, moved or resized.
    func placeItemBar(options: [ItemOption]? = nil) {
        if let options { itemBar.show(options) }
        guard let selection, blurs.indices.contains(selection), drawing == nil,
            reshaping == nil || reshaping?.rect == reshaping?.before, options != []
        else {
            itemBar.isHidden = true
            return
        }
        let size = itemBar.frame.size
        let rect = viewRect(blurs[selection].rect)
        let gap: CGFloat = 6
        let above = rect.minY - size.height - gap
        let y = above >= 4 ? above : min(rect.maxY + gap, bounds.maxY - size.height - 4)
        let x = min(max(rect.minX, 4), max(4, bounds.maxX - size.width - 4))
        itemBar.frame = CGRect(origin: CGPoint(x: x, y: max(4, y)), size: size)
        itemBar.isHidden = false
    }

    /// What a press at view point `p` takes hold of: a side or corner of the selected blur,
    /// else the topmost blur's inside (`edges` empty), which moves it. The pointer shows it too.
    private func grab(at p: CGPoint) -> (index: Int, edges: RectEdges)? {
        guard isEnabled else { return nil }
        if let selection, blurs.indices.contains(selection) {
            let edges = Gestures.edges(of: viewRect(blurs[selection].rect), near: p, slop: 6)
            if !edges.isEmpty { return (selection, edges) }
        }
        return blurs.indices.last { viewRect(blurs[$0].rect).contains(p) }.map { ($0, []) }
    }

    /// `reshaping`'s blur moved or resized to view point `p`, in master pixels inside the frame.
    private func reshaped(_ reshaping: Reshape, to p: CGPoint) -> CGRect {
        let zoom = max(zoom, .ulpOfOne)
        let delta = CGPoint(
            x: (p.x - reshaping.start.x) / zoom, y: (p.y - reshaping.start.y) / zoom)
        let before = reshaping.before
        guard reshaping.edges.isEmpty else {
            return Gestures.resizing(
                before, edges: reshaping.edges, by: delta, minimum: Self.minimumDrag / Double(zoom)
            ).intersection(CGRect(origin: .zero, size: pixelSize))
        }
        return CGRect(
            x: min(max(before.minX + delta.x, 0), max(0, pixelSize.width - before.width)),
            y: min(max(before.minY + delta.y, 0), max(0, pixelSize.height - before.height)),
            width: before.width, height: before.height)
    }

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [
                .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow,
                .inVisibleRect,
            ],
            owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) { updateCursor() }
    override func cursorUpdate(with event: NSEvent) { updateCursor() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    /// Sets the pointer for where it is over the view, in the key window only: a resize arrow on
    /// the selected blur's sides and corners, a hand over what would move, closed while it moves,
    /// else the tool's own over the frame.
    private func updateCursor() {
        guard let window, window.isKeyWindow else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if let reshaping {
            (reshaping.edges.isEmpty ? .closedHand : Handles.cursor(reshaping.edges)).set()
        } else if !bounds.contains(p) || (!itemBar.isHidden && itemBar.frame.contains(p)) {
            NSCursor.arrow.set()
        } else if let grab = grab(at: p) {
            (grab.edges.isEmpty ? .openHand : Handles.cursor(grab.edges)).set()
        } else {
            (imageRect.contains(p) ? ToolGlyph.cursor(tool) : .arrow).set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        press(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        release(at: convert(event.locationInWindow, from: nil))
    }

    func press(at point: CGPoint) {
        guard isEnabled else { return }
        if let grab = grab(at: point) {
            if grab.index != selection { onSelect(grab.index) }
            let rect = blurs[grab.index].rect
            reshaping = Reshape(
                index: grab.index, edges: grab.edges, start: point, before: rect, rect: rect)
        } else if tool == .blur && imageRect.contains(point) {
            drawing = (point, point)
            itemBar.isHidden = true
        } else {
            onSelect(nil)
        }
        updateCursor()
    }

    func drag(to point: CGPoint) {
        if let reshaping {
            self.reshaping?.rect = reshaped(reshaping, to: point)
            itemBar.isHidden = true
        } else if drawing != nil {
            let image = imageRect
            drawing?.current = CGPoint(
                x: min(max(point.x, image.minX), image.maxX),
                y: min(max(point.y, image.minY), image.maxY))
        }
        needsDisplay = true
    }

    func release(at point: CGPoint) {
        if let done = reshaping {
            reshaping = nil
            needsDisplay = true
            // Placed before the change is told, whose refresh places it again on the new rect.
            placeItemBar()
            // A press that strays under the shortest drag is a click, which only selects.
            let strayed = hypot(point.x - done.start.x, point.y - done.start.y)
            if isEnabled, strayed >= Self.minimumDrag {
                onReshape(done.index, reshaped(done, to: point))
            }
            updateCursor()
            return
        }
        guard let drawing else { return }
        self.drawing = nil
        needsDisplay = true
        let rect = Self.rect(drawing.anchor, drawing.current)
        if rect.width >= Self.minimumDrag && rect.height >= Self.minimumDrag {
            onDraw(pixelRect(rect))
        } else {
            onSelect(nil)
        }
        updateCursor()
    }

    override func keyDown(with event: NSEvent) {
        if !onKey(event) { super.keyDown(with: event) }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
