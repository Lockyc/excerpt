import CoreGraphics

/// The editor's six colours.
public enum Palette: String, Codable, CaseIterable, Sendable {
    case red
    case orange
    case yellow
    case green
    case blue
    case black

    /// What a new annotation gets.
    public static let initial = Palette.red

    public var rgba: RGBA {
        switch self {
        case .red: RGBA(r: 255, g: 59, b: 48, a: 255)
        case .orange: RGBA(r: 255, g: 149, b: 0, a: 255)
        case .yellow: RGBA(r: 255, g: 214, b: 10, a: 255)
        case .green: RGBA(r: 52, g: 199, b: 89, a: 255)
        case .blue: RGBA(r: 0, g: 122, b: 255, a: 255)
        case .black: RGBA(r: 0, g: 0, b: 0, a: 255)
        }
    }

    /// The ink for text and numbers drawn on a fill of this colour: black on yellow, white on
    /// the rest.
    public var contrastingInk: RGBA {
        self == .yellow ? RGBA(r: 0, g: 0, b: 0, a: 255) : RGBA(r: 255, g: 255, b: 255, a: 255)
    }
}

/// The editor's three sizes. One control sets the stroke of shapes, the size of text and the
/// size of steps.
public enum StrokeWidth: String, Codable, CaseIterable, Sendable {
    case thin
    case medium
    case thick

    /// What a new annotation gets.
    public static let initial = StrokeWidth.medium

    /// Stroke width in points.
    public var points: Double {
        switch self {
        case .thin: 5
        case .medium: 10
        case .thick: 15
        }
    }

    /// Text size in points.
    public var textPoints: Double {
        switch self {
        case .thin: 20
        case .medium: 30
        case .thick: 45
        }
    }

    /// Click marker height, tip to tail, in points.
    public var clickPoints: Double { stepPoints * 1.25 }

    /// Step circle diameter in points.
    public var stepPoints: Double {
        switch self {
        case .thin: 28
        case .medium: 40
        case .thick: 56
        }
    }
}

/// What an annotation draws, in original pixels with the origin at the top left.
public enum Shape: Codable, Equatable, Sendable {
    /// The head is where the arrow points.
    case arrow(tail: CGPoint, head: CGPoint)
    case rectangle(rect: CGRect)
    /// The ellipse inscribed in `rect`, stroked as a rectangle is.
    case ellipse(rect: CGRect)
    /// `origin` is the top-left of the first line, with or without a background. `background`
    /// true sets the text on a pill of its colour; nil, which text saved before backgrounds
    /// has, draws plain like false. `style` nil is legacy text (`TextStyle`); with one,
    /// `origin` is the top of the first line and its left edge or horizontal centre by the
    /// style's alignment.
    case text(origin: CGPoint, string: String, background: Bool? = nil, style: TextStyle? = nil)
    case highlight(rect: CGRect)
    /// Destructive: pixelated over noise in the render, before crop and cuts.
    case blur(rect: CGRect)
    /// A numbered circle. The number is not stored: it is the step's rank among the document's
    /// steps (`AnnotationGeometry.stepNumbers`).
    case step(center: CGPoint)
    /// A mouse pointer with click lines beside its tip, the tip at `tip`: "click here".
    case click(tip: CGPoint)
    /// A polyline through `points`, or a polygon when `closed`. `fill` tints a closed path's
    /// inside as a highlight does; an open path keeps it but doesn't draw it.
    case path(points: [CGPoint], closed: Bool, fill: Bool)
    /// A solid, unstroked fill that conceals what is under it. `autoColor` true re-samples its
    /// colour from the surrounding pixels; false keeps the colour as chosen.
    case patch(rect: CGRect, autoColor: Bool)

    /// The shape's name alone, never its text, for the use log.
    public var kind: String {
        switch self {
        case .arrow: "arrow"
        case .rectangle: "rectangle"
        case .ellipse: "ellipse"
        case .text: "text"
        case .highlight: "highlight"
        case .blur: "blur"
        case .step: "step"
        case .click: "click"
        case .path: "path"
        case .patch: "patch"
        }
    }

