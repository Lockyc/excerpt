import CoreGraphics
import ExcerptCore
import Foundation

/// A pointer position in both spaces the editor uses: rendered pixels (what is on screen) and
/// the original pixels they show.
struct Pointer {
    let rendered: CGPoint
    let original: CGPoint

    /// `rendered` is clamped to the render and `slack` past it (the canvas's gutter): AppKit
    /// keeps sending drag events past the view's edge, and a shape moved out there could never
    /// be pointed at again.
    init(rendered: CGPoint, map: RenderMap, slack: Double = 0) {
        let clamped = CGPoint(
            x: min(max(rendered.x, -slack), Double(map.renderedWidth) + slack),
            y: min(max(rendered.y, -slack), Double(map.renderedHeight) + slack))
        self.rendered = clamped
        self.original = map.original(clamped)
    }
}

/// The overlay a drag in progress shows before it changes the document.
enum Pending: Equatable {
    /// The band a cut drag would remove, shaded until release.
    case cut(Cut)
    /// A blur or crop being dragged out, in original pixels.
    case region(CGRect)
    /// A seam handle being dragged: the edge's new position in original pixels.
    case edge(Seam, SeamEdge, Int)
    /// A crop being drawn or resized, and the sides that sit on an edge in the picture.
    case crop(PixelRect, guides: RectEdges)
}

/// What a press takes hold of rather than drawing something new.
enum Grab: Equatable {
    /// An edge of the selected seam, dragged to resize its cut.
    case seamEdge(Seam, SeamEdge)
    /// A side or corner of the crop under the crop tool, dragged to move just those sides.
    case cropEdges(RectEdges)
    /// Inside the crop under the crop tool, dragged to move the whole crop.
    case cropBody
    /// A side or corner of the selected annotation's frame, dragged to resize it.
    case resize(id: Int, RectEdges)
    /// A vertex of the selected arrow or path: dragged to reshape, or with ⌥ a path's deleted.
    case vertex(id: Int, index: Int)
    /// With ⌥, segment `index` of the selected path, where a vertex is inserted and dragged.
    case segment(id: Int, index: Int)
    /// The first vertex of the path being built, closing it.
    case closePath
    case seam(Seam)
    /// An annotation, selected and moved.
    case annotation(Int)
}

/// A drag in progress. Shape and move drags have already previewed into the document; `before`
/// is what to record from, or restore on cancel.
enum Drag {
    case shape(id: Int, start: CGPoint, before: EditDocument)
    case region(start: CGPoint)
    case move(id: Int, last: CGPoint, before: EditDocument)
    /// Annotation `id` being resized by its frame's edges from where the press was: each step
    /// is worked out from `before`.
    case resize(id: Int, RectEdges, start: Pointer, before: EditDocument)
    case edge(Seam, SeamEdge, start: CGPoint)
    /// The crop's `edges` held `offset` from the pointer where they were grabbed (original
    /// pixels), so a press beside an edge doesn't jump it to the pointer.
    case cropEdges(RectEdges, offset: CGPoint)
    /// The crop being moved from where the press was (original pixels).
    case cropBody(start: CGPoint)
    /// A press under the path tool: the path's vertices from index `from` on are `raw`.
    case freehand(id: Int, from: Int, raw: [CGPoint])
    /// A selected arrow's or path's vertex being dragged, held `offset` from the pointer where it was
    /// grabbed, so a press beside it doesn't jump it to the pointer.
    case vertex(id: Int, index: Int, offset: CGPoint, before: EditDocument)
}

extension EditorModel {
    /// Hit slop and the shortest drag that counts, in rendered pixels: 6 and 4 points on screen.
    var slop: Double { 6 / viewScale }
    var minimumDrag: Double { 4 / viewScale }
    var snapRadius: Int { GapSnapper.radius(scale: document.scale) }

