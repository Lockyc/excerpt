import CoreGraphics
import ExcerptCore
import ExcerptTestSupport
import Testing

@testable import ExcerptEditor

@Suite struct EditorDragTests {
    func model(_ document: EditDocument = EditDocument(scale: 1, salt: 7)) -> EditorModel {
        EditorModel(original: Fixtures.sheet(width: 360, height: 400), document: document)
    }

    func map(_ m: EditorModel) -> RenderMap {
        Renderer.renderBase(m.original, edits: m.baseDocument).map
    }

    func pointer(_ m: EditorModel, _ x: Double, _ y: Double) -> Pointer {
        Pointer(rendered: CGPoint(x: x, y: y), map: map(m))
    }

    /// Drags in rendered pixels through the model's current map.
    func drag(
        _ m: EditorModel, _ from: CGPoint, _ to: CGPoint, snap: Bool = false
    ) {
        let map = map(m)
        m.mouseDown(Pointer(rendered: from, map: map), map: map)
        let middle = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        m.mouseDragged(Pointer(rendered: middle, map: map), map: map, snap: snap)
        m.mouseUp(Pointer(rendered: to, map: map), map: map, snap: snap)
    }

    @Test func theArrowDragStartsAtTheHead() {
        let m = model()
        m.tool = .arrow
        m.setColor(.palette(.green))
        drag(m, CGPoint(x: 200, y: 100), CGPoint(x: 50, y: 300))
        #expect(
            m.document.annotations == [
                Annotation(
                    id: 1,
                    shape: .arrow(tail: CGPoint(x: 50, y: 300), head: CGPoint(x: 200, y: 100)),
                    color: .palette(.green))
            ])
        #expect(m.selection == .annotation(1))
        m.undo()
        #expect(m.document.annotations.isEmpty && !m.canUndo)
    }

    @Test func aDrawingToolGrabsItsOwnKindAndDrawsOverOthers() {
        let m = model()
        m.tool = .highlight
        drag(m, CGPoint(x: 20, y: 20), CGPoint(x: 300, y: 200))
        m.tool = .arrow
        drag(m, CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100))  // starts inside the highlight
        #expect(m.document.annotations.count == 2)
        m.selection = nil
        drag(m, CGPoint(x: 150, y: 100), CGPoint(x: 150, y: 150))  // on the arrow: moves it
        #expect(m.document.annotations.count == 2)
        #expect(m.selection == .annotation(2))
        #expect(
            m.document.annotations[1].shape
                == .arrow(tail: CGPoint(x: 200, y: 150), head: CGPoint(x: 100, y: 150)))
    }

    /// Each step of a move changes the document, the drag and, for a blur, the pending outline;
    /// the canvas and window refresh once for it.
    @Test func eachInputEventIsOneChange() {
        let m = model(
            EditDocument(
                scale: 1,
                annotations: [
                    note(1, CGRect(x: 20, y: 20, width: 80, height: 60)),
                    Annotation(
                        id: 2, shape: .blur(rect: CGRect(x: 200, y: 200, width: 80, height: 60))),
                ], salt: 7))
        var changes = 0
        m.onChange = { changes += 1 }
        m.tool = Tool.select
        #expect(changes == 1)
        let map = self.map(m)
        for start in [CGPoint(x: 20, y: 50), CGPoint(x: 240, y: 230)] {
            changes = 0
            m.mouseDown(Pointer(rendered: start, map: map), map: map)
            #expect(changes == 1)
            changes = 0
            let moved = CGPoint(x: start.x + 30, y: start.y + 20)
            m.mouseDragged(Pointer(rendered: moved, map: map), map: map, snap: false)
            #expect(changes == 1)
            changes = 0
            m.mouseUp(Pointer(rendered: moved, map: map), map: map, snap: false)
            #expect(changes == 1)
        }
        changes = 0
        m.undo()
        #expect(changes == 1)
    }

    @Test func rectanglesAndHighlightsAreDraggedOutFromAnyCorner() {
        let m = model()
        m.tool = .rectangle
        drag(m, CGPoint(x: 100, y: 90), CGPoint(x: 20, y: 30))
        m.tool = .highlight
        drag(m, CGPoint(x: 10, y: 200), CGPoint(x: 110, y: 220))
        #expect(
            m.document.annotations.map(\.shape) == [
                .rectangle(rect: CGRect(x: 20, y: 30, width: 80, height: 60)),
                .highlight(rect: CGRect(x: 10, y: 200, width: 100, height: 20)),
            ])
    }

    @Test func aClickWithoutADragAddsNothing() {
        let m = model()
        m.tool = .rectangle
        drag(m, CGPoint(x: 100, y: 90), CGPoint(x: 101, y: 91))
        #expect(m.document.annotations.isEmpty && !m.canUndo)
    }

    @Test func aCutIsPendingWhileDraggingAndAppliedOnRelease() {
        let m = model()
        m.tool = .cut
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 100, y: 47), map: map), map: map)
        m.mouseDragged(Pointer(rendered: CGPoint(x: 104, y: 154), map: map), map: map, snap: true)
        #expect(m.pending == .cut(Cut(axis: .horizontal, lower: 40, upper: 160)))
        #expect(m.document.cuts.isEmpty)
        m.mouseUp(Pointer(rendered: CGPoint(x: 104, y: 154), map: map), map: map, snap: true)
        #expect(m.document.cuts == [Cut(axis: .horizontal, lower: 40, upper: 160)])
        #expect(m.pending == nil)
    }

    @Test func aFullAxisTakesNoMoreCutsAndSaysSo() {
        let full = [Cut](
            repeating: Cut(axis: .horizontal, lower: 10, upper: 20),
            count: EditDocument.maximumCutsPerAxis)
        let m = model(EditDocument(scale: 1, cuts: full, salt: 7))
        m.tool = .cut
        #expect(
            m.cutLimitNote
                == "\(EditDocument.maximumCutsPerAxis.formatted()) row cuts, the most a capture holds"
        )
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 100, y: 47), map: map), map: map)
        m.mouseDragged(Pointer(rendered: CGPoint(x: 104, y: 154), map: map), map: map, snap: true)
        #expect(m.pending == nil)
        m.mouseUp(Pointer(rendered: CGPoint(x: 104, y: 154), map: map), map: map, snap: true)
        #expect(m.document.cuts == full && !m.canUndo)
        drag(m, CGPoint(x: 60, y: 300), CGPoint(x: 200, y: 304))
        #expect(m.document.cuts.count == full.count + 1)
        #expect(m.document.cuts.last?.axis == .vertical)
    }

    @Test func optionKeepsTheDraggedEdges() {
        let m = model()
        m.tool = .cut
        drag(m, CGPoint(x: 100, y: 47), CGPoint(x: 104, y: 154), snap: false)
        #expect(m.document.cuts == [Cut(axis: .horizontal, lower: 47, upper: 154)])
    }

    @Test func aCutDraggedAcrossASeamTakesInTheRemovedBand() {
        let m = model(
            EditDocument(scale: 1, cuts: [Cut(axis: .horizontal, lower: 100, upper: 200)], salt: 7))
        m.tool = .cut
        // Rendered 60 is original 60; rendered 240 is past the 18px gap, original 322.
        drag(m, CGPoint(x: 30, y: 60), CGPoint(x: 30, y: 240))
        let bands = CutSet.normalized(m.document.cuts, axis: .horizontal, extent: 400)
        #expect(bands == [60..<322])
    }

    @Test func blurAndCropAreDraggedOut() {
        let m = model()
        m.tool = .blur
        drag(m, CGPoint(x: 10, y: 10), CGPoint(x: 70, y: 50))
        #expect(
            m.document.annotations.map(\.shape) == [
                .blur(rect: CGRect(x: 10, y: 10, width: 60, height: 40))
            ])
        m.tool = .crop
        drag(m, CGPoint(x: 63, y: 18), CGPoint(x: 300, y: 239), snap: true)
        #expect(m.document.crop == PixelRect(x: 61, y: 20, width: 239, height: 220))
    }

    @Test func theEllipseToolDrawsAnEllipseAndWithShiftACircle() {
        let m = model()
        m.tool = .ellipse
        drag(m, CGPoint(x: 20, y: 30), CGPoint(x: 140, y: 90))
        #expect(
            m.document.annotations.map(\.shape) == [
                .ellipse(rect: CGRect(x: 20, y: 30, width: 120, height: 60))
            ])
        #expect(m.selection == .annotation(1))
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 300, y: 300), map: map), map: map)
        m.mouseUp(
            Pointer(rendered: CGPoint(x: 260, y: 290), map: map), map: map, snap: false,
            square: true)
        #expect(
            m.document.annotations.last?.shape
                == .ellipse(rect: CGRect(x: 260, y: 260, width: 40, height: 40)))
        // A press on an ellipse under the ellipse tool moves it.
        drag(m, CGPoint(x: 21, y: 60), CGPoint(x: 31, y: 70))
        #expect(
            m.document.annotations[0].shape
                == .ellipse(rect: CGRect(x: 30, y: 40, width: 120, height: 60)))
    }

    @Test func aCropsHandlesMoveOnlyTheirSides() {
        let m = model(
            EditDocument(scale: 1, crop: PixelRect(x: 60, y: 40, width: 200, height: 200), salt: 7))
        m.tool = .crop
        #expect(m.grab(at: pointer(m, 262, 150), map: map(m), option: false) == .cropEdges(.right))
        #expect(
            m.grab(at: pointer(m, 58, 238), map: map(m), option: false)
                == .cropEdges([.left, .bottom]))
        // A press beside the right edge drags it without jumping it to the pointer.
        drag(m, CGPoint(x: 263, y: 150), CGPoint(x: 313, y: 10))
        #expect(m.document.crop == PixelRect(x: 60, y: 40, width: 250, height: 200))
        drag(m, CGPoint(x: 60, y: 40), CGPoint(x: 30, y: 25))
        #expect(m.document.crop == PixelRect(x: 30, y: 25, width: 280, height: 215))
        m.undo()
        #expect(m.document.crop == PixelRect(x: 60, y: 40, width: 250, height: 200))
        // A press outside the crop draws a new one.
        drag(m, CGPoint(x: 320, y: 300), CGPoint(x: 220, y: 260))
        #expect(m.document.crop == PixelRect(x: 220, y: 260, width: 100, height: 40))
    }

    @Test func aDragInsideACropMovesIt() {
        let m = model(
            EditDocument(scale: 1, crop: PixelRect(x: 60, y: 40, width: 200, height: 200), salt: 7))
        m.tool = .crop
        #expect(m.grab(at: pointer(m, 150, 150), map: map(m), option: false) == .cropBody)
        drag(m, CGPoint(x: 150, y: 150), CGPoint(x: 180, y: 120))
        #expect(m.document.crop == PixelRect(x: 90, y: 10, width: 200, height: 200))
        // It stops at the image's edge.
        drag(m, CGPoint(x: 150, y: 150), CGPoint(x: 500, y: 0))
        #expect(m.document.crop == PixelRect(x: 160, y: 0, width: 200, height: 200))
        m.undo()
        #expect(m.document.crop == PixelRect(x: 90, y: 10, width: 200, height: 200))
    }

    @Test func withoutACropADragInsideTheImageDrawsOne() {
        let m = model()
        m.tool = .crop
        #expect(m.grab(at: pointer(m, 150, 150), map: map(m), option: false) == nil)
        drag(m, CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 180))
        #expect(m.document.crop == PixelRect(x: 100, y: 100, width: 100, height: 80))
    }

    @Test func withoutACropTheHandlesSitOnTheWholeImage() {
        let m = model()
        m.tool = .crop
        #expect(m.grab(at: pointer(m, 362, 200), map: map(m), option: false) == .cropEdges(.right))
        #expect(m.itemOptions == nil)
        // Dragging the bottom edge up trims the bottom alone.
        drag(m, CGPoint(x: 180, y: 400), CGPoint(x: 180, y: 350))
        #expect(m.document.crop == PixelRect(x: 0, y: 0, width: 360, height: 350))
        // Dragging it back to the image's edge leaves no crop.
        drag(m, CGPoint(x: 180, y: 350), CGPoint(x: 180, y: 400))
        #expect(m.document.crop == nil)
    }

    @Test func aHandleDraggedNowhereChangesNothing() {
        let m = model(
            EditDocument(scale: 1, crop: PixelRect(x: 60, y: 40, width: 200, height: 200), salt: 7))
        m.tool = .crop
        drag(m, CGPoint(x: 260, y: 150), CGPoint(x: 260, y: 150))
        #expect(!m.canUndo && m.pending == nil && m.drag == nil)
    }

    @Test func selectingAndMovingAnAnnotationIsOneStep() {
        let m = model()
        m.apply { $0.annotations = [note(1, CGRect(x: 20, y: 20, width: 60, height: 40))] }
        m.tool = .select
        drag(m, CGPoint(x: 50, y: 40), CGPoint(x: 80, y: 140))
        #expect(m.selection == .annotation(1))
        #expect(
            m.document.annotations[0].shape
                == .rectangle(rect: CGRect(x: 50, y: 120, width: 60, height: 40)))
        m.undo()
        #expect(
            m.document.annotations[0].shape
                == .rectangle(rect: CGRect(x: 20, y: 20, width: 60, height: 40)))
    }

    @Test func clickingASeamSelectsItAndItsHandleAdjustsTheCut() {
        let m = model(
            EditDocument(scale: 1, cuts: [Cut(axis: .horizontal, lower: 100, upper: 200)], salt: 7))
        m.tool = .select
        // The gap is rendered 100..<118.
        drag(m, CGPoint(x: 30, y: 109), CGPoint(x: 30, y: 109))
        #expect(m.selection == .seam(.horizontal, 100..<200))
        // Clicking the selected seam's handle without moving changes nothing.
        drag(m, CGPoint(x: 30, y: 118), CGPoint(x: 30, y: 118))
        #expect(!m.canUndo && !m.isDirty)
        // Dragging the after handle up 40px reveals 40 more rows after the seam.
        drag(m, CGPoint(x: 30, y: 118), CGPoint(x: 30, y: 78))
        #expect(m.document.cuts == [Cut(axis: .horizontal, lower: 100, upper: 160)])
        #expect(m.selection == .seam(.horizontal, 100..<160))
        // With snapping, the before handle dragged down 33px lands on the gridline at 140.
        drag(m, CGPoint(x: 30, y: 100), CGPoint(x: 30, y: 133), snap: true)
        #expect(m.document.cuts == [Cut(axis: .horizontal, lower: 140, upper: 160)])
        m.undo()
        m.undo()
        #expect(m.document.cuts == [Cut(axis: .horizontal, lower: 100, upper: 200)])
    }

    @Test func theStepToolPlacesTheNextNumberAndDragsIt() {
        let m = model()
        m.tool = .step
        m.setColor(.palette(.blue))
        drag(m, CGPoint(x: 50, y: 50), CGPoint(x: 50, y: 50))
        drag(m, CGPoint(x: 150, y: 150), CGPoint(x: 170, y: 160))
        #expect(
            m.document.annotations == [
                Annotation(
                    id: 1, shape: .step(center: CGPoint(x: 50, y: 50)), color: .palette(.blue)),
                Annotation(
                    id: 2, shape: .step(center: CGPoint(x: 170, y: 160)), color: .palette(.blue)),
            ])
        #expect(m.selection == .annotation(2))
        m.undo()  // placing and dragging step 2 was one step
        #expect(m.document.annotations.count == 1)
        // Pressing on an existing step moves it rather than placing another.
        drag(m, CGPoint(x: 52, y: 50), CGPoint(x: 80, y: 50))
        #expect(m.document.annotations.map(\.shape) == [.step(center: CGPoint(x: 78, y: 50))])
    }

    @Test func stepsRememberASizeOfTheirOwn() {
        let m = model()
        m.tool = .rectangle
        drag(m, CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 80))
        m.setWidth(.thick)
        m.tool = .step
        drag(m, CGPoint(x: 200, y: 200), CGPoint(x: 200, y: 200))
        #expect(m.document.annotations.last!.width == AnnotationStyle.initial.markerWidth)
        m.setWidth(.thin)
        #expect(m.document.annotations.map(\.width) == [.thick, .thin])
        #expect(m.style.width == .thick && m.style.markerWidth == .thin)
        m.tool = .rectangle
        drag(m, CGPoint(x: 20, y: 150), CGPoint(x: 120, y: 190))
        #expect(m.document.annotations.last!.width == .thick)
    }

    @Test func theClickToolPlacesAMarkerSizedAsStepsAre() {
        let m = model()
        m.tool = .step
        drag(m, CGPoint(x: 200, y: 200), CGPoint(x: 200, y: 200))
        m.setWidth(.thick)
        m.tool = .click
        drag(m, CGPoint(x: 100, y: 100), CGPoint(x: 120, y: 110))
        #expect(m.document.annotations.last?.shape == .click(tip: CGPoint(x: 120, y: 110)))
        #expect(m.document.annotations.last?.width == .thick)
        #expect(m.selection == .annotation(2))
        m.undo()  // placing and dragging it was one step
        #expect(m.document.annotations.count == 1)
    }

    @Test func aNewBlurIsSelected() {
        let m = model()
        m.tool = .blur
        drag(m, CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 80))
        #expect(m.document.annotations.map(\.id) == [1] && m.selection == .annotation(1))
    }

    @Test func typingAddsEditsAndRemovesText() {
        let m = model()
        m.tool = .text
        m.beginTyping(at: pointer(m, 40, 60), map: map(m))
        m.updateTyping("Total")
        m.endTyping()
        #expect(
            m.document.annotations.map(\.shape) == [
                .text(origin: CGPoint(x: 40, y: 60), string: "Total", background: true)
            ])
        #expect(m.selection == .annotation(1))
        m.beginTyping(at: pointer(m, 45, 70), map: map(m))
        #expect(m.typedString == "Total")
        m.updateTyping("Grand total")
        m.endTyping()
        #expect(
            m.document.annotations.map(\.shape) == [
                .text(origin: CGPoint(x: 40, y: 60), string: "Grand total", background: true)
            ])
        m.beginTyping(at: pointer(m, 45, 70), map: map(m))
        m.updateTyping("  ")
        m.endTyping()
        #expect(m.document.annotations.isEmpty && m.selection == nil)
        m.beginTyping(at: pointer(m, 200, 200), map: map(m))
        m.endTyping()
        #expect(m.document.annotations.isEmpty)
    }

    @Test func theTypedTextShowsLiveWithoutChangingTheDocument() {
        let m = model()
        m.tool = .text
        m.beginTyping(at: pointer(m, 40, 60), map: map(m))
        m.updateTyping("Hi")
        #expect(m.document.annotations.isEmpty && !m.isDirty)
        #expect(
            m.displayDocument.annotations.map(\.shape) == [
                .text(origin: CGPoint(x: 40, y: 60), string: "Hi", background: true)
            ])
    }

    @Test func typingCommitsOnceAsOneStep() {
        let m = model()
        m.tool = .text
        m.beginTyping(at: pointer(m, 40, 60), map: map(m))
        m.updateTyping("One")
        m.endTyping()
        m.endTyping()  // a second end, as focus loss after Return sends, records nothing
        m.undo()
        #expect(m.document.annotations.isEmpty && !m.canUndo)
        m.beginTyping(at: pointer(m, 40, 60), map: map(m))
        m.updateTyping("Two")
        m.tool = .arrow  // leaving the tool commits
        #expect(
            m.document.annotations.map(\.shape) == [
                .text(origin: CGPoint(x: 40, y: 60), string: "Two", background: true)
            ])
    }

    @Test func restylingWhileTypingChangesTheTypedText() {
        let m = model()
        m.tool = .text
        m.beginTyping(at: pointer(m, 40, 60), map: map(m))
        m.updateTyping("Note")
        m.setColor(.palette(.yellow))
        m.setBackground(false)
        #expect(!m.canUndo)  // nothing recorded until the text commits
        m.endTyping()
        #expect(
            m.document.annotations == [
                Annotation(
                    id: 1,
                    shape: .text(
                        origin: CGPoint(x: 40, y: 60), string: "Note", background: false),
                    color: .palette(.yellow))
            ])
        m.undo()
        #expect(m.document.annotations.isEmpty)
    }

    @Test func deletingWhileTypingRemovesTheText() {
        let m = model()
        m.apply {
            $0.annotations.append(
                Annotation(id: 1, shape: .text(origin: CGPoint(x: 40, y: 60), string: "Old")))
        }
        m.beginTyping(at: pointer(m, 45, 70), map: map(m))
        m.updateTyping("Changed")
        m.deleteTyping()
        #expect(m.document.annotations.isEmpty && m.typing == nil && m.selection == nil)
    }

    @Test func previewThenCommitRecordsOneStepFromTheOriginal() {
        let m = model()
        let before = m.document
        var a = before
        a.annotations = [note(1, CGRect(x: 0, y: 0, width: 10, height: 10))]
        var b = before
        b.annotations = [note(1, CGRect(x: 5, y: 5, width: 10, height: 10))]
        m.preview(a)
        m.preview(b)
        #expect(!m.canUndo)
        m.commit(from: before)
        #expect(m.canUndo && m.isDirty)
        m.undo()
        #expect(m.document == before && !m.canUndo)
    }

    @Test func committingAnUnchangedDocumentRecordsNothing() {
        let m = model()
        let before = m.document
        m.preview(before)
        m.commit(from: before)
        #expect(!m.canUndo && !m.isDirty)
    }

    @Test func undoAndRedoWaitForADragToEnd() {
        let m = model()
        m.apply { $0.annotations = [note(1, CGRect(x: 20, y: 20, width: 60, height: 40))] }
        m.tool = .select
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 50, y: 40), map: map), map: map)
        m.mouseDragged(Pointer(rendered: CGPoint(x: 80, y: 60), map: map), map: map, snap: false)
        let moved = m.document
        m.undo()
        #expect(m.document == moved && m.canUndo)
        m.redo()
        #expect(m.document == moved)
        m.mouseUp(Pointer(rendered: CGPoint(x: 80, y: 60), map: map), map: map, snap: false)
        m.undo()
        #expect(
            m.document.annotations[0].shape
                == .rectangle(rect: CGRect(x: 20, y: 20, width: 60, height: 40)))
        #expect(m.canUndo)
    }

    @Test func changingToolMidDragRestoresThePreview() {
        let m = model()
        m.tool = .rectangle
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 10, y: 10), map: map), map: map)
        m.mouseDragged(Pointer(rendered: CGPoint(x: 90, y: 90), map: map), map: map, snap: false)
        #expect(m.document.annotations.count == 1)
        m.tool = .select
        #expect(m.document.annotations.isEmpty && !m.isDirty && !m.canUndo && m.drag == nil)
    }

    @Test func undoKeepsTheSelectionWhileItStillExists() {
        let m = model()
        m.apply { $0.annotations = [note(1, CGRect(x: 20, y: 20, width: 60, height: 40))] }
        m.selection = .annotation(1)
        m.setColor(.palette(.blue))
        m.undo()
        #expect(m.selection == .annotation(1))
        m.redo()
        #expect(m.selection == .annotation(1))
        m.undo()
        m.undo()
        #expect(m.document.annotations.isEmpty && m.selection == nil)

        m.apply { $0.cuts = [Cut(axis: .horizontal, lower: 100, upper: 200)] }
        m.selection = .seam(.horizontal, 100..<200)
        m.apply { $0.annotations = [note(1, CGRect(x: 0, y: 0, width: 5, height: 5))] }
        m.undo()
        #expect(m.selection == .seam(.horizontal, 100..<200))
        m.undo()
        #expect(m.selection == nil)
    }

    @Test func aMovedSeamKeepsItsSelectionAcrossAMerge() {
        let m = model(
            EditDocument(
                scale: 1,
                cuts: [
                    Cut(axis: .horizontal, lower: 100, upper: 200),
                    Cut(axis: .horizontal, lower: 100, upper: 150),
                ], salt: 7))
        m.tool = .select
        m.selection = .seam(.horizontal, 100..<200)
        // The gap is rendered 100..<118; the after handle dragged up 40 reveals 40 rows.
        drag(m, CGPoint(x: 30, y: 118), CGPoint(x: 30, y: 78))
        #expect(m.selection == .seam(.horizontal, 100..<160))
    }

    @Test func deletingMidSeamDragCancelsTheDrag() {
        let cut = Cut(axis: .horizontal, lower: 100, upper: 200)
        let m = model(EditDocument(scale: 1, cuts: [cut], salt: 7))
        m.tool = .select
        m.selection = .seam(.horizontal, 100..<200)
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 30, y: 118), map: map), map: map)
        m.mouseDragged(Pointer(rendered: CGPoint(x: 30, y: 98), map: map), map: map, snap: false)
        m.deleteSelection()
        m.mouseUp(Pointer(rendered: CGPoint(x: 30, y: 78), map: map), map: map, snap: false)
        #expect(m.document.cuts.isEmpty && m.drag == nil && m.pending == nil)
        m.undo()
        #expect(m.document.cuts == [cut] && !m.canUndo)
    }

    @Test func deletingMidMoveDragLeavesNoPhantomStep() {
        let m = model()
        m.apply { $0.annotations = [note(1, CGRect(x: 20, y: 20, width: 60, height: 40))] }
        m.tool = .select
        let map = map(m)
        m.mouseDown(Pointer(rendered: CGPoint(x: 50, y: 40), map: map), map: map)
        m.mouseDragged(Pointer(rendered: CGPoint(x: 80, y: 60), map: map), map: map, snap: false)
        m.deleteSelection()
        m.mouseUp(Pointer(rendered: CGPoint(x: 90, y: 70), map: map), map: map, snap: false)
        #expect(m.document.annotations.isEmpty)
        m.undo()
        #expect(m.document.annotations.count == 1)
        #expect(
            m.document.annotations[0].shape
                == .rectangle(rect: CGRect(x: 20, y: 20, width: 60, height: 40)))
        m.undo()  // only the setup step remains below the delete
        #expect(m.document.annotations.isEmpty && !m.canUndo)
    }

    @Test func toolsWorkOnAnAlreadyCroppedDocument() {
        let m = model(
            EditDocument(scale: 1, crop: PixelRect(x: 60, y: 40, width: 240, height: 300), salt: 7))
        m.tool = .cut
        // Rendered (30, 47..154) is original (90, 87..194).
        drag(m, CGPoint(x: 30, y: 47), CGPoint(x: 30, y: 154))
        #expect(m.document.cuts == [Cut(axis: .horizontal, lower: 87, upper: 194)])
        m.tool = .select
        m.apply { $0.annotations = [note(1, CGRect(x: 100, y: 50, width: 40, height: 20))] }
        // Rendered (60, 20) is original (120, 60), inside the rectangle.
        drag(m, CGPoint(x: 60, y: 20), CGPoint(x: 70, y: 25))
        #expect(m.selection == .annotation(1))
        #expect(
            m.document.annotations[0].shape
                == .rectangle(rect: CGRect(x: 110, y: 55, width: 40, height: 20)))
    }

    @Test func adjustingASeamUnderACropKeepsTheOffCropPartOfItsCut() {
        // The cut 20..<120 straddles the crop's top edge (40); the seam shows 40..<120.
        let m = model(
            EditDocument(
                scale: 1, cuts: [Cut(axis: .horizontal, lower: 20, upper: 120)],
                crop: PixelRect(x: 60, y: 40, width: 240, height: 300), salt: 7))
        m.tool = .select
        let seam = map(m).seams(.horizontal)[0]
        #expect(seam.band == 40..<120)
        m.selection = .seam(.horizontal, seam.band)
        // Drag the in-crop handle (the band's after edge) up 10 rendered pixels.
        let y = Double(seam.gap.upperBound)
        drag(m, CGPoint(x: 30, y: y), CGPoint(x: 30, y: y - 10))
        #expect(m.document.cuts == [Cut(axis: .horizontal, lower: 20, upper: 110)])
        #expect(m.selection == .seam(.horizontal, 40..<110))
    }

    @Test func draggingACropClippedEdgeWithinItsOverhangChangesNothing() {
        let m = model(
            EditDocument(
                scale: 1, cuts: [Cut(axis: .horizontal, lower: 20, upper: 120)],
                crop: PixelRect(x: 60, y: 40, width: 240, height: 300), salt: 7))
        m.tool = .select
        let seam = map(m).seams(.horizontal)[0]
        m.selection = .seam(.horizontal, seam.band)
        // The before edge is clipped at the crop (40); 20 rows of the cut lie above it.
        let y = Double(seam.gap.lowerBound)
        drag(m, CGPoint(x: 30, y: y), CGPoint(x: 30, y: y - 10))
        #expect(!m.canUndo && !m.isDirty)
    }

    @Test func movingAnAnnotationAcrossASeamMovesItByOriginalPixels() {
        let m = model(
            EditDocument(scale: 1, cuts: [Cut(axis: .horizontal, lower: 100, upper: 200)], salt: 7))
        m.apply { $0.annotations = [note(1, CGRect(x: 20, y: 20, width: 60, height: 40))] }
        m.tool = .select
        let map = map(m)
        let delta = map.original(CGPoint(x: 50, y: 160)).y - map.original(CGPoint(x: 50, y: 40)).y
        #expect(delta > 120)  // the seam's 100 removed rows are crossed, not just 120 rendered ones
        drag(m, CGPoint(x: 50, y: 40), CGPoint(x: 50, y: 160))
        #expect(
            m.document.annotations[0].shape
                == .rectangle(rect: CGRect(x: 20, y: 20 + Double(delta), width: 60, height: 40)))
        m.undo()
        #expect(
            m.document.annotations[0].shape
                == .rectangle(rect: CGRect(x: 20, y: 20, width: 60, height: 40)))
    }

    @Test func aCropDragWhileCroppedStartsFromTheWholeCapture() {
        let m = model(
            EditDocument(scale: 1, crop: PixelRect(x: 60, y: 40, width: 120, height: 100), salt: 7))
        m.tool = .crop
        // Under the crop tool the canvas shows the whole capture, so rendered == original.
        let whole = Renderer.renderBase(m.original, edits: m.displayDocument).map
        m.mouseDown(Pointer(rendered: CGPoint(x: 0, y: 0), map: whole), map: whole)
        m.mouseDragged(
            Pointer(rendered: CGPoint(x: 180, y: 200), map: whole), map: whole, snap: false)
        m.mouseUp(Pointer(rendered: CGPoint(x: 180, y: 200), map: whole), map: whole, snap: false)
        #expect(m.document.crop == PixelRect(x: 0, y: 0, width: 180, height: 200))
        m.undo()
        #expect(m.document.crop == PixelRect(x: 60, y: 40, width: 120, height: 100))
    }

    @Test func undoKeepsTheSelectedSeamOfACutTheCropClips() {
        let m = model(
            EditDocument(
                scale: 1, cuts: [Cut(axis: .horizontal, lower: 20, upper: 120)],
                crop: PixelRect(x: 60, y: 40, width: 240, height: 300), salt: 7))
        m.apply { $0.annotations = [note(1, CGRect(x: 100, y: 200, width: 20, height: 20))] }
        let seam = map(m).seams(.horizontal)[0]
        m.selection = .seam(.horizontal, seam.band)
        m.undo()
        #expect(m.selection == .seam(.horizontal, seam.band))
    }

    @Test func aMoveReleasedPastTheCanvasEdgeLeavesTheAnnotationReachable() {
        let m = model()
        m.apply { $0.annotations = [note(1, CGRect(x: 20, y: 20, width: 60, height: 40))] }
        m.tool = .select
        drag(m, CGPoint(x: 50, y: 40), CGPoint(x: 2000, y: 40))
        guard case .rectangle(let rect) = m.document.annotations[0].shape else {
            Issue.record("not a rectangle")
            return
        }
        #expect(rect.minX < 360)
    }

    @Test func redoIsUnavailableWhileTypingSoTheTextCantClearIt() {
        let m = model()
        m.apply { $0.annotations = [note(1, CGRect(x: 20, y: 20, width: 60, height: 40))] }
        m.undo()
        #expect(m.canRedo)
        m.tool = .text
        let map = map(m)
        m.beginTyping(at: Pointer(rendered: CGPoint(x: 200, y: 200), map: map), map: map)
        m.updateTyping("hi")
        #expect(!m.canRedo)
    }
}
