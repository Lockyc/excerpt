import CoreGraphics

/// The sides of a rectangle a handle moves: one for a side's handle, two for a corner's.
public struct RectEdges: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let left = RectEdges(rawValue: 1)
    public static let right = RectEdges(rawValue: 2)
    public static let top = RectEdges(rawValue: 4)
    public static let bottom = RectEdges(rawValue: 8)

    static let horizontal: RectEdges = [.left, .right]
    static let vertical: RectEdges = [.top, .bottom]

    public var isCorner: Bool {
        !isDisjoint(with: .horizontal) && !isDisjoint(with: .vertical)
    }
}

/// The frame a selected annotation is resized by, in rendered pixels, and the sides of it that
/// can move.
public struct ResizeFrame: Equatable, Sendable {
    public let rect: CGRect
    /// Text and markers scale whole, so only their corners are handles.
    let cornersOnly: Bool
    /// The sides with something to stretch: a straight path has none across its line.
    let movable: RectEdges
    /// How far outside `rect` the annotation's own stroke reaches.
    let stroke: Double

    /// What a handle on `edges` moves here; empty when it moves nothing.
    private func allowed(_ edges: RectEdges) -> RectEdges {
        cornersOnly && !edges.isCorner ? [] : edges.intersection(movable)
    }

    /// The sides a press at `p` takes hold of; empty for none.
    public func edges(near p: CGPoint, slop: Double) -> RectEdges {
        allowed(Gestures.edges(of: rect, near: p, slop: max(slop, stroke)))
    }

    /// Where the handles are drawn (`Gestures.handles`).
    public func handles(minimumSide: Double) -> [CGPoint] {
        Gestures.handles(of: rect, minimumSide: minimumSide)
            .filter { !allowed($0.edges).isEmpty }.map(\.point)
    }
}

extension Gestures {
    /// The handle of `rect` within `slop` of `p`: a corner moves two sides, a side one. Empty
    /// when `p` is near no side, or beside a side but past its ends. Inside `rect` the reach is
    /// at most a quarter of its size, so the middle of a small one can still be dragged to move
    /// it.
    public static func edges(of rect: CGRect, near p: CGPoint, slop: Double) -> RectEdges {
        func side(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat, _ a: RectEdges, _ b: RectEdges)
            -> RectEdges?
        {
            let v = Double(v)
            let (low, high) = (Double(low), Double(high))
            guard v >= low - slop, v <= high + slop else { return nil }
            let inner = min(slop, (high - low) / 4)
            if v - low <= inner { return a }
            if high - v <= inner { return b }
            return []
        }
        guard let x = side(p.x, rect.minX, rect.maxX, .left, .right),
            let y = side(p.y, rect.minY, rect.maxY, .top, .bottom)
        else { return [] }
        return x.union(y)
    }

    /// The handles of `rect`: its corners, and the middle of each side at least `minimumSide`
    /// long, so a small rect's handles don't pile up.
    public static func handles(of rect: CGRect, minimumSide: Double) -> [(
        edges: RectEdges, point: CGPoint
    )] {
        let columns: [(RectEdges, CGFloat)] =
            [(.left, rect.minX), (.right, rect.maxX)]
            + (Double(rect.width) >= minimumSide ? [(RectEdges(), rect.midX)] : [])
        let rows: [(RectEdges, CGFloat)] =
            [(.top, rect.minY), (.bottom, rect.maxY)]
            + (Double(rect.height) >= minimumSide ? [(RectEdges(), rect.midY)] : [])
        return columns.flatMap { column in
            rows.map { row in
                (column.0.union(row.0), CGPoint(x: column.1, y: row.1))
            }
        }.filter { !$0.0.isEmpty }
    }