    /// What a press at `p` takes hold of under the current tool, before anything new is drawn,
    /// in the order the press tries them; nil when it would draw, select nothing or add to the
    /// path being built. The pointer shows it too, so a press does what the pointer promised.
    func grab(at p: Pointer, map: RenderMap, option: Bool) -> Grab? {
        if let building {
            let points = vertices(building.id)
            return points.count >= 3 && isNear(p, points[0], map: map) ? .closePath : nil
        }
        switch tool {
        case .select, .cut:
            if case .seam(let axis, let band) = selection,
                let seam = map.seams(axis).first(where: { $0.band == band }),
                let edge = edge(of: seam, near: p.rendered)
            {
                return .seamEdge(seam, edge)
            }
            if let handle = vertexHandle(at: p, map: map, option: option) {
                return handle
            }
            if let handle = resizeHandle(at: p, map: map) { return handle }
            if let seam = HitTest.seam(at: p.rendered, map: map, slop: slop) {
                return .seam(seam)
            }
            guard tool == .select else { return nil }
            return HitTest.annotation(
                at: p.rendered, in: document.annotations, scale: document.scale, slop: slop,
                map: map
            ).map(Grab.annotation)
        case .path, .arrow:
            return vertexHandle(at: p, map: map, option: option)
                ?? resizeHandle(at: p, map: map) ?? ownAnnotation(at: p, map: map)
        case .rectangle, .ellipse, .highlight, .step, .click, .blur, .patch:
            return resizeHandle(at: p, map: map) ?? ownAnnotation(at: p, map: map)
        case .crop:
            guard let rect = map.rect(cropFrame.cgRect) else { return nil }
            let edges = Gestures.edges(of: rect, near: p.rendered, slop: slop)
            if !edges.isEmpty { return .cropEdges(edges) }
            return document.crop != nil && rect.contains(p.rendered) ? .cropBody : nil
        case .text, .replace:
            return resizeHandle(at: p, map: map)
        }
    }

    /// The frame the selected annotation is resized by, whose handles the canvas draws; nil when
    /// nothing that has one is selected, and while its text is typed.
    func selectedFrame(map: RenderMap) -> ResizeFrame? {
        guard typing == nil, building == nil, case .annotation(let id) = selection,
            let note = document.annotations.first(where: { $0.id == id })
        else { return nil }
        return Gestures.resizeFrame(
            of: note, scale: document.scale, map: map, pathGap: handleReach)
    }

    private func resizeHandle(at p: Pointer, map: RenderMap) -> Grab? {
        guard case .annotation(let id) = selection,
            let edges = selectedFrame(map: map)?.edges(near: p.rendered, slop: slop),
            !edges.isEmpty
        else { return nil }
        return .resize(id: id, edges)
    }

    /// Previews annotation `id` as `before` had it, its frame's `edges` moved from `start` to `p`.
    private func resize(
        _ id: Int, _ edges: RectEdges, from start: Pointer, to p: Pointer, before: EditDocument,
        snap: Bool, square: Bool
    ) {
        guard let i = before.annotations.firstIndex(where: { $0.id == id }) else { return }
        let note = before.annotations[i]
        let (from, to) =
            note.shape.isDrawnAtFullSize
            ? (start.rendered, p.rendered) : (start.original, p.original)
        var next = before
        next.annotations[i] = Gestures.resizing(
            note, edges: edges, by: CGPoint(x: to.x - from.x, y: to.y - from.y), square: square,
            scale: document.scale, minimum: minimumDrag, width: original.width,
            height: original.height, snapping: snap && note.shape.isPatch ? pixels : nil,
            radius: snapRadius)
        preview(next)
        // Like a moving blur, a resized one re-renders on release; its rect is outlined instead.
        if case .blur(let rect) = next.annotations[i].shape { setPending(.region(rect)) }
    }

    /// Records a finished resize as one step. A patch following its ground re-samples it, and a
    /// marker's new size is the one new markers get, as from the size control.
    private func endResize(_ id: Int, before: EditDocument) {
        guard document != before,
            let note = document.annotations.first(where: { $0.id == id })
        else { return }
        resampleAutoPatch(id)
        commit(from: before)
        if note.shape.isMarker { rememberMarkerWidth(note.width) }
        Log.editor.info("resize \(note.shape.kind, privacy: .public)")
    }