    /// The same shape moved by `dx`, `dy`.
    public func offset(dx: Double, dy: Double) -> Shape {
        func move(_ p: CGPoint) -> CGPoint { CGPoint(x: Double(p.x) + dx, y: Double(p.y) + dy) }
        func move(_ r: CGRect) -> CGRect { r.offsetBy(dx: dx, dy: dy) }
        switch self {
        case .arrow(let tail, let head): return .arrow(tail: move(tail), head: move(head))
        case .rectangle(let rect): return .rectangle(rect: move(rect))
        case .ellipse(let rect): return .ellipse(rect: move(rect))
        case .text(let origin, let string, let background, let style):
            return .text(origin: move(origin), string: string, background: background, style: style)
        case .highlight(let rect): return .highlight(rect: move(rect))
        case .blur(let rect): return .blur(rect: move(rect))
        case .patch(let rect, let autoColor): return .patch(rect: move(rect), autoColor: autoColor)
        case .step(let center): return .step(center: move(center))
        case .click(let tip): return .click(tip: move(tip))
        case .path(let points, let closed, let fill):
            return .path(points: points.map { move($0) }, closed: closed, fill: fill)
        }
    }

    /// The points a selected shape is reshaped by: an arrow's tail then head, a path's points;
    /// nil for shapes reshaped otherwise.
    public var vertices: [CGPoint]? {
        switch self {
        case .arrow(let tail, let head): return [tail, head]
        case .path(let points, _, _): return points
        default: return nil
        }
    }

    /// The same shape through `vertices`, in `vertices`' order; an arrow takes the first two.
    public func with(vertices: [CGPoint]) -> Shape {
        switch self {
        case .arrow where vertices.count >= 2: return .arrow(tail: vertices[0], head: vertices[1])
        case .path(_, let closed, let fill):
            return .path(points: vertices, closed: closed, fill: fill)
        default: return self
        }
    }

    /// The rect of a shape stored as one; nil for the rest.
    public var rect: CGRect? {
        switch self {
        case .rectangle(let rect), .ellipse(let rect), .highlight(let rect), .blur(let rect),
            .patch(let rect, _):
            return rect
        case .arrow, .text, .step, .click, .path: return nil
        }
    }

    /// The same shape on `rect`; unchanged for a shape not stored as one.
    public func with(rect: CGRect) -> Shape {
        switch self {
        case .rectangle: return .rectangle(rect: rect)
        case .ellipse: return .ellipse(rect: rect)
        case .highlight: return .highlight(rect: rect)
        case .blur: return .blur(rect: rect)
        case .patch(_, let autoColor): return .patch(rect: rect, autoColor: autoColor)
        case .arrow, .text, .step, .click, .path: return self
        }
    }

    /// Text and markers: placed through the render map by one point and drawn at full size.
    public var isDrawnAtFullSize: Bool {
        switch self {
        case .text, .step, .click: true
        default: false
        }
    }

    public var isBlur: Bool {
        if case .blur = self { return true }
        return false
    }

    public var isPatch: Bool {
        if case .patch = self { return true }
        return false
    }

    public var isStep: Bool {
        if case .step = self { return true }
        return false
    }

    /// A step or a click: placed by a click, sized by the markers' own size.
    public var isMarker: Bool {
        switch self {
        case .step, .click: true
        default: false
        }
    }
}

public struct Annotation: Codable, Equatable, Sendable, Identifiable {
    /// Unique within its document (`EditDocument.nextAnnotationID`).
    public var id: Int
    public var shape: Shape
    public var color: AnnotationColor
    public var width: StrokeWidth

    public init(
        id: Int, shape: Shape, color: AnnotationColor = .initial, width: StrokeWidth = .initial
    ) {
        self.id = id
        self.shape = shape
        self.color = color
        self.width = width
    }

    /// The style text is drawn in: its own, else legacy text's (`style` nil) — the preset's
    /// `StrokeWidth.textPoints`, bold, sans, left. Nil for other kinds.
    public var textStyle: TextStyle? {
        guard case .text(_, _, _, let style) = shape else { return nil }
        return style ?? TextStyle(points: width.textPoints)
    }
}
