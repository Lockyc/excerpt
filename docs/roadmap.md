---
type: reference
description: excerpt's phased roadmap — the shippable slices to v1, then the post-v1 features.
links:
  - rel: part-of
    to: CLAUDE.md
---

# Roadmap

Each phase is a shippable slice with an acceptance gate. The design behind every item is [design.md](design.md).

## To v1

| Phase | Slice | Gate | Lane |
|---|---|---|---|
| 0 | **Core** — capture document, renderer, cut geometry + torn seam, coordinate map, gap detection, edits in `iTXt`, library naming and store | Golden-image tests for cuts; edits round-trip through the master PNG | Shipped |
| 1 | **Capture shell** — menu bar, default hotkeys, area (frozen) / window / fullscreen, library save, clipboard, thumbnail, settings; signed `.app` via `just bundle` | A capture lands in the library with the dated name and on the clipboard | Built — hand checks pending |
| 2 | **Editor** — annotation model + rendering in Core, canvas over Core's renderer, the eight tools, undo, save to primary + master | Cut a spreadsheet capture, reopen it from the library, adjust the cut | Built — hand checks pending |
| 3 | **Scrolling capture** — auto-scroll, stitcher, sticky regions, manual fallback, uncertain-stop | Stitcher fixtures (sticky header, long form, animated element) pass; a real long page captures cleanly | Built — hand checks pending |
| 4 | **Text + modes** — capture text (⌘⇧5), mode bar (⌘⇧6), hotkey rebinding | A selection's text pastes in reading order; a rebound hotkey holds across relaunch | Built — hand checks pending |
| 5 | **v1 release** — notarized build, `install.sh`, README curation | Fresh-machine install from the curl one-liner | Built — v1.0.0 held until the Phase 1–4 hand checks pass |

## After v1

| Item | What | Next action |
|---|---|---|
| Item bar, steps, text background | The selection's options float beside it; numbered step markers; text on a contrasting pill, previewed through the renderer while typed | Built — hand checks pending |
| Library filing | Files older than 30 days move from the library's top level into `YYYY/MM-Month/` folders, names unchanged, masters with their primaries; a setting, on by default | Built — hand checks pending |
| Path tool | `P` draws polylines and polygons by click or freehand, closed paths optionally filled, vertices editable; edit document version 5 | Built — hand checks pending |
| Series editing | Several captures in one editor with a filmstrip; step numbers carry on across them, each capture able to restart at 1; edit document version 6 | Built — hand checks pending |
| Growing canvas | Drawing or dragging an annotation past the render's edge extends the picture to hold it, the new area filled with the window-backdrop colour; edit document version 7 | Built — hand checks pending |
| Edit from glance | glance's `E` / Edit in Excerpt hands the current image, or the grid's selection, to Excerpt as a series; disabled with its reason on a non-PNG | Built — hand checks pending |
| Recording | Record an area, window or display as a GIF fitted to 10 MB (or MP4), with a control bar, shortcuts and clicks drawn in, and an editor to trim and blur ([design](design.md#recording)) | Built — hand checks pending: paste and drag into GitHub, Slack and Google Chat; a 5-minute recording; Input Monitoring first-run prompt and denied; pause and resume; a window recording with a context menu; the editor's trim, span-limited blur, toggles and GIF↔MP4 switch |
| Recent Captures panel | A floating square of the seven newest captures on ⌥4 — click copies, double-click or Open opens, drag takes the file, hover edits, Edit All for a selection, Show All in glance — replacing the Recent Captures submenu ([design](design.md#recent-captures)) | Built — hand checks pending: ⌥4 opens and closes the panel on the pointer's display; click copies and pastes; drag into Finder; hover Edit and Open, double-click opens; ⌘-click two then Edit All; Esc and outside click close; ⌥4 ignored during a capture; Show All disabled without glance; a new capture joins the top |
| Smart redaction | On-device OCR finds emails, tokens, IPs, names; one-click destructive redaction, toggleable per region before save | Design the detector set and the review UI |
| Patch, matched text and Replace | `E` conceals with the colour around it; an eyedropper samples any colour; text takes a free size, weight, font and alignment, and text started on recognised text matches it; `X` patches a recognised line and retypes it; edit document version 9 | Built — hand checks pending: a dark table, its last row patched and its "You" header replaced with "Lachlan"; the eyedropper while typing; a Replace dragged across cells; a window capture with transparent corners, patched; a click before the text is read, waiting under the busy cursor |
| Scrolling window capture | A click in scrolling mode picks a window: the window streamed alone, its title bar and toolbar once, the page, its bottom edge and corners once, on the window backdrop ([design](design.md#scrolling-capture-vertical)) | Built — hand checks pending: Chrome long page, which decides whether the scroll-bar strip is filled only where a scroll thumb is found; Safari under its toolbar; a window moved mid-capture; reopening on the window; a background app's window: Return ends it |
| Ellipse and click tools | `O` draws an ellipse outline (⇧ for a circle); `M` places a click marker, a pointer with rays around its point, sized with the steps; edit document version 10 | Built — hand checks pending: draw, ⇧-draw, move and restyle an ellipse; place, drag and resize a click without changing a box's size; both across a seam; reopen from the master |
| Crop handles and edge snapping | A crop shows corner and side handles under `K`, each moving only its sides; crop edges snap to edges in the picture (a panel border, a window frame) before uniform gaps, with a guide along each snapped side | Built — hand checks pending: crop a window capture to its frame over wallpaper; drag a corner and a side; ⌥ drags without snapping; a gridlined sheet |
| Resize handles | Every selected item resizes by its corners and sides, and a recording's blur moves and resizes ([design](design.md#editor)) | Built — hand checks pending: resize one of each kind; a thin highlight still moves from its middle; text by a corner under `T`; a box across a seam; a recording's blur |
| Per-word Replace | Replace works on a whole recognised line | Line-level Replace proving too coarse in use |
| Playing video in a scrolling capture | A video tile that scrolls with the page while its picture changes (an autoplaying Facebook feed) is left out of a step's evidence and kept from one frame, so the capture carries on instead of halting as an animation wider than a quarter of the scrolled span | Stitcher fixtures from real feed frames with an autoplaying video, proving the looser match makes no false joins on the existing fixtures |
| Horizontal scrolling capture | The stitcher along the x axis, for wide sheets | Generalise the stitcher's axis once vertical is proven |
| Panes on one background | Capture Text reads side-by-side panes that share a background (a card grid, two terminals) row by row, interleaving them; layout alone can't tell them from a table, whose rows line up the same way | Find a signal beyond the text's geometry, such as the capture's window and pane frames |
| Multi-core PNG encoding | ImageIO encodes a PNG on one core: about 2s for a stitch at `Stitcher.defaultMaximumHeight` (3000 px wide) before its thumbnail shows, and a quarter of a second for a full Retina screen | Spike row-band deflate across cores (zlib's sync flush lets the bands join into one IDAT stream) against `PNGCodec.encode` |

## Sequencing

<!-- Priority order across the After-v1 items: set by the owner. -->