    /// Under a drawing tool, a press on an annotation that tool draws selects it and starts
    /// moving it, as the select tool would, instead of drawing a new one over it. Other kinds
    /// are drawn over, so an arrow can start inside a highlight.
    private func ownAnnotation(at p: Pointer, map: RenderMap) -> Grab? {
        let own = document.annotations.filter { tool.draws($0.shape) }
        return HitTest.annotation(
            at: p.rendered, in: own, scale: document.scale, slop: slop, map: map
        ).map(Grab.annotation)
    }

    /// Acts on what `grab` found under `p`.
    private func take(_ grab: Grab, at p: Pointer, option: Bool) {
        switch grab {
        case .seamEdge(let seam, let edge):
            setDrag(.edge(seam, edge, start: p.rendered))
            setPending(
                .edge(seam, edge, edge == .before ? seam.band.lowerBound : seam.band.upperBound))
        case .cropEdges(let edges):
            let crop = cropFrame
            let x = edges.contains(.left) ? crop.x : crop.x + crop.width
            let y = edges.contains(.top) ? crop.y : crop.y + crop.height
            let offset = CGPoint(
                x: edges.isDisjoint(with: [.left, .right]) ? 0 : Double(x) - p.original.x,
                y: edges.isDisjoint(with: [.top, .bottom]) ? 0 : Double(y) - p.original.y)
            setDrag(.cropEdges(edges, offset: offset))
            setPending(.crop(crop, guides: Gestures.cropGuides(crop, in: pixels)))
        case .cropBody:
            setDrag(.cropBody(start: p.original))
            setPending(.crop(cropFrame, guides: []))
        case .resize(let id, let edges):
            setDrag(.resize(id: id, edges, start: p, before: document))
        case .vertex(let id, let index):
            let points = vertices(id)
            if option, case .path? = document.annotations.first(where: { $0.id == id })?.shape {
                guard points.count > 2 else { return }
                editSelectedPath { points, closed, _ in
                    points.remove(at: index)
                    if points.count < 3 { closed = false }
                }
            } else {
                let offset = CGPoint(
                    x: points[index].x - p.original.x, y: points[index].y - p.original.y)
                setDrag(.vertex(id: id, index: index, offset: offset, before: document))
            }
        case .segment(let id, let index):
            let before = document
            var inserted = vertices(id)
            inserted.insert(p.original, at: index + 1)
            previewVertices(id, inserted)
            setDrag(.vertex(id: id, index: index + 1, offset: .zero, before: before))
        case .closePath:
            finishPath(closing: true)
        case .seam(let seam):
            selection = .seam(seam.axis, seam.band)
        case .annotation(let id):
            selection = .annotation(id)
            setDrag(.move(id: id, last: p.original, before: document))
        }
    }

    func mouseDown(_ p: Pointer, map: RenderMap, clickCount: Int = 1, option: Bool = false) {
        batch {
            if pickingColor {
                pick(at: p)
                return
            }
            cancelDrag()
            if building != nil, clickCount >= 2 {
                finishPath()
                return
            }
            if let grab = grab(at: p, map: map, option: option) {
                take(grab, at: p, option: option)
                return
            }
            switch tool {
            case .select, .cut:
                selection = nil
                if tool == .cut { setDrag(.region(start: p.original)) }
            case .arrow, .rectangle, .ellipse, .highlight:
                let before = document
                let id = document.nextAnnotationID
                var next = document
                next.annotations.append(
                    Annotation(
                        id: id, shape: shape(from: p.original, to: p.original), color: style.color,
                        width: style.width))
                preview(next)
                selection = nil
                setDrag(.shape(id: id, start: p.original, before: before))
            case .blur, .crop, .patch, .replace:
                selection = nil
                setDrag(.region(start: p.original))
            case .step, .click:
                let before = document
                let id = document.nextAnnotationID
                var next = document
                next.annotations.append(
                    Annotation(
                        id: id,
                        shape: tool == .step ? .step(center: p.original) : .click(tip: p.original),
                        color: style.color, width: style.markerWidth))
                preview(next)
                selection = .annotation(id)
                // Placed on press; a drag before release moves it, and release records one step.
                setDrag(.move(id: id, last: p.original, before: before))
            case .path:
                pathMouseDown(p)
            case .text:
                break
            }
        }
    }

