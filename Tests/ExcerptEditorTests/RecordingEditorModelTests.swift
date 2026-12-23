import CoreGraphics
import ExcerptCore
import ExcerptTestSupport
import PropertyBased
import Testing

@testable import ExcerptEditor
@testable import ExcerptRecording

@Suite struct RecordingEditorModelTests {
    let tolerance = RecordingExporter.frameTolerance

    /// A clip of `duration` seconds with a frame stamped on each whole second unless
    /// `frameTimes` says otherwise.
    func model(
        duration: Double = 10, shortcutsLogged: Bool = true, frameTimes: [Double]? = nil
    ) -> RecordingEditorModel {
        var model = RecordingEditorModel(
            duration: duration, pixelSize: CGSize(width: 400, height: 300),
            log: RecordingEventLog(
                version: RecordingEventLog.version, scale: 2, shortcutsLogged: shortcutsLogged,
                events: []),
            edits: nil, defaultFormat: .gif)
        model.setFrameTimes(frameTimes ?? (0..<Int(duration)).map(Double.init))
        return model
    }

    /// The frame the exporter renders at `t`, for non-empty `times`.
    func exportedFrame(at t: Double, in times: [Double]) -> Int {
        RecordingExporter.frameIndex(at: t, in: times)!
    }

    /// Generated stamps that rise strictly, then a tail to the clip's end, in seconds. Uneven:
    /// gaps from a tenth of a millisecond to seconds (a still screen sends no frames). On the
    /// grid: whole thirtieths of a second apart, each stamp up to 0.8 ms either side of its
    /// thirtieth, where the export's samples fall, so stamps sit at and around the tolerance.
    static let stamps = zip(
        Gen.bool, Gen.int(in: 0...5_000), Gen.int(in: 1...40_000).array(of: 0...24),
        Gen.int(in: 1...20_000)
    ).map { grid, first, gaps, tail in
        let times: [Double]
        if grid {
            var thirtieth = first % 90
            times = ([first] + gaps).enumerated().map { index, value in
                if index > 0 { thirtieth += value % 90 + 1 }
                return max(0, Double(thirtieth) / 30 + Double(value % 17 - 8) / 10_000)
            }
        } else {
            times = gaps.reduce(into: [Double(first) / 10_000]) {
                $0.append($0.last! + Double($1) / 10_000)
            }
        }
        return (times: times, duration: times.last! + Double(tail) / 10_000)
    }

