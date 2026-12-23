import AppKit
import ExcerptCore

/// The handles the editors draw on what can be resized: their look and the pointer over them.
enum Handles {
    /// A handle's radius, and the shortest side that gets a handle in its middle, in points.
    static let radius: CGFloat = 5
    static let minimumSide: Double = 32

    /// A white disc ringed in the context's stroke colour and line width; filled with the
    /// accent when `active`, the one a press is about to take.
    @MainActor
    static func draw(
        at centre: CGPoint, radius: CGFloat, in context: CGContext, active: Bool = false
    ) {
        let knob = CGRect(
            x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)
        context.setFillColor(
            active ? NSColor.controlAccentColor.cgColor : CGColor(gray: 1, alpha: 1))
        context.fillEllipse(in: knob)
        context.strokeEllipse(in: knob)
    }

    /// The frame-resize cursor for the side or corner `edges` moves.
    @MainActor
    static func cursor(_ edges: RectEdges) -> NSCursor {
        let position: NSCursor.FrameResizePosition =
            switch (
                edges.contains(.left), edges.contains(.right), edges.contains(.top),
                edges.contains(.bottom)
            ) {
            case (true, _, true, _): .topLeft
            case (true, _, _, true): .bottomLeft
            case (_, true, true, _): .topRight
            case (_, true, _, true): .bottomRight
            case (true, _, _, _): .left
            case (_, true, _, _): .right
            case (_, _, true, _): .top
            default: .bottom
            }
        return NSCursor.frameResize(position: position, directions: .all)
    }
}