    /// `square` (⇧) draws an ellipse, or resizes it by a corner, as a circle.
    func mouseDragged(_ p: Pointer, map: RenderMap, snap: Bool, square: Bool = false) {
        batch {
            switch drag {
            case .shape(let id, let start, _):
                var next = document
                if let i = next.annotations.firstIndex(where: { $0.id == id }) {
                    next.annotations[i].shape = shape(from: start, to: p.original, square: square)
                    preview(next)
                }
            case .region(let start):
                setPending(regionPending(from: start, to: p.original, snap: snap))
            case .move(let id, let last, let before):
                var next = document
                if let i = next.annotations.firstIndex(where: { $0.id == id }) {
                    next.annotations[i].shape = next.annotations[i].shape.offset(
                        dx: Double(p.original.x - last.x), dy: Double(p.original.y - last.y))
                    preview(next)
                    // A moving blur isn't re-rendered until release; its rect is outlined instead.
                    if case .blur(let rect) = next.annotations[i].shape {
                        setPending(.region(rect))
                    }
                }
                setDrag(.move(id: id, last: p.original, before: before))
            case .resize(let id, let edges, let start, let before):
                resize(
                    id, edges, from: start, to: p, before: before, snap: snap, square: square)
            case .edge(let seam, let edge, let start):
                let delta =
                    seam.axis == .horizontal ? p.rendered.y - start.y : p.rendered.x - start.x
                let from = edge == .before ? seam.band.lowerBound : seam.band.upperBound
                setPending(.edge(seam, edge, from + Int(Double(delta).rounded())))
            case .cropEdges(let edges, let offset):
                let moved = Gestures.adjustingCrop(
                    cropFrame, edges: edges,
                    to: CGPoint(x: p.original.x + offset.x, y: p.original.y + offset.y),
                    width: original.width, height: original.height, minimum: minimumDrag,
                    snapping: snap ? pixels : nil, radius: snapRadius)
                setPending(.crop(moved, guides: snap ? Gestures.cropGuides(moved, in: pixels) : []))
            case .cropBody(let start):
                let moved = Gestures.movingCrop(
                    cropFrame, by: CGPoint(x: p.original.x - start.x, y: p.original.y - start.y),
                    width: original.width, height: original.height)
                setPending(.crop(moved, guides: snap ? Gestures.cropGuides(moved, in: pixels) : []))
            case .freehand(let id, let from, let raw):
                dragFreehand(id: id, from: from, raw: raw, to: p)
            case .vertex(let id, let index, let offset, _):
                var points = vertices(id)
                if points.indices.contains(index) {
                    points[index] = CGPoint(
                        x: p.original.x + offset.x, y: p.original.y + offset.y)
                    previewVertices(id, points)
                }
            case nil:
                break
            }
        }
    }