    /// Whatever the stamps, trim and playhead, a span started or ended at the playhead covers
    /// every export sample of the frame shown there, at every rate the export renders, and the
    /// preview decodes that frame: no sample of it renders unblurred in the primary.
    @Test func aSpanSetAtThePlayheadCoversEveryExportSampleOfItsFrame() async {
        await propertyCheck(
            count: propertyRuns(gate: 300),
            input: Self.stamps, Gen.int(in: 0...1000), Gen.int(in: 0...1000), Gen.bool,
            zip(Gen.int(in: 0...1000), Gen.int(in: 0...1)).array(of: 1...3)
        ) { clip, trimA, trimB, snapTrim, steps in
            let (times, duration) = clip
            var model = model(duration: duration, frameTimes: times)
            // A trim on whole thirtieths keeps the export's samples on the stamps' grid.
            let ends = [trimA, trimB].sorted().map {
                let end = duration * Double($0) / 1000
                return snapTrim ? min(duration, (end * 30).rounded(.down) / 30) : end
            }
            model.setTrim(ends[0]...ends[1])
            model.addBlur(CGRect(x: 0, y: 0, width: 50, height: 50))
            for (at, step) in steps {
                model.playhead = duration * Double(at) / 1000
                if step == 0 { model.startSpan(ofBlur: 0) } else { model.endSpan(ofBlur: 0) }
                let input =
                    "stamps \(times), duration \(duration), trim \(model.edits.trim), "
                    + "playhead \(model.playhead), \(step == 0 ? "start" : "end")"
                guard let span = model.edits.blurs[0].span,
                    let shown = RecordingExporter.frameIndex(at: model.playhead, in: times)
                else {
                    Issue.record("no span: \(input)")
                    return
                }
                #expect(model.shownFrameIndex == shown, "\(input)")
                #expect(
                    RecordingExporter.frameIndex(at: model.previewFrameTime, in: times) == shown,
                    "\(input)")
                #expect(
                    decodedFrame(at: model.previewFrameTime, in: times) == shown, "\(input)")
                for fps in RecordingExporter.gifRates + [RecordingExporter.mp4Rate] {
                    for sample in RecordingExporter.samples(over: model.edits.trim, fps: fps)
                    where exportedFrame(at: sample.time, in: times) == shown {
                        #expect(
                            span.contains(sample.time), "\(sample.time) s at \(fps) fps: \(input)")
                    }
                }
            }
        }
    }

    @Test func aSpanSetAtThePlayheadCoversEverySampleOfItsFrame() throws {
        // A still screen sends no frames, so stamps are uneven.
        let times = [0, 0.4, 0.43, 2.0, 2.1, 3.7]
        for playhead in [0.0, 0.05, 0.41, 0.45, 1.99, 2.05, 3.8, 4.0] {
            var model = model(duration: 4, frameTimes: times)
            model.addBlur(CGRect(x: 0, y: 0, width: 50, height: 50))
            model.playhead = playhead
            model.startSpan(ofBlur: 0)
            model.endSpan(ofBlur: 0)
            let span = try #require(model.edits.blurs[0].span)
            #expect(span.lowerBound < span.upperBound)
            let shown = exportedFrame(at: model.playhead, in: times)
            for fps in [10, 15, 30] {
                for sample in RecordingExporter.samples(over: 0...4, fps: fps)
                where exportedFrame(at: sample.time, in: times) == shown {
                    #expect(span.contains(sample.time), "\(sample.time) s at \(playhead) s")
                }
            }
        }
    }

    /// The frame the preview decodes at its time: what a zero-tolerance decoder shows there.
    func decodedFrame(at t: Double, in times: [Double]) -> Int {
        times.lastIndex { $0 <= t } ?? 0
    }

    @Test func thePreviewShowsTheFrameSpansAreSetFrom() {
        let times = [0, 0.4, 0.43, 2.0, 2.1, 3.7]
        // Just either side of each stamp, inside and outside the tolerance, and mid-frame.
        let offsets = [-0.0009, -0.0006, -0.0004, -0.0001, 0, 0.0001, 0.0009, 0.01]
        for stamp in times {
            for offset in offsets where stamp + offset >= 0 && stamp + offset <= 4 {
                var model = model(duration: 4, frameTimes: times)
                model.playhead = stamp + offset
                let k = exportedFrame(at: model.playhead, in: times)
                #expect(model.shownFrameIndex == k)
                #expect(
                    decodedFrame(at: model.previewFrameTime, in: times) == k,
                    "playhead \(model.playhead) s")
                // Far enough from the next stamp that rounding to the decoder's clock can't
                // cross it.
                let next = k + 1 < times.count ? times[k + 1] : 4
                #expect(model.previewFrameTime > times[k] + 0.001)
                #expect(model.previewFrameTime < next - 0.001)
            }
        }
    }

    @Test func aSpanStartedAtTheTrimEndStillCoversAFrame() throws {
        var model = model()
        model.setTrim(2...5)
        model.addBlur(CGRect(x: 0, y: 0, width: 50, height: 50))
        model.playhead = 5
        model.startSpan(ofBlur: 0)
        let span = try #require(model.edits.blurs[0].span)
        #expect(span.lowerBound < span.upperBound)
        #expect(span.contains(5))

        var last = self.model()
        last.addBlur(CGRect(x: 0, y: 0, width: 50, height: 50))
        last.playhead = 10
        last.startSpan(ofBlur: 0)
        let lastSpan = try #require(last.edits.blurs[0].span)
        #expect(lastSpan.lowerBound <= 9 - tolerance && lastSpan.lowerBound > 9 - 2 * tolerance)
        #expect(lastSpan.upperBound == 10)
    }

    /// A span's open end runs to the clip's edge, not the trim's, so widening the trim later
    /// never exposes what the blur was hiding.
    @Test func aSpanSetInsideATrimKeepsCoveringWhenTheTrimWidens() throws {
        var ended = model()
        ended.setTrim(2...8)
        ended.addBlur(CGRect(x: 0, y: 0, width: 50, height: 50))
        ended.playhead = 5
        ended.endSpan(ofBlur: 0)
        ended.setTrim(0...10)
        for sample in RecordingExporter.samples(over: 0...10, fps: 30) where sample.time < 2 {
            #expect(!ended.edits.blurRects(at: sample.time).isEmpty, "\(sample.time) s")
        }

        var started = model()
        started.setTrim(2...8)
        started.addBlur(CGRect(x: 0, y: 0, width: 50, height: 50))
        started.playhead = 5
        started.startSpan(ofBlur: 0)
        started.setTrim(0...10)
        for sample in RecordingExporter.samples(over: 0...10, fps: 30) where sample.time > 8 {
            #expect(!started.edits.blurRects(at: sample.time).isEmpty, "\(sample.time) s")
        }
    }

    @Test func spansWaitForTheFrameTimes() {
        var model = RecordingEditorModel(
            duration: 10, pixelSize: CGSize(width: 400, height: 300),
            log: RecordingEventLog(
                version: RecordingEventLog.version, scale: 2, shortcutsLogged: true, events: []),
            edits: nil, defaultFormat: .gif)
        model.addBlur(CGRect(x: 0, y: 0, width: 50, height: 50))
        model.playhead = 4
        model.startSpan(ofBlur: 0)
        #expect(model.edits.blurs[0].span == nil)
        let reading = "Reading the recording's frames…"
        #expect(model.itemOptions?.first == .spanStart(unavailable: reading))
        model.setFrameTimes(nil)
        #expect(
            model.itemOptions?.first
                == .spanStart(unavailable: "The recording's frames couldn't be read"))
    }

    @Test func trimClampsAndKeepsAMinimum() {
        var model = model()
        model.setTrim(-3...14)
        #expect(model.edits.trim == 0...10)
        model.setTrim(4...4.02)
        #expect(model.edits.trim.lowerBound == 4)
        #expect(model.edits.trim.upperBound == 4 + RecordingEditorModel.minimumTrim)
        // The end that moved gives way when the start is dragged onto it.
        model.setTrim(2...6)
        model.setTrim(5.98...6)
        #expect(model.edits.trim.upperBound == 6)
        #expect(model.edits.trim.lowerBound == 6 - RecordingEditorModel.minimumTrim)
        model.setTrim(9.99...12)
        #expect(model.edits.trim == (10 - RecordingEditorModel.minimumTrim)...10)
    }

    @Test func playheadStaysInsideTheTrim() {
        var model = model()
        model.playhead = 8
        model.setTrim(2...5)
        #expect(model.playhead == 5)
        model.playhead = 1
        #expect(model.playhead == 2)
        model.playhead = 3.5
        #expect(model.playhead == 3.5)
        model.undo()
        #expect(model.edits.trim == 0...10)
        #expect(model.playhead == 3.5)
    }

    @Test func blurSpanAndUndo() throws {
        var model = model()
        model.addBlur(CGRect(x: 350, y: 10, width: 100, height: 40))
        #expect(
            model.edits.blurs == [RecordingBlur(rect: CGRect(x: 350, y: 10, width: 50, height: 40))]
        )
        #expect(model.selection == 0)
        // Frames are stamped on whole seconds: a span set at the playhead covers its frame.
        model.playhead = 2.5
        model.endSpan(ofBlur: 0)
        let first = try #require(model.edits.blurs[0].span)
        #expect(first.lowerBound == 0)
        #expect(first.upperBound >= 3 - tolerance && first.upperBound < 3 - tolerance / 2)
        model.playhead = 1.5
        model.startSpan(ofBlur: 0)
        let second = try #require(model.edits.blurs[0].span)
        #expect(second.lowerBound <= 1 - tolerance && second.lowerBound > 1 - 2 * tolerance)
        #expect(second.upperBound == first.upperBound)
        #expect(model.edits.blurRects(at: 5).isEmpty)
        model.playhead = 6.5
        model.endSpan(ofBlur: 0)
        let ended = try #require(model.edits.blurs[0].span)
        #expect(ended.lowerBound == second.lowerBound)
        #expect(ended.upperBound >= 7 - tolerance && ended.upperBound < 7 - tolerance / 2)
        model.playhead = 7.5
        model.startSpan(ofBlur: 0)
        let started = try #require(model.edits.blurs[0].span)
        #expect(started.lowerBound <= 7 - tolerance && started.lowerBound > 7 - 2 * tolerance)
        #expect(started.upperBound == 10)
        model.setWholeClip(ofBlur: 0)
        #expect(model.edits.blurs[0].span == nil)
        model.undo()
        #expect(model.edits.blurs[0].span == started)
        model.undo()
        model.undo()
        model.undo()
        model.undo()
        #expect(
            model.edits.blurs == [RecordingBlur(rect: CGRect(x: 350, y: 10, width: 50, height: 40))]
        )
        model.undo()
        #expect(model.edits.blurs.isEmpty)
        #expect(model.selection == nil)
        model.redo()
        #expect(model.edits.blurs.count == 1)
        model.removeBlur(0)
        #expect(model.edits.blurs.isEmpty)
        #expect(model.selection == nil)
    }

    @Test func aBlurOutsideTheFrameIsNotAdded() {
        var model = model()
        model.addBlur(CGRect(x: 500, y: 10, width: 20, height: 20))
        #expect(model.edits.blurs.isEmpty)
        #expect(!model.canUndo)
    }

    @Test func shortcutsToggleDisabledWhenNotLogged() {
        #expect(model().shortcutsUnavailableReason == nil)
        #expect(
            model(shortcutsLogged: false).shortcutsUnavailableReason
                == "Input Monitoring was off for this recording")
    }

    @Test func freshModelHasNoUnsavedChanges() {
        var model = model()
        #expect(!model.hasUnsavedChanges)
        model.setShowsClicks(false)
        model.setFormat(.mp4)
        #expect(model.hasUnsavedChanges)
        model.markSaved()
        #expect(!model.hasUnsavedChanges)
        model.setShowsShortcuts(false)
        model.undo()
        #expect(!model.hasUnsavedChanges)
    }

    @Test func aContinuedTrimDragIsOneUndoStep() {
        var model = model()
        model.setTrim(1...10)
        model.setTrim(2...10, continuing: true)
        model.setTrim(3...10, continuing: true)
        model.undo()
        #expect(model.edits.trim == 0...10)
        #expect(!model.canUndo)
    }

    @Test func aSelectedBlurOffersItsSpan() {
        var model = model()
        #expect(model.itemOptions == nil)
        model.addBlur(CGRect(x: 0, y: 0, width: 50, height: 50))
        #expect(
            model.itemOptions == [
                .spanStart(unavailable: nil), .spanEnd(unavailable: nil),
                .wholeClip(enabled: false), .delete,
            ])
        model.playhead = 1.5
        model.startSpan(ofBlur: 0)
        #expect(model.itemOptions?.contains(.wholeClip(enabled: true)) == true)
    }
}

