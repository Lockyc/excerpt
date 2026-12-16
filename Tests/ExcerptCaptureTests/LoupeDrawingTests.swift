import AppKit
import Testing

@testable import ExcerptCapture

/// The loupe as drawn, rendered off screen from the overlay's layers.
@MainActor @Suite struct LoupeDrawingTests {
    private static let size = CGSize(width: 800, height: 600)

    /// 800 × 600 points at 1×, in quarters that meet at (400, 300): red and green over blue
    /// and magenta.
    private static let quarters: CGImage = {
        let context = CGContext(
            data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let quarters: [(x: CGFloat, y: CGFloat, color: [CGFloat])] = [
            (0, 300, [1, 0, 0]), (400, 300, [0, 1, 0]), (0, 0, [0, 0, 1]), (400, 0, [1, 0, 1]),
        ]
        for (x, y, color) in quarters {
            context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
            context.fill(CGRect(x: x, y: y, width: 400, height: 300))
        }
        return context.makeImage()!
    }()

    /// The overlay in `mode`, presented with the pointer at `points[0]`, then pressed there and
    /// dragged through the rest; top-left points.
    private func rendered(_ points: CGPoint..., mode: SelectionMode = .area)
        -> NSBitmapImageRep
    {
        let frame = CGRect(origin: .zero, size: Self.size)
        let window = OverlayWindow(
            displayID: 1, frame: frame, finish: { _ in }, beginDrag: { _ in false },
            wholeDisplay: {})
        window.present(
            still: DisplayStill(displayID: 1, frame: frame, scale: 1, image: Self.quarters),
            mode: mode, mouse: CGPoint(x: points[0].x, y: frame.height - points[0].y))
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: CGPoint(x: point.x, y: frame.height - point.y),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 0)!
        }
        let view = window.contentView!
        if points.count > 1 { view.mouseDown(with: event(.leftMouseDown, points[0])) }
        for point in points.dropFirst() {
            view.mouseDragged(with: event(.leftMouseDragged, point))
        }
        window.displayIfNeeded()
        CATransaction.flush()
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 600, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
        // CALayer renders bottom-left first; the bitmap is read top-left first.
        context.translateBy(x: 0, y: 600)
        context.scaleBy(x: 1, y: -1)
        view.layer!.render(in: context)
        return bitmap
    }

    private func rgb(_ bitmap: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> [Int] {
        let colour = bitmap.colorAt(x: Int(x), y: Int(y))!.usingColorSpace(.deviceRGB)!
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map {
            Int(($0 * 255).rounded())
        }
    }

    /// The loupe's centre for a cursor at `point`, on the side given by `x` and `y` (±1).
    private func centre(_ point: CGPoint, x: CGFloat = 1, y: CGFloat = 1) -> CGPoint {
        let offset = OverlayView.loupeGap + OverlayView.loupeDiameter / 2
        return CGPoint(x: point.x + x * offset, y: point.y + y * offset)
    }

    @Test func crosshairCrossesTheLoupeAtItsCentre() {
        let cursor = CGPoint(x: 200, y: 100)
        let bitmap = rendered(cursor)
        let c = centre(cursor)
        for offset: CGFloat in [-80, -30, 30, 80] {
            for (x, y) in [(c.x + offset, c.y), (c.x, c.y + offset)] {
                // The line straddles the centre, so it is the brighter of the two pixels there.
                let lit = max(rgb(bitmap, x, y)[1], rgb(bitmap, x - 1, y - 1)[1])
                #expect(lit > 100, "no line at \(x), \(y)")
            }
            #expect(rgb(bitmap, c.x + offset, c.y + offset) == [255, 0, 0])
        }
    }

    /// Four colours meet at the cursor, so they meet at the loupe's centre, while drawing too.
    @Test func theLoupeIsCentredOnTheCursor() {
        let cursor = CGPoint(x: 400, y: 300)
        for (bitmap, c) in [
            (rendered(cursor), centre(cursor)),
            (rendered(CGPoint(x: 100, y: 100), cursor), centre(cursor)),
        ] {
            #expect(rgb(bitmap, c.x - 5, c.y - 5) == [255, 0, 0])
            #expect(rgb(bitmap, c.x + 5, c.y - 5) == [0, 255, 0])
            #expect(rgb(bitmap, c.x - 5, c.y + 5) == [0, 0, 255])
            #expect(rgb(bitmap, c.x + 5, c.y + 5) == [255, 0, 255])
        }
    }

    /// Off the display is black, and the pixels beside it keep their place.
    @Test func atTheDisplaysEdgeThePixelsAreNotStretched() {
        let cursor = CGPoint(x: 2, y: 100)
        let bitmap = rendered(cursor)
        let c = centre(cursor)
        let edge = c.x - 2 * OverlayView.loupeMagnification
        #expect(rgb(bitmap, edge - 4, c.y - 20) == [0, 0, 0])
        #expect(rgb(bitmap, edge + 4, c.y - 20) == [255, 0, 0])
    }

    /// Drawing up and left, the loupe sits up and left, clear of the selection and its size.
    @Test func theLoupeKeepsOffTheSelection() {
        let cursor = CGPoint(x: 400, y: 300)
        let bitmap = rendered(CGPoint(x: 600, y: 500), cursor)
        let c = centre(cursor, x: -1, y: -1)
        #expect(rgb(bitmap, c.x - 5, c.y - 5) == [255, 0, 0])
        #expect(rgb(bitmap, c.x + 5, c.y + 5) == [255, 0, 255])
        #expect(rgb(bitmap, 500, 400) == [255, 0, 255])  // the selection, uncovered
    }

    /// A press beside an edge still holds it: the crosshair marks the edge, not the pointer.
    @Test func resizingCentresTheLoupeOnTheHeldEdge() {
        let previous = ScrollRegion(
            displayID: 1, displayFrame: CGRect(origin: .zero, size: Self.size), scale: 1,
            pixelRect: CGRect(x: 100, y: 100, width: 250, height: 400), primaryHeight: 600)
        // Pressed 4 points outside the right edge, then dragged until that edge is at 400.
        let bitmap = rendered(
            CGPoint(x: 354, y: 310), CGPoint(x: 404, y: 310),
            mode: .scrollingArea(previous: previous, previousWindow: nil, windows: []))
        let c = centre(CGPoint(x: 400, y: 310))
        #expect(rgb(bitmap, c.x - 5, c.y + 20) == [0, 0, 255])
        #expect(rgb(bitmap, c.x + 5, c.y + 20) == [255, 0, 255])
    }
}