    func mouseUp(_ p: Pointer, map: RenderMap, snap: Bool, square: Bool = false) {
        batch {
            mouseDragged(p, map: map, snap: snap, square: square)
            let finished = drag
            let shown = pending
            setDrag(nil)
            setPending(nil)
            switch finished {
            case .shape(let id, _, let before):
                guard let annotation = document.annotations.first(where: { $0.id == id }),
                    !isTooSmall(annotation.shape)
                else {
                    preview(before)
                    return
                }
                commit(from: before)
                selection = .annotation(id)
            case .move(let id, _, let before):
                resampleAutoPatch(id)
                commit(from: before)
            case .resize(let id, _, _, let before):
                endResize(id, before: before)
            case .freehand(let id, let from, let raw):
                endFreehand(id: id, from: from, raw: raw)
            case .vertex(_, _, _, let before):
                commit(from: before)
            case .region(let start):
                switch (tool, shown) {
                case (.cut, .cut(let cut)?):
                    apply { $0.cuts.append(cut) }
                case (.cut, nil):
                    // A click, not a drag, under the cut tool selects the annotation it lands on.
                    let reach = Double(hypot(p.original.x - start.x, p.original.y - start.y))
                    guard reach < minimumDrag else { break }
                    selection = HitTest.annotation(
                        at: p.rendered, in: document.annotations, scale: document.scale, slop: slop,
                        map: map
                    ).map(Selection.annotation)
                case (.blur, .region(let rect)?):
                    let id = document.nextAnnotationID
                    apply { doc in
                        doc.annotations.append(
                            Annotation(
                                id: id, shape: .blur(rect: rect),
                                color: style.color, width: style.width))
                    }
                    selection = .annotation(id)
                case (.patch, .region(let rect)?):
                    let id = document.nextAnnotationID
                    apply { $0.annotations.append(groundPatch(id: id, over: rect)) }
                    selection = .annotation(id)
                case (.replace, .region(let rect)?):
                    replace(in: rect)
                case (.replace, nil):
                    replace(in: CGRect(origin: p.original, size: .zero))
                case (.crop, .crop(let crop, _)?):
                    apply { $0.setCrop(crop, width: original.width, height: original.height) }
                default:
                    break
                }
            case .cropEdges, .cropBody:
                guard case .crop(let crop, _)? = shown, crop != cropFrame else { return }
                let whole = PixelRect(x: 0, y: 0, width: original.width, height: original.height)
                apply {
                    $0.setCrop(
                        crop == whole ? nil : crop, width: original.width, height: original.height)
                }
            case .edge(let seam, let edge, _):
                guard case .edge(_, _, let position)? = shown,
                    position != (edge == .before ? seam.band.lowerBound : seam.band.upperBound)
                else { return }
                let extent = seam.axis == .horizontal ? original.height : original.width
                // Cuts live in original pixels: under a crop the seam shows only the part of its
                // band inside the crop, so adjust the whole band and move its edge by the same amount.
                let whole =
                    CutSet.normalized(document.cuts, axis: seam.axis, extent: extent)
                    .first(where: {
                        $0.lowerBound <= seam.band.lowerBound
                            && seam.band.upperBound <= $0.upperBound
                    })
                    ?? seam.band
                let shownEdge = edge == .before ? seam.band.lowerBound : seam.band.upperBound
                let wholeEdge = edge == .before ? whole.lowerBound : whole.upperBound
                let cuts = Gestures.adjusting(
                    document.cuts, axis: seam.axis, band: whole, edge: edge,
                    to: wholeEdge + position - shownEdge,
                    extent: extent, snapping: snap ? pixels : nil, radius: snapRadius)
                // A crop-clipped edge dragged within its off-crop overhang changes nothing visible.
                let crop = map.crop
                let visible =
                    seam.axis == .horizontal
                    ? crop.y..<(crop.y + crop.height) : crop.x..<(crop.x + crop.width)
                func shownBands(_ cuts: [Cut]) -> [Range<Int>] {
                    CutSet.normalized(cuts, axis: seam.axis, extent: extent).compactMap { band in
                        let lower = max(band.lowerBound, visible.lowerBound)
                        let upper = min(band.upperBound, visible.upperBound)
                        return lower < upper ? lower..<upper : nil
                    }
                }
                guard shownBands(cuts) != shownBands(document.cuts) else { return }
                let kept = Gestures.removing(document.cuts, axis: seam.axis, band: whole)
                apply { $0.cuts = cuts }
                // The cut `adjusting` added is whichever one the surviving cuts don't have; the
                // selection is the part of its band the crop shows.
                if let moved = cuts.first(where: { !kept.contains($0) }),
                    let band = CutSet.normalized(cuts, axis: seam.axis, extent: extent)
                        .first(where: {
                            $0.lowerBound <= moved.lower && moved.upper <= $0.upperBound
                        })
                {
                    let lower = max(band.lowerBound, visible.lowerBound)
                    let upper = min(band.upperBound, visible.upperBound)
                    selection = lower < upper ? .seam(seam.axis, lower..<upper) : nil
                }
            case nil:
                break
            }
        }
    }

    /// Abandons a drag in flight: a previewed shape, move or resize goes back to where it started.
    func cancelDrag() {
        batch {
            switch drag {
            case .shape(_, _, let before), .move(_, _, let before), .vertex(_, _, _, let before),
                .resize(_, _, _, let before):
                preview(before)
            case .freehand(let id, let from, let raw):
                settleFreehand(id: id, from: from, raw: raw)
            default: break
            }
            setDrag(nil)
            setPending(nil)
        }
    }