@MainActor @Suite struct RecordingFrameViewTests {
    @Test func blurRectsMapBetweenTheViewAndMasterPixels() {
        let view = RecordingFrameView(pixelSize: CGSize(width: 800, height: 600))
        // A 400 × 300 area inside the gutter: half a point per master pixel, top-left origin.
        view.frame = CGRect(x: 0, y: 0, width: 424, height: 324)
        let pixels = CGRect(x: 100, y: 50, width: 200, height: 100)
        #expect(view.viewRect(pixels) == CGRect(x: 62, y: 37, width: 100, height: 50))
        #expect(view.pixelRect(view.viewRect(pixels)) == pixels)
    }

    /// A selected blur in a 400 × 300 view of an 800 × 600 recording, at half a point a pixel.
    func view(_ rect: CGRect) -> RecordingFrameView {
        let view = RecordingFrameView(pixelSize: CGSize(width: 800, height: 600))
        view.frame = CGRect(x: 0, y: 0, width: 424, height: 324)
        view.blurs = [RecordingBlur(rect: rect)]
        view.selection = 0
        return view
    }

    @Test func aBlurResizesByItsCornerAndMovesFromInside() {
        let rect = CGRect(x: 100, y: 50, width: 200, height: 100)
        let view = view(rect)
        var reshaped: [CGRect] = []
        view.onReshape = { reshaped.append($1) }
        func drag(_ from: CGPoint, _ dx: Double, _ dy: Double) {
            let to = CGPoint(x: from.x + dx, y: from.y + dy)
            view.press(at: from)
            view.drag(to: to)
            view.release(at: to)
        }
        let shown = view.viewRect(rect)
        drag(CGPoint(x: shown.maxX, y: shown.maxY), 20, 10)
        drag(CGPoint(x: shown.midX, y: shown.midY), 20, 10)
        drag(CGPoint(x: shown.midX, y: shown.midY), -900, -900)
        drag(CGPoint(x: shown.maxX, y: shown.midY), 900, 0)
        drag(CGPoint(x: shown.midX, y: shown.midY), 0, 0)
        #expect(
            reshaped == [
                CGRect(x: 100, y: 50, width: 240, height: 120),
                CGRect(x: 140, y: 70, width: 200, height: 100),
                CGRect(x: 0, y: 0, width: 200, height: 100),
                CGRect(x: 100, y: 50, width: 700, height: 100),
            ])
    }

    @Test func reshapingABlurIsOneStepAndKeepsItsSpan() {
        var model = RecordingEditorModelTests().model()
        model.addBlur(CGRect(x: 10, y: 10, width: 50, height: 50))
        model.playhead = 2
        model.startSpan(ofBlur: 0)
        let before = model.edits
        model.setRect(CGRect(x: 350, y: 10, width: 100, height: 50), ofBlur: 0)
        #expect(model.edits.blurs[0].rect == CGRect(x: 350, y: 10, width: 50, height: 50))
        #expect(model.edits.blurs[0].span == before.blurs[0].span)
        model.undo()
        #expect(model.edits == before)
    }
}
