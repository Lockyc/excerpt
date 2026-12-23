import CoreGraphics
import ExcerptCore
import ExcerptTestSupport
import Testing

@testable import ExcerptEditor

@Suite struct ResizeTests {
    static let box = CGRect(x: 100, y: 100, width: 80, height: 60)

    /// One of every shape, and the tool that draws it.
    static let every: [(Tool, Shape)] = [
        (.arrow, .arrow(tail: CGPoint(x: 100, y: 100), head: CGPoint(x: 180, y: 160))),
        (.rectangle, .rectangle(rect: box)), (.ellipse, .ellipse(rect: box)),
        (
            .path,
            .path(
                points: [
                    CGPoint(x: 100, y: 100), CGPoint(x: 180, y: 120), CGPoint(x: 140, y: 160),
                ], closed: false, fill: false)
        ),
        (.text, .text(origin: CGPoint(x: 100, y: 100), string: "Total")),
        (.step, .step(center: CGPoint(x: 140, y: 130))),
        (.click, .click(tip: CGPoint(x: 140, y: 130))), (.highlight, .highlight(rect: box)),
        (.blur, .blur(rect: box)), (.patch, .patch(rect: box, autoColor: true)),
    ]

    func model(_ annotations: [Annotation], cuts: [Cut] = []) -> EditorModel {
        EditorModel(
            original: Fixtures.sheet(width: 360, height: 400),
            document: EditDocument(scale: 1, cuts: cuts, annotations: annotations, salt: 7))
    }

    func map(_ m: EditorModel) -> RenderMap {
        Renderer.renderBase(m.original, edits: m.baseDocument).map
    }

    func drag(_ m: EditorModel, from: CGPoint, by delta: CGPoint) {
        let map = map(m)
        let to = CGPoint(x: from.x + delta.x, y: from.y + delta.y)
        m.mouseDown(Pointer(rendered: from, map: map), map: map)
        m.mouseDragged(Pointer(rendered: to, map: map), map: map, snap: false)
        m.mouseUp(Pointer(rendered: to, map: map), map: map, snap: false)
    }

    /// Every kind, under the tool that draws it and under Select, resizes by its bottom right
    /// handle as one undoable step, without a second item being drawn.
    @Test(arguments: every.indices, [true, false])
    func everyKindResizesByItsHandle(_ index: Int, underSelect: Bool) {
        let (tool, shape) = Self.every[index]
        let m = model([Annotation(id: 1, shape: shape)])
        m.tool = underSelect ? .select : tool
        m.selection = .annotation(1)
        let before = m.document
        let corner: CGPoint
        if let frame = m.selectedFrame(map: map(m)) {
            corner = CGPoint(x: frame.rect.maxX, y: frame.rect.maxY)
        } else {
            corner = shape.vertices!.last!
        }
        drag(m, from: corner, by: CGPoint(x: 24, y: 24))
        #expect(m.document.annotations.count == 1)
        #expect(m.document != before)
        let scale = 1.0
        #expect(
            AnnotationGeometry.bounds(of: m.document.annotations[0], scale: scale).width
                > AnnotationGeometry.bounds(of: before.annotations[0], scale: scale).width)
        #expect(m.selection == .annotation(1))
        m.undo()
        #expect(m.document == before && !m.canUndo)
    }

    @Test(arguments: every.indices)
    func aPressOnAHandleWithoutADragChangesNothing(_ index: Int) {
        let m = model([Annotation(id: 1, shape: Self.every[index].1)])
        m.tool = .select
        m.selection = .annotation(1)
        guard let frame = m.selectedFrame(map: map(m)) else { return }
        drag(m, from: CGPoint(x: frame.rect.maxX, y: frame.rect.maxY), by: .zero)
        #expect(!m.canUndo)
    }

    @Test func theInsideStillMoves() {
        let m = model([Annotation(id: 1, shape: .highlight(rect: Self.box))])
        m.tool = .select
        m.selection = .annotation(1)
        drag(m, from: CGPoint(x: 140, y: 130), by: CGPoint(x: 10, y: 5))
        #expect(m.document.annotations[0].shape.rect == Self.box.offsetBy(dx: 10, dy: 5))
    }

    @Test func aBlurRendersAgainOnlyOnRelease() {
        let m = model([Annotation(id: 1, shape: .blur(rect: Self.box))])
        m.tool = .select
        m.selection = .annotation(1)
        let base = m.baseDocument
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 180, y: 130), map: map), map: map)
        let to = Pointer(rendered: CGPoint(x: 220, y: 130), map: map)
        m.mouseDragged(to, map: map, snap: false)
        #expect(m.baseDocument == base)
        #expect(m.pending == .region(CGRect(x: 100, y: 100, width: 120, height: 60)))
        m.mouseUp(to, map: map, snap: false)
        #expect(m.baseDocument != base)
    }

    @Test func aResizeAcrossASeamFollowsThePointer() {
        let m = model(
            [Annotation(id: 1, shape: .rectangle(rect: Self.box))],
            cuts: [Cut(axis: .horizontal, lower: 200, upper: 300)])
        m.tool = .select
        m.selection = .annotation(1)
        let map = map(m)
        let end = map.point(CGPoint(x: 140, y: 340))
        drag(m, from: CGPoint(x: 140, y: 160), by: CGPoint(x: 0, y: end.y - 160))
        #expect(m.document.annotations[0].shape.rect?.maxY == 340)
    }

    @Test func aResizedMarkersSizeIsTheNextOnes() {
        let m = model([Annotation(id: 1, shape: .step(center: CGPoint(x: 140, y: 130)))])
        m.tool = .step
        m.selection = .annotation(1)
        drag(m, from: CGPoint(x: 160, y: 150), by: CGPoint(x: 10, y: 10))
        #expect(m.document.annotations[0].width == .thick)
        #expect(m.style.markerWidth == .thick && m.style.width == .medium)
    }

    @Test func changingToolMidResizeRestoresIt() {
        let m = model([Annotation(id: 1, shape: .rectangle(rect: Self.box))])
        m.tool = .select
        m.selection = .annotation(1)
        let before = m.document
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 180, y: 160), map: map), map: map)
        m.mouseDragged(
            Pointer(rendered: CGPoint(x: 220, y: 200), map: map), map: map, snap: false)
        #expect(m.document != before)
        m.tool = .arrow
        #expect(m.document == before && !m.canUndo)
    }
}
