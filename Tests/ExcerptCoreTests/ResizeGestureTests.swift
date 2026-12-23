import CoreGraphics
import ExcerptTestSupport
import Testing

@testable import ExcerptCore

@Suite struct ResizeGestureTests {
    let rect = CGRect(x: 100, y: 100, width: 80, height: 60)

    func resized(
        _ shape: Shape, _ edges: RectEdges, _ dx: Double, _ dy: Double, square: Bool = false,
        snapping: PixelBuffer? = nil, width: StrokeWidth = .medium
    ) -> Annotation {
        Gestures.resizing(
            Annotation(id: 1, shape: shape, width: width), edges: edges,
            by: CGPoint(x: dx, y: dy), square: square, scale: 1, minimum: 4, width: 360,
            height: 400, snapping: snapping, radius: 12)
    }

    @Test func everyRectShapeMovesOnlyTheHeldSides() {
        let shapes: [Shape] = [
            .rectangle(rect: rect), .ellipse(rect: rect), .highlight(rect: rect),
            .blur(rect: rect), .patch(rect: rect, autoColor: true),
        ]
        for shape in shapes {
            #expect(
                resized(shape, [.right, .bottom], 20, 10).shape
                    == shape.with(rect: CGRect(x: 100, y: 100, width: 100, height: 70)))
            #expect(
                resized(shape, .left, -20, 50).shape
                    == shape.with(rect: CGRect(x: 80, y: 100, width: 100, height: 60)))
        }
    }

    @Test func aSideStopsShortOfTheOneOpposite() {
        #expect(
            resized(.highlight(rect: rect), .left, 500, 0).shape.rect
                == CGRect(x: 176, y: 100, width: 4, height: 60))
    }

    @Test func aSquareCornerDragMakesACircleHeldAtTheOppositeCorner() {
        #expect(
            resized(.ellipse(rect: rect), [.left, .top], -20, 0, square: true).shape.rect
                == CGRect(x: 80, y: 60, width: 100, height: 100))
    }

    @Test func aBlurStaysInsideTheImage() {
        #expect(
            resized(.blur(rect: rect), [.left, .top], -300, -300).shape.rect
                == CGRect(x: 0, y: 0, width: 180, height: 160))
    }

    @Test func aPatchSnapsOnlyTheSideThatMoves() {
        // Uniform everywhere but a gridline-free gradient: every line of a flat image is
        // uniform, so a side re-snapped without being held would creep.
        let flat = PixelBuffer(
            Fixtures.paint(width: 360, height: 400) { _, _ in RGBA(r: 9, g: 9, b: 9, a: 255) })
        let moved = resized(
            .patch(rect: rect, autoColor: true), .right, 20, 0, snapping: flat)
        #expect(moved.shape.rect == CGRect(x: 100, y: 100, width: 100, height: 60))
    }

    @Test func aPathStretchesWithItsFrame() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 20), CGPoint(x: 100, y: 40)]
        let path = resized(
            .path(points: points, closed: false, fill: false), [.right, .bottom], 100, 40)
        #expect(
            path.shape.vertices == [
                CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 40), CGPoint(x: 200, y: 80),
            ])
    }

    @Test func aStraightPathStretchesOnlyAlongItsLine() {
        let map = Renderer.map(width: 360, height: 400, edits: EditDocument(scale: 1))
        let line = Annotation(
            id: 1,
            shape: .path(
                points: [CGPoint(x: 50, y: 100), CGPoint(x: 150, y: 100)], closed: false,
                fill: false))
        let frame = Gestures.resizeFrame(of: line, scale: 1, map: map, pathGap: 8)!
        #expect(
            frame.edges(near: CGPoint(x: frame.rect.maxX, y: frame.rect.maxY), slop: 6) == .right)
        #expect(frame.edges(near: CGPoint(x: 100, y: frame.rect.minY), slop: 6) == [])
    }

    @Test(arguments: [TextAlign.left, .centered])
    func textScalesFromTheOppositeCorner(_ alignment: TextAlign) {
        let text = Shape.text(
            origin: CGPoint(x: 100, y: 100), string: "Total\nowing", background: true,
            style: TextStyle(points: 20, alignment: alignment))
        let before = AnnotationGeometry.bounds(of: Annotation(id: 1, shape: text), scale: 1)
        let bigger = resized(text, [.left, .top], -before.width, -before.height)
        let after = AnnotationGeometry.bounds(of: bigger, scale: 1)
        #expect(bigger.textStyle?.points == 40)
        #expect(abs(after.maxX - before.maxX) < 0.01 && abs(after.maxY - before.maxY) < 0.01)
        #expect(resized(text, [.right, .bottom], -5000, -5000).textStyle?.points == 4)
    }

    @Test func aMarkerTakesTheNearestSizeAndStaysPut() {
        for shape in [
            Shape.step(center: CGPoint(x: 90, y: 90)), .click(tip: CGPoint(x: 90, y: 90)),
        ] {
            let bigger = resized(shape, [.right, .bottom], 10, 10)
            #expect(bigger.width == .thick && bigger.shape == shape)
            #expect(resized(shape, [.right, .bottom], -10, -10).width == .thin)
            #expect(resized(shape, [.right, .bottom], 1, 1).width == .medium)
        }
    }

    @Test func aSmallRectKeepsAMiddleToMoveItBy() {
        let small = CGRect(x: 0, y: 0, width: 200, height: 12)
        #expect(Gestures.edges(of: small, near: CGPoint(x: 100, y: 6), slop: 6) == [])
        #expect(Gestures.edges(of: small, near: CGPoint(x: 100, y: 1), slop: 6) == .top)
        #expect(Gestures.handles(of: small, minimumSide: 32).count == 6)
        #expect(Gestures.handles(of: rect, minimumSide: 32).count == 8)
    }
}