    /// The new annotation for a drag: an arrow's head is where the drag started; with `square`
    /// an ellipse is a circle, its side the drag's longer reach.
    func shape(from start: CGPoint, to end: CGPoint, square: Bool = false) -> Shape {
        var end = end
        if square && tool == .ellipse {
            let side = max(abs(end.x - start.x), abs(end.y - start.y))
            end = CGPoint(
                x: start.x + (end.x < start.x ? -side : side),
                y: start.y + (end.y < start.y ? -side : side))
        }
        let rect = Gestures.rect(from: start, to: end)
        switch tool {
        case .arrow: return .arrow(tail: end, head: start)
        case .highlight: return .highlight(rect: rect)
        case .ellipse: return .ellipse(rect: rect)
        default: return .rectangle(rect: rect)
        }
    }

    func regionPending(from start: CGPoint, to end: CGPoint, snap: Bool) -> Pending? {
        switch tool {
        case .cut:
            return Gestures.cut(
                from: start, to: end, width: original.width, height: original.height,
                minimum: minimumDrag, snapping: snap ? pixels : nil, radius: snapRadius
            ).flatMap { isFull($0.axis) ? nil : .cut($0) }
        case .crop:
            return Gestures.crop(
                from: start, to: end, width: original.width, height: original.height,
                minimum: minimumDrag, snapping: snap ? pixels : nil, radius: snapRadius
            ).map { .crop($0, guides: snap ? Gestures.cropGuides($0, in: pixels) : []) }
        case .patch, .replace:
            return Gestures.patch(
                from: start, to: end, width: original.width, height: original.height,
                minimum: minimumDrag, snapping: snap ? pixels : nil, radius: snapRadius
            ).map { .region($0.cgRect) }
        default:
            var rect = Gestures.rect(from: start, to: end).integral
            // A blur acts on the image's pixels, so one dragged into the gutter keeps to them.
            if tool == .blur {
                rect = rect.intersection(
                    CGRect(x: 0, y: 0, width: original.width, height: original.height))
            }
            guard !rect.isNull, Double(rect.width) >= minimumDrag,
                Double(rect.height) >= minimumDrag
            else { return nil }
            return .region(rect)
        }
    }

    /// The colour of the ground around `rect`: the capture's pixels just outside it, else the
    /// margin colour where the rect lies wholly outside the capture; nil when there is neither.
    func groundColor(around rect: CGRect) -> RGBA? {
        ColorSampler.edgeColor(around: rect, in: pixels) ?? document.marginColor
    }

    /// A new patch over `rect` that follows its ground: the colour around it, else the style's.
    func groundPatch(id: Int, over rect: CGRect) -> Annotation {
        Annotation(
            id: id, shape: .patch(rect: rect, autoColor: true),
            color: .sampled(groundColor(around: rect) ?? style.color.rgba), width: style.width)
    }

    /// A moved or resized patch still following its ground takes the colour around where it now lies; one
    /// with no ground to sample keeps its colour.
    private func resampleAutoPatch(_ id: Int) {
        guard let i = document.annotations.firstIndex(where: { $0.id == id }),
            case .patch(let rect, true) = document.annotations[i].shape,
            let ground = groundColor(around: rect)
        else { return }
        var next = document
        next.annotations[i].color = .sampled(ground)
        preview(next)
    }

    func isTooSmall(_ shape: Shape) -> Bool {
        switch shape {
        case .arrow(let tail, let head):
            return Double(hypot(head.x - tail.x, head.y - tail.y)) < minimumDrag
        case .rectangle(let rect), .ellipse(let rect), .highlight(let rect), .blur(let rect),
            .patch(let rect, _):
            return Double(max(rect.width, rect.height)) < minimumDrag
        case .text, .step, .click, .path:
            return false
        }
    }

    /// The handle of `seam` within slop of rendered point `p`, if any.
    func edge(of seam: Seam, near p: CGPoint) -> SeamEdge? {
        let v = Double(seam.axis == .horizontal ? p.y : p.x)
        let before = abs(v - Double(seam.gap.lowerBound))
        let after = abs(v - Double(seam.gap.upperBound))
        guard min(before, after) <= slop else { return nil }
        return before <= after ? .before : .after
    }
}