    /// `rect` with its `edges` moved by `delta`, each kept at least `minimum` from the side
    /// opposite.
    public static func resizing(
        _ rect: CGRect, edges: RectEdges, by delta: CGPoint, minimum: Double
    ) -> CGRect {
        var (left, right) = (Double(rect.minX), Double(rect.maxX))
        var (top, bottom) = (Double(rect.minY), Double(rect.maxY))
        if edges.contains(.left) { left = min(left + Double(delta.x), right - minimum) }
        if edges.contains(.right) { right = max(right + Double(delta.x), left + minimum) }
        if edges.contains(.top) { top = min(top + Double(delta.y), bottom - minimum) }
        if edges.contains(.bottom) { bottom = max(bottom + Double(delta.y), top + minimum) }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// `rect` with only its `edges` taken from `other`.
    private static func taking(_ edges: RectEdges, of other: CGRect, into rect: CGRect) -> CGRect {
        let left = edges.contains(.left) ? other.minX : rect.minX
        let right = edges.contains(.right) ? other.maxX : rect.maxX
        let top = edges.contains(.top) ? other.minY : rect.minY
        let bottom = edges.contains(.bottom) ? other.maxY : rect.maxY
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The frame `annotation` is resized by; nil for an arrow, whose ends are its handles, and
    /// for one the render doesn't draw. A path's frame stands `pathGap` rendered pixels clear of
    /// its stroke, so its handles aren't its vertices'.
    public static func resizeFrame(
        of annotation: Annotation, scale: Double, map: RenderMap, pathGap: Double
    ) -> ResizeFrame? {
        guard AnnotationGeometry.isDrawn(annotation, map: map, scale: scale) else { return nil }
        let all: RectEdges = [.left, .right, .top, .bottom]
        switch annotation.shape {
        case .arrow:
            return nil
        case .rectangle(let rect), .ellipse(let rect), .highlight(let rect), .blur(let rect),
            .patch(let rect, _):
            let stroked =
                switch annotation.shape {
                case .rectangle, .ellipse: true
                default: false
                }
            return map.rect(rect.standardized).map {
                ResizeFrame(
                    rect: $0, cornersOnly: false, movable: all,
                    stroke: stroked
                        ? AnnotationGeometry.lineWidth(annotation, scale: scale) / 2 : 0)
            }
        case .path(let points, _, _):
            let extent = AnnotationGeometry.extent(of: points)
            var movable: RectEdges = []
            if extent.width >= 1 { movable.formUnion(.horizontal) }
            if extent.height >= 1 { movable.formUnion(.vertical) }
            return map.rect(AnnotationGeometry.bounds(of: annotation, scale: scale)).map {
                ResizeFrame(
                    rect: $0.insetBy(dx: -pathGap, dy: -pathGap), cornersOnly: false,
                    movable: movable, stroke: 0)
            }
        case .text, .step, .click:
            return HitTest.placedBounds(of: annotation, scale: scale, map: map).map {
                ResizeFrame(rect: $0, cornersOnly: true, movable: all, stroke: 0)
            }
        }
    }

    /// `annotation` with the `edges` of its frame moved by `delta`: original pixels for the
    /// shapes stored as rects and points, rendered pixels for text and markers, which draw at
    /// full size whatever is cut under them (`Shape.isDrawnAtFullSize`).
    ///
    /// A rect moves those sides, a blur's kept to the `width` x `height` image it acts on and a
    /// patch's snapped as a new patch's are; `square` keeps an ellipse's corner drag a circle. A
    /// path's points stretch with its frame. Text scales from the opposite corner, on the size
    /// control's grid. A step or click takes the nearest of the three sizes, staying where it
    /// points.
    public static func resizing(
        _ annotation: Annotation, edges: RectEdges, by delta: CGPoint, square: Bool = false,
        scale: Double, minimum: Double, width: Int, height: Int, snapping buffer: PixelBuffer?,
        radius: Int
    ) -> Annotation {
        guard delta != .zero else { return annotation }
        var next = annotation
        if let old = annotation.shape.rect?.standardized {
            var rect = resizing(old, edges: edges, by: delta, minimum: minimum)
            switch annotation.shape {
            case .ellipse where square && edges.isCorner:
                let side = max(rect.width, rect.height)
                rect = CGRect(
                    x: edges.contains(.left) ? rect.maxX - side : rect.minX,
                    y: edges.contains(.top) ? rect.maxY - side : rect.minY, width: side,
                    height: side)
            case .blur:
                let kept = rect.integral.intersection(
                    CGRect(x: 0, y: 0, width: width, height: height))
                guard !kept.isEmpty else { return annotation }
                rect = taking(edges, of: kept, into: old)
            case .patch:
                guard
                    let snapped = patch(
                        from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY), width: width,
                        height: height, minimum: 1, snapping: buffer, radius: radius)
                else { return annotation }
                rect = taking(edges, of: snapped.cgRect, into: old)
            default:
                break
            }
            next.shape = annotation.shape.with(rect: rect)
            return next
        }
        if case .path(let points, _, _) = annotation.shape {
            let old = AnnotationGeometry.extent(of: points)
            let new = resizing(old, edges: edges, by: delta, minimum: minimum)
            func stretch(
                _ v: CGFloat, _ low: CGFloat, _ size: CGFloat, _ newLow: CGFloat, _ newSize: CGFloat
            ) -> CGFloat {
                size > 0 ? newLow + (v - low) / size * newSize : v
            }
            next.shape = annotation.shape.with(
                vertices: points.map {
                    CGPoint(
                        x: stretch($0.x, old.minX, old.width, new.minX, new.width),
                        y: stretch($0.y, old.minY, old.height, new.minY, new.height))
                })
            return next
        }
        let bounds = AnnotationGeometry.bounds(of: annotation, scale: scale)
        func corner(_ rect: CGRect, opposite: Bool) -> CGPoint {
            CGPoint(
                x: edges.contains(.left) != opposite ? rect.minX : rect.maxX,
                y: edges.contains(.top) != opposite ? rect.minY : rect.maxY)
        }
        let held = corner(bounds, opposite: false)
        if case .text(let origin, let string, let background, _) = annotation.shape,
            var style = annotation.textStyle
        {
            let anchor = corner(bounds, opposite: true)
            style.points = TextStyle.snapped(
                style.points * growth(from: anchor, held: held, by: delta))
            next.shape = .text(origin: origin, string: string, background: background, style: style)
            let moved = corner(AnnotationGeometry.bounds(of: next, scale: scale), opposite: true)
            next.shape = next.shape.offset(
                dx: Double(anchor.x - moved.x), dy: Double(anchor.y - moved.y))
        } else if annotation.shape.isMarker {
            let centre = CGPoint(x: bounds.midX, y: bounds.midY)
            let wanted =
                annotation.width.stepPoints * growth(from: centre, held: held, by: delta)
            next.width = StrokeWidth.allCases.min {
                abs($0.stepPoints - wanted) < abs($1.stepPoints - wanted)
            }!
        }
        return next
    }

    /// How many times its size something grows when its corner at `held` moves by `delta` away
    /// from `anchor`, measured along the line between them; never below zero.
    private static func growth(from anchor: CGPoint, held: CGPoint, by delta: CGPoint) -> Double {
        let (dx, dy) = (Double(held.x - anchor.x), Double(held.y - anchor.y))
        let squared = dx * dx + dy * dy
        guard squared > 0 else { return 1 }
        return max(0, 1 + (Double(delta.x) * dx + Double(delta.y) * dy) / squared)
    }
}
