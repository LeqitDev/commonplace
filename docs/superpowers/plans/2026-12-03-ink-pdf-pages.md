# Ink lab: PDF pages, images and insert space (implementation plan)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development
> (recommended) or superpowers:executing-plans to implement this plan task by task. Steps use
> checkbox (`- [ ]`) syntax for tracking.

**Goal:** the ink lab can place PDFs (as a grid or freely) and images under the ink. Ink belongs to
the page it is on (or is written beside) and moves with it. An insert-space tool makes room,
including inside a grid. The web viewer shows the same arrangement.

**Architecture:**

- **Model (CommonplaceKit, tested with `swift test`):**
  - the grid layout maths;
  - which page a stroke belongs to;
  - every editing operation on items and strokes, with undo.
- **Lab (`ios/App/Lab`):**
  - pages and images as GPU textures, drawn in the existing Metal frame between the paper and the
    ink;
  - the tools, selection and menus for them;
  - saving through `LabSync`.
- **Web:** only the TS types change. It already draws items by their saved `x, y, w, h`.

**Tech stack:**

- Swift 6 (Swift Testing); UIKit, Metal, CoreGraphics (`CGPDFDocument`) and ImageIO in the app.
- TypeScript types in `src/lib/ink.ts`.

**Spec:** `docs/superpowers/specs/2026-12-03-ink-pdf-pages-design.md` (read it first; this plan
argues from it).

## Global constraints

**Where code goes:**

- CommonplaceKit stays Foundation-only. No UIKit, CoreGraphics or Metal in `ios/CommonplaceKit`.
- New files in `ios/App/` need no project edit: the folder is synchronized.

**Format:**

- New fields are optional, and old notes must still decode.
- Old `column` / `row` / `spread` layouts still read: `column` acts as a grid with 1 column, `row`
  as a grid with 1 row, and `spread` keeps its old layout until it is changed.

**Items:**

- Items are drawn below all ink, in array order.
- Pages and images never rotate.

**Undo:**

- Every user action is one undo step. At most 100 steps are kept (`InkDocument.undoLimit`).
- A step snapshots strokes _and_ items.

**Speed and sharpness:**

- No frame over 8 ms while panning and zooming 20 pages.
- A page is never blank: its base texture shows until a sharper one is ready.
- The sharp texture is rendered about 150 ms after the zoom stops.
- The texture memory budget is 256 MB.
- The base texture is at most 2048 px on its long side.

**Defaults:**

- A placed PDF is a grid with 1 column, gutter 24, scale 1 and "notes beside move along" on.

**Checks** (the verification commands, listed once):

- `ios/CommonplaceKit/test.sh`
- `ios/typecheck.sh`
- `ios/build.sh`
- `nix develop -c bun run check`
- `nix develop -c bun test`
- `nix develop -c bunx prettier --check <changed files>`

**Docs:** every format change gets an entry in `MIGRATIONS.md`, `docs/native_swift.md` §1 and §4a,
and the ink pointer in `CLAUDE.md` (Task 9 writes the prose; Task 1 the format entry).

**Commits:** each task ends with a commit on the branch `ipad-ink-engine`. Commit messages end
with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review focus

The cases most likely to bite, each pinned by a test in the task named:

1. **A stroke crossing a page edge:** it belongs to the page holding ≥ 50 % of its points, and to
   no page when no page holds that much. Pinned in Task 3:
   `strokeAcrossThePageEdgeGoesWhereMostOfItIs`.
2. **Undo after a grid change** must restore both the pages and their ink exactly. Pinned in
   Task 4: `undoRestoresPagesAndTheirInk`.
3. **Notes beside a slide, then reorder:**
   - with `beside` on, the note follows the slide;
   - with it off, the note stays put;
   - ink lying on another item is never taken by a band.

   Pinned in Task 4: `notesBesideFollowAReorderOnlyWithBesideOn`.

4. **Pulling space up** stops at the first thing below the line, and a page's space never drops
   below 0. Pinned in Task 5: `pullingUpStopsAtContentAndAtZeroSpace`.
5. **Opening an old note** whose PDF items have a `column` layout and no `slot`: it reads, and the
   pages stay where they were saved until the layout is changed. Pinned in Task 1:
   `oldColumnLayoutStillReads`.

---

### Task 1: Format: grid layout fields, page extras, stroke owner

**Files:**

- Modify:
  - `ios/CommonplaceKit/Sources/CommonplaceKit/Models.swift`: `PdfLayout` (line 73), `PdfPlacement`
    (line 85), `InkStroke` (line 176);
  - `ios/CommonplaceKit/Sources/CommonplaceKit/InkCoding.swift`: `encode`, `decode`;
  - `src/lib/ink.ts`: the `pdf` item shape and `InkStroke`;
  - `MIGRATIONS.md` (new entry on top);
  - `docs/native_swift.md` §1 (the format block).
- Test: `ios/CommonplaceKit/Tests/CommonplaceKitTests/CommonplaceKitTests.swift`.

**Interfaces:**

Produces in Swift:

- `PdfLayout.Kind` gains the cases `.grid` and `.free`.
- `PdfLayout` gains:
  - `cols: Int?` and `rows: Int?` (grid: exactly one is set);
  - `beside: Bool?` (nil = on);
  - `var besideOn: Bool { beside ?? true }`.
- `static func grid(cols: Int = 1) -> PdfLayout` = `.grid`, `cols` 1, `gap` 24, `scale` 1,
  `coverAlone` false, `beside` nil.
- `PdfPlacement` gains `slot: Int?`, `alone: Bool?` and `space: Double?`, plus
  `var order: Int { slot ?? page }`.
- `InkStroke` gains `on: String?`, with an init parameter `on: String? = nil` at the end.
- `InkCoding.decode` returns `(samples, t, color, pen, z, on: String?)`.

Produces in TS (`src/lib/ink.ts`):

- `export type InkPdfLayout = PdfLayout | { layout: 'grid' | 'free'; cols?: number; rows?: number; gap: number; scale: number; coverAlone?: boolean; beside?: boolean }`.
- The `pdf` item's `layout` becomes `InkPdfLayout`, plus `slot?: number`, `alone?: boolean` and
  `space?: number`.
- `InkStroke.on?: string`.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func gridLayoutAndPageExtrasRoundTrip() throws {
	var layout = PdfLayout.grid(cols: 2)
	layout.beside = false
	let item = InkItem(id: "p1", x: 0, y: 0, w: 100, h: 140, content: .pdf(fileId: "f", pdf: PdfPlacement(
		gid: "g", page: 3, w: 100, h: 140, layout: layout, slot: 0, alone: true, space: 80)))
	let back = try JSONDecoder().decode(InkItem.self, from: JSONEncoder().encode(item))
	#expect(back == item)
	guard case .pdf(_, let p) = back.content else { Issue.record("no pdf"); return }
	#expect(p.order == 0 && p.layout.besideOn == false && p.layout.cols == 2)
}

@Test func oldColumnLayoutStillReads() throws {
	let json = #"{"id":"a","x":5,"y":6,"w":50,"h":70,"kind":"pdf","fileId":"f","pdf":{"gid":"g","page":2,"w":100,"h":140,"layout":{"layout":"column","coverAlone":true,"gap":24,"scale":0.5}}}"#
	let item = try JSONDecoder().decode(InkItem.self, from: Data(json.utf8))
	guard case .pdf(_, let p) = item.content else { Issue.record("no pdf"); return }
	#expect(p.layout.layout == .column && p.slot == nil && p.order == 2 && p.layout.besideOn)
	#expect(item.x == 5 && item.y == 6)
	// optional fields that are nil are not written
	let out = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
	#expect(!out.contains("slot") && !out.contains("beside") && !out.contains("cols"))
}

@Test func strokeOwnerRoundTripsAndChangesTheId() {
	let st = DocStroke(id: 1, samples: row(5, at: .zero), t: .identity, color: [0, 0, 0, 1], z: 3, on: "p1")
	let a = InkCoding.encode(st, pen: plainPen())
	var free = st
	free.on = nil
	#expect(a.on == "p1" && InkCoding.decode(a)?.on == "p1")
	#expect(InkCoding.encode(free, pen: plainPen()).id != a.id)
}
```

(`DocStroke.on` comes with Task 3. Until then, add the field here: `public var on: String? = nil`
after `z` in `InkDocument.swift:91`.)

- [ ] **Step 2: Run** `ios/CommonplaceKit/test.sh`. Expected: these three tests don't compile.
- [ ] **Step 3: Implement the Swift fields.**
  - Every new field is optional, so the synthesized coding skips it when nil.
  - `InkCoding.encode` writes `on: st.on` and mixes `on`'s UTF-8 bytes into the id hash after the
    colour.
  - `decode` returns `s.on`.
  - Update the two callers of `decode`: `LabSync.open` and the test helper in
    `drawingOrderSurvivesEditsAndSaving`.
- [ ] **Step 4: Run** `ios/CommonplaceKit/test.sh` and `ios/typecheck.sh`. Expected: all tests
      pass, including `pdfLayoutMatchesTheWeb` and `noteFixtureDecodesAndRoundTrips`, both unchanged;
      the app type-checks.
- [ ] **Step 5: TS types** in `src/lib/ink.ts`, as listed under Produces. Then
      `nix develop -c bun run check`. Expected: 0 errors.
- [ ] **Step 6: Docs.**
  - `MIGRATIONS.md`: a 2026-12-03 entry, "ink: grid/free PDF layouts, page `slot`/`alone`/`space`,
    stroke `on`". Old data works as is; no steps needed.
  - `docs/native_swift.md` §1: the same fields in the format block.
- [ ] **Step 7: Commit** with the message "Ink format: grid/free PDF layouts, page extras, stroke
      owner".

---

### Task 2: Grid layout maths

**Files:**

- Create: `ios/CommonplaceKit/Sources/CommonplaceKit/PdfGrid.swift`.
- Test: `CommonplaceKitTests.swift`.

**Interfaces:**

- Produces:
  - `public struct GridPage: Equatable, Sendable { public var w, h: Double; public var alone: Bool; public var space: Double }`
    (natural size; in slot order);
  - `extension PdfLayout { public func gridRects(_ pages: [GridPage]) -> [PageRect] }`, with rects
    relative to (0, 0) and in the same order as `pages`;
  - `public func gridCells(_ pages: [GridPage]) -> [GridCell]` with
    `public struct GridCell: Equatable, Sendable { public var line: Int; public var cell: PageRect; public var band: PageRect }`:
    - `line` is the row index (cols) or column index (rows);
    - `cell` is the page's cell plus the gutter and the row's extra space after it;
    - `band` is the whole row's extent across the flow, for "beside" and for insert space.
- **Old layouts:** for `.column`, `.row` and `.spread`, `gridRects` delegates to the existing
  `rects(_:)`.

**Rules the tests pin:**

- **With `cols = n`:**
  - Pages fill row by row. A page with `alone` starts a new row and the next page starts another,
    and it sits in column 0.
  - Every column is as wide as the widest scaled page, and pages are centred horizontally in it.
  - A row is as tall as its tallest page, and pages are top-aligned.
  - Between rows: `gap` plus the row's extra space, which is the largest `space` among its pages,
    times `scale`.
- **With `rows = n`:** the same, transposed.

- [ ] **Step 1: Write the failing tests**

```swift
private func pages(_ n: Int, w: Double = 100, h: Double = 140) -> [GridPage] {
	(0..<n).map { _ in GridPage(w: w, h: h, alone: false, space: 0) }
}

@Test func oneColumnGridStacksPagesWithGutterAndSpace() {
	var ps = pages(3)
	ps[0].space = 50
	let r = PdfLayout.grid().gridRects(ps)
	#expect(r.map(\.y) == [0, 140 + 24 + 50, 2 * 140 + 2 * 24 + 50])
	#expect(r.allSatisfy { $0.x == 0 && $0.width == 100 })
}

@Test func ownRowBreaksTheFillAndNeighboursMoveOn() {
	var ps = pages(5)
	ps[2].alone = true  // the user's "C": page 3 alone, the rest one place on
	let r = PdfLayout.grid(cols: 2).gridRects(ps)
	#expect(r.map(\.x) == [0, 124, 0, 0, 124])
	#expect(r.map(\.y) == [0, 0, 164, 328, 328])
}

@Test func columnsCentreNarrowPagesAndScaleApplies() {
	var l = PdfLayout.grid(cols: 2)
	l.scale = 0.5
	let r = l.gridRects([GridPage(w: 200, h: 100, alone: false, space: 0), GridPage(w: 100, h: 100, alone: false, space: 20)])
	#expect(r[0] == PageRect(x: 0, y: 0, width: 100, height: 50))
	#expect(r[1] == PageRect(x: 112 + 25, y: 0, width: 50, height: 50))
	let c = l.gridCells([GridPage(w: 200, h: 100, alone: false, space: 0), GridPage(w: 100, h: 100, alone: false, space: 20)])
	#expect(c[1].cell.height == 50 + 12 + 10)  // page + gutter + space, all scaled
}

@Test func rowsGridIsTheTranspose() {
	var l = PdfLayout.grid()
	l.cols = nil
	l.rows = 1
	let r = l.gridRects(pages(3))
	#expect(r.map(\.x) == [0, 124, 248] && r.allSatisfy { $0.y == 0 })
}
```

- [ ] **Step 2: Run** `ios/CommonplaceKit/test.sh`. Expected: compile errors (`GridPage` is
      undefined).
- [ ] **Step 3: Implement `gridRects` and `gridCells`** in `PdfGrid.swift`. Do one pass that
      assigns (line, index) per page, honouring `alone`, then size the lines. Implement rows by
      swapping x/y and w/h on the way in and out.
- [ ] **Step 4: Run** `ios/CommonplaceKit/test.sh`. Expected: all pass.
- [ ] **Step 5: Commit** with the message "Ink: grid layout for PDF pages".

---

### Task 3: Items in the document, undo of both, and which page a stroke belongs to

**Files:**

- Modify: `ios/CommonplaceKit/Sources/CommonplaceKit/InkDocument.swift`.
- Test: `CommonplaceKitTests.swift`.

**Interfaces:**

- Consumes:
  - Task 1: `DocStroke.on`, `PdfPlacement.order`, `PdfLayout.besideOn`;
  - Task 2: `gridCells`.
- Produces on `InkDocument`:
  - `public private(set) var items: [InkItem] = []` (a change bumps `version`);
  - the history now holds `private struct Snapshot { var strokes: [DocStroke]; var items: [InkItem] }`.
    Fix the type of `undoStack`, `redoStack` and `gestureStart` to match; `change`, `undo`,
    `redo`, `beginGesture` and `endGesture` save and restore both;
  - `public func load(_ list: [(samples: [InkSample], t: Affine, color: [Float], z: Int?, on: String?)], items: [InkItem] = [])`,
    replacing the current `load`. Update the callers: `InkView.open` (its parameter type gains
    `on`), `LabSync.open` (passes `d.on`) and the tests;
  - `public func owner(of points: [SIMD2<Float>], except: Set<String> = []) -> String?`;
  - `public func pages(_ gid: String) -> [InkItem]`, the group's items in `order`;
  - `public func rect(_ item: InkItem) -> InkBox`, its `x, y, w, h` as a box.
- **Who sets `on`:**
  - `add(_:color:t:)` and `add(all:)` set `on = owner(of: shape points)`;
  - `duplicate` sets it on the copies;
  - `transform` sets it on the moved strokes. (Task 4 changes `transform`; keep the call.)
  - `eraseCut` pieces keep their stroke's `on`.

**Owner rule** (spec "Page region"):

1. **Items first:** among items whose rect holds ≥ 50 % of the points, the last in array order
   wins (it lies on top).
2. **Otherwise the grid regions** of every grid PDF, the PDF placed last first:
   - its page's cell;
   - the whole row width for an `alone` page;
   - with `besideOn`, the row's band, unlimited on both sides. Left of the grid it belongs to the
     row's first page, right of it to the row's last page.

   A region needs ≥ 50 % of the points.

3. Otherwise nil.

Free PDFs and images only have step 1.

- [ ] **Step 1: Write the failing tests.** Use a helper that places a one-column grid of three
      100×140 pages at (0, 0) through `load(_:items:)`, building the items by hand with `slot`s and
      positions from `gridRects`.

```swift
@Test func strokeAcrossThePageEdgeGoesWhereMostOfItIs() {
	let doc = gridDoc()  // pages p0 p1 p2 at y 0, 164, 328
	let mostlyOn = doc.add(row(10, at: SIMD2(80, 50)), color: [0, 0, 0, 1])  // x 80…107: 7 of 10 on p0
	let mostlyOff = doc.add(row(10, at: SIMD2(95, 50)), color: [0, 0, 0, 1])  // 2 of 10 on p0: beside → p0's band
	#expect(doc.strokes.first { $0.id == mostlyOn }?.on == "p0")
	#expect(doc.strokes.first { $0.id == mostlyOff }?.on == "p0")
	doc.setBeside(false)  // test helper: rebuild the items with beside = false, then re-add
	let loose = doc.add(row(10, at: SIMD2(95, 50)), color: [0, 0, 0, 1])
	#expect(doc.strokes.first { $0.id == loose }?.on == nil)
}

@Test func inkInTheGutterAndSpaceBelongsToThePageAbove() {
	let doc = gridDoc(space0: 60)  // p0's extra space: y 140…224
	let id = doc.add(row(10, at: SIMD2(10, 190)), color: [0, 0, 0, 1])
	#expect(doc.strokes.first { $0.id == id }?.on == "p0")
}

@Test func undoRestoresItemsWithStrokes() {
	let doc = gridDoc()
	let before = doc.items
	doc.add(row(5, at: SIMD2(10, 10)), color: [0, 0, 0, 1])
	doc.undo()
	#expect(doc.items == before && doc.strokes.isEmpty)
}
```

`setBeside` in the first test is a local test helper here, built from `load(_:items:)`. Task 4
adds the real `setLayout`.

- [ ] **Step 2: Run** `ios/CommonplaceKit/test.sh`. Expected: compile errors (`owner` and
      `load(_:items:)` are undefined).
- [ ] **Step 3: Implement** as listed under Interfaces. Points-in-rect counting uses
      `InkGeometry`-style scalar maths (no generic SIMD comparisons: they are slow in Debug, see the
      `InkBox.intersects` comment).
- [ ] **Step 4: Run** `ios/CommonplaceKit/test.sh` and `ios/typecheck.sh`. Expected: all pass,
      including the 24 earlier tests; the app type-checks.
- [ ] **Step 5: Commit** with the message "Ink document: items, undo of items, stroke owner".

---

### Task 4: Item operations

**Files:**

- Modify: `ios/CommonplaceKit/Sources/CommonplaceKit/InkDocument.swift`. If it passes ~700 lines,
  move the item operations into `InkDocument+Items.swift` as an extension.
- Test: `CommonplaceKitTests.swift`.

**Interfaces:**

Consumes Tasks 1–3.

Produces on `InkDocument`, each one undo step, or part of a gesture:

- **Placing:**
  - `public func placePdf(fileId: String, pages: [(w: Double, h: Double)], at origin: SIMD2<Float>) -> String`:
    returns the gid (a UUID). Item ids are `"\(gid).\(page)"`. The layout is `.grid()`, slots in
    page order, and the group's top-left is at `origin`.
  - `public func placeImage(fileId: String, w: Double, h: Double, at origin: SIMD2<Float>) -> String`:
    returns the item id.
- **`public func setLayout(_ gid: String, _ layout: PdfLayout)`:**
  - grid → free keeps the positions;
  - any → grid re-lays the pages;
  - changing `beside` re-decides `on` for every stroke whose `on` is one of the group's pages or
    whose points lie in the group's bands.
- **`public func reorder(_ page: String, toSlot: Int)`:** grid only. The slots are renumbered
  0..<n.
- **`public func setAlone(_ page: String, _ on: Bool)`.**
- **`public func slot(for page: String, at p: SIMD2<Float>) -> Int`:** the slot whose cell centre is
  nearest to `p`. The lab uses it to drop a dragged page.
- **`public func transform(_ ids: [Int], items: [String] = [], by m: Affine) -> [Int]`:** replaces
  `transform(_:by:)`. It:
  - moves the strokes in `ids` plus every stroke whose `on` is one of the moved items, each once;
  - moves free items and images by `m` (translate plus uniform scale);
  - for grid pages, moves the whole group: the origin is mapped by `m` and `layout.scale` is
    multiplied by `m.scale`;
  - then re-decides `on` for the strokes in `ids` that weren't attached to a moved item.

  It returns the new ids of all moved strokes.

- **`public func delete(_ ids: [Int], items: [String] = [])`:** deletes the items and every stroke
  whose `on` is one of them. Grid slots close up.
- **`public func item(at p: SIMD2<Float>) -> String?`:** the topmost item under `p`.
- **`public func selectItems(lasso: [SIMD2<Float>]) -> [String]`:** items with ≥ 50 % of an 8 × 8
  grid of points over their rect inside the lasso.

**Shared rule:** every re-layout moves each page's strokes (`on` == page) by the affine from the
old rect to the new one (translate plus uniform scale). Pages that didn't move keep their strokes'
ids.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func reorderCarriesTheInkOfEveryPageThatMoved() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	let note = doc.add(row(5, at: SIMD2(10, 180)), color: [0, 0, 0, 1])  // on page 1 (y 164…304)
	let noteTop = doc.box(note).lo.y
	let other = doc.add(row(5, at: SIMD2(500, 500)), color: [0, 0, 0, 1])  // loose (below the grid)
	doc.reorder("\(gid).1", toSlot: 0)
	#expect(doc.pages(gid).map(\.id) == ["\(gid).1", "\(gid).0", "\(gid).2"])
	let moved = doc.strokes.first { $0.on == "\(gid).1" }!
	#expect(abs(doc.box(moved.id).lo.y - (noteTop - 164)) < 0.01)
	#expect(doc.index(of: other) != nil)  // untouched: same id
}

@Test func notesBesideFollowAReorderOnlyWithBesideOn() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	let img = doc.placeImage(fileId: "img", w: 50, h: 50, at: SIMD2(400, 170))
	doc.add(row(5, at: SIMD2(300, 200)), color: [0, 0, 0, 1])  // beside page 1
	doc.add(row(5, at: SIMD2(405, 180)), color: [0, 0, 0, 1])  // on the image, level with page 1
	#expect(doc.strokes.map(\.on) == ["\(gid).1", img])
	var l = doc.pages(gid)[0].pdfLayout!  // test helper: the placement's layout
	l.beside = false
	doc.setLayout(gid, l)
	#expect(doc.strokes[0].on == nil)  // re-decided: no longer the page's
	doc.reorder("\(gid).1", toSlot: 0)
	#expect(doc.box(doc.strokes[0].id).lo.y > 190)  // stayed put
}

@Test func undoRestoresPagesAndTheirInk() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	doc.add(row(5, at: SIMD2(10, 180)), color: [0, 0, 0, 1])
	let (items, strokes) = (doc.items, doc.strokes)
	var l = PdfLayout.grid(cols: 2)
	doc.setLayout(gid, l)
	l.gap = 80
	doc.setLayout(gid, l)
	doc.undo(); doc.undo()
	#expect(doc.items == items && doc.strokes.map(\.samples) == strokes.map(\.samples) && doc.strokes.map(\.t) == strokes.map(\.t))
}

@Test func movingAGridPageMovesTheWholePdfAndFreePagesAlone() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	_ = doc.transform([], items: ["\(gid).0"], by: .translate(SIMD2(50, 0)))
	#expect(doc.pages(gid).map(\.x) == [50, 50])
	var free = doc.pages(gid)[0].pdfLayout!
	free.layout = .free
	doc.setLayout(gid, free)
	_ = doc.transform([], items: ["\(gid).1"], by: .scale(2, about: SIMD2(50, 164)))
	#expect(doc.pages(gid)[1].w == 200 && doc.pages(gid)[0].w == 100)
}

@Test func deletingAPageDeletesItsInkAndClosesTheGrid() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	doc.add(row(5, at: SIMD2(10, 20)), color: [0, 0, 0, 1])
	doc.delete([], items: ["\(gid).0"])
	#expect(doc.strokes.isEmpty && doc.pages(gid).map(\.y) == [0, 164])
}
```

- [ ] **Step 2: Add the test-only accessor** `pdfLayout: PdfLayout?` on `InkItem` (its `layout`
      for `.pdf` content), in the test file as a `fileprivate extension`.
- [ ] **Step 3: Run** `ios/CommonplaceKit/test.sh`. Expected: compile errors.
- [ ] **Step 4: Implement** as listed under Interfaces.
- [ ] **Step 5: Run** `ios/CommonplaceKit/test.sh`. Expected: all pass.
- [ ] **Step 6: Commit** with the message "Ink document: place, lay out, reorder, move and delete
      pages and images".

---

### Task 5: Insert space

**Files:**

- Modify: `InkDocument.swift` (or `InkDocument+Items.swift`).
- Test: `CommonplaceKitTests.swift`.

**Interfaces:**

- Produces:
  - `public enum SpaceAxis: Sendable { case down, right }`;
  - `public func insertSpace(at p: SIMD2<Float>, by d: Float, _ axis: SpaceAxis) -> Float`. It
    returns the distance actually applied, after clamping, and is one undo step. `.down` means a
    horizontal line at y = `p.y` with room below it, and `p.x` picks the column in a multi-column
    grid; `.right` is the transpose.

**Rules (spec "Insert space")**, for `.down`. `.right` is the same with x and y swapped and
"rows grids" in place of "cols grids":

1. **Grid PDFs laid out in `cols` whose y-span holds `p.y`:**
   - the page in the row holding `p.y`, in the column holding `p.x`, gets `space += d`. When `p.x`
     is outside the grid's width, or that cell of the row is empty, the row's first page gets it.
   - If `line` is in the gutter or space after a row, that row's page gets it.
   - The group is then re-laid (Task 4's shared rule moves its pages' ink).
2. **Grid PDFs laid out in `rows` whose y-span holds `p.y`** don't move (they are one block).
3. **Every other item whose top is ≥ `p.y`** moves by `(0, d)`, a grid group as a whole, with its
   attached strokes.
4. **Every stroke with `on == nil`** whose box top is ≥ `p.y` moves by `(0, d)`. A stroke with an
   owner moves only with its owner.
5. **Clamping for `d < 0`:**
   - `d ≥ −(distance from p.y to the topmost stroke box top or item top that lies below line, whether it moves or not)`;
   - and inside a grid, `d ≥ −(that row's extra space)`. The row's pages each lose up to `|d|`,
     never below 0.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func insertSpaceMovesEverythingBelowAcrossTheWholeWidth() {
	let doc = InkDocument(settings: plainPen())
	let above = doc.add(row(5, at: SIMD2(-5000, 10)), color: [0, 0, 0, 1])
	let below = doc.add(row(5, at: SIMD2(9000, 300)), color: [0, 0, 0, 1])
	#expect(doc.insertSpace(at: SIMD2(0, 100), by: 50, .down) == 50)
	#expect(doc.index(of: above) != nil)
	#expect(abs(doc.box(doc.strokes[1].id).lo.y - (300 - 1 + 50)) < 2 && doc.strokes[1].id != below)
}

@Test func insertSpaceInsideAGridBecomesThatPagesSpace() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	doc.insertSpace(at: SIMD2(10, 150), by: 80, .down)  // in the gutter after page 0
	#expect(doc.pages(gid).map(\.y) == [0, 164 + 80, 328 + 80])
	if case .pdf(_, let p) = doc.pages(gid)[0].content { #expect(p.space == 80) }
}

@Test func pullingUpStopsAtContentAndAtZeroSpace() {
	let doc = InkDocument(settings: plainPen())
	doc.add(row(5, at: SIMD2(0, 200)), color: [0, 0, 0, 1])
	#expect(doc.insertSpace(at: SIMD2(0, 100), by: -500, .down) > -100)  // stops at the stroke (top ≈ 199)
	let g = InkDocument(settings: plainPen())
	let gid = g.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	g.insertSpace(at: SIMD2(10, 150), by: 30, .down)
	#expect(g.insertSpace(at: SIMD2(10, 150), by: -100, .down) == -30)
	if case .pdf(_, let p) = g.pages(gid)[0].content { #expect((p.space ?? 0) == 0) }
}

@Test func rowsGridIsOneBlockForDownwardSpace() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	var l = PdfLayout.grid(); l.cols = nil; l.rows = 1
	doc.setLayout(gid, l)
	doc.insertSpace(at: SIMD2(10, 50), by: 40, .down)
	#expect(doc.pages(gid).map(\.y) == [0, 0])
}
```

- [ ] **Step 2: Run** `ios/CommonplaceKit/test.sh`. Expected: compile errors (`insertSpace` is
      undefined).
- [ ] **Step 3: Implement** `insertSpace` as listed under Rules.
- [ ] **Step 4: Run** `ios/CommonplaceKit/test.sh`. Expected: all pass.
- [ ] **Step 5: Commit** with the message "Ink document: insert space".

---

### Task 6: Lab: pages and images drawn by Metal

**Files:**

- Create: `ios/App/Lab/PageCache.swift`.
- Modify: `ios/App/Lab/InkView.swift`:
  - `init` pipelines (line 213);
  - `render()` (line 1114), with items between paper and runs;
  - the shaders (line 1214);
  - a new `-labPdfDemo` / `-labPdfStress` entry next to `stress`.
- Modify: `ios/App/Lab/InkLab.swift`, the launch arguments in `InkHost.makeUIView` (line 316).

**Interfaces:**

- Consumes:
  - `InkDocument.items`, `InkDocument.placePdf`, `placeImage` (Task 4);
  - `PdfPlacement.page`.
- Produces:

  ```swift
  /// GPU textures of PDF pages and images, rendered off the main thread, within a memory budget.
  final class PageCache {
  	init(device: MTLDevice, budget: Int = 256 << 20)
  	/// Called on the main thread when a texture arrived (the view requests a frame).
  	var onReady: (() -> Void)?
  	func addPdf(_ fileId: String, data: Data)
  	func addImage(_ fileId: String, data: Data)
  	/// Natural page sizes in pt (mediaBox, rotation applied), nil if the data isn't a PDF.
  	static func pageSizes(_ data: Data) -> [(w: Double, h: Double)]?
  	/// What to draw for `item` now, back to front: the base texture over its whole rect, maybe a
  	/// sharper one over part of it. Empty while nothing is ready (the view draws white).
  	func layers(for item: InkItem, pxPerPt: Float, visible: InkBox) -> [(texture: MTLTexture, rect: InkBox)]
  	/// Called ~150 ms after the zoom stopped: renders sharp parts for what is visible.
  	func sharpen(_ items: [InkItem], pxPerPt: Float, visible: InkBox)
  }
  ```

  - `InkView` gains `let pages: PageCache` and a pipeline pair `itemVertex` / `itemFragment1|0`
    (textured quad in document points through `place()`, linear sampling, "over" blending,
    premultiplied). It is built with the existing `pipeline(…, writes: 0, "over", one:)`.
  - `InkView` gains `func placeDemoPdf(pages: Int)` (the demo PDF is generated with
    `UIGraphicsPDFRenderer`: numbered pages with a few lines of text each, so sharpness is
    visible).

**Approach:**

- **Base texture:** the page at `min(2048 / longSide, 2)` px/pt, rendered on a serial background
  queue with its own `CGPDFDocument` (one document per queue). Uploaded with `MTLTexture.replace`.
- **Sharp texture:** only when `pxPerPt` (zoom × screen scale) exceeds the base's px/pt. It covers
  the visible part of the page, rendered at `pxPerPt`. It is kept while the same page and px/pt
  match within 10 %.
- **Memory:** an LRU by bytes. Base textures of visible items are never evicted while visible.
- **Images:** decoded with `CGImageSourceCreateThumbnailAtIndex` at `min(native, 2 × pxPerPt × item size)`.
- **Draw order in `render()`:**
  1. the paper;
  2. for each item in array order whose rect meets the screen: a white quad (pdf only), then its
     `layers`. A selected item uses the selection affine (Task 7);
  3. then the runs as today.
- **Sharpening:** `InkCanvas`'s zoom callback restarts a 150 ms timer that calls
  `pages.sharpen(...)`. Use the existing `onZoom` hook in `InkHost`, or a new
  `InkView.zoomSettled()`.

- [ ] **Step 1:** implement `PageCache` and the item pipeline. Run `ios/typecheck.sh`. Expected:
      "typecheck OK" (or the script's success output) with no errors.
- [ ] **Step 2:** add `-labPdfDemo`:
  - place a 20-page demo PDF (one column) and write one demo stroke on page 2;
  - zoom to 400 % on page 1 after 1 s.

  Run `ios/build.sh`, then launch in the Simulator with `-lab -labPdfDemo` and take a screenshot
  (`xcrun simctl io booted screenshot`).

  Expected:
  - the pages show in a column with ruled paper around them;
  - the stroke is on page 2;
  - after ~150 ms at 400 %, the text on page 1 is sharp (no pixel steps on the glyphs).

- [ ] **Step 3:** add `-labPdfStress`: the 20 pages plus `stress`'s strokes, with the same 4 s
      pan/zoom. Run it. Expected: the console summary shows no frame over 8 ms (main thread and GPU),
      as in `docs/native_swift.md` §4a. If one goes over, profile before moving on.
- [ ] **Step 4: Commit** with the message "Ink lab: PDF pages and images drawn by Metal".

---

### Task 7: Lab: selecting, moving and laying out pages

**Files:**

- Modify:
  - `ios/App/Lab/InkView.swift`: selection (lines 314–435), `touchesBegan`/`end`;
  - `ios/App/Lab/InkCanvas.swift`: `SelectionMenu` (line 217), `OverlayView`;
  - `ios/App/Lab/InkLab.swift`: `LabModel` and the toolbar.

**Interfaces:**

- Consumes (Task 4): `transform(_:items:by:)`, `delete(_:items:)`, `reorder`, `slot(for:at:)`,
  `setLayout`, `setAlone`, `item(at:)`, `selectItems(lasso:)`, `pages(_:)`.
- Produces:
  - `InkView` gains:
    - `var lassoObjects = false` (the lasso's "Ink + objects" switch);
    - `private(set) var selectedItems: [String] = []`;
    - `func layoutSelection(_ layout: PdfLayout)` and `func toggleAloneSelection()`, called by
      the menu;
    - `var selectedPdf: (gid: String, layout: PdfLayout, alone: Bool)?`, which the menu reads.
  - `SelectionFrame` gains `canRotate: Bool` (false while items are selected).

**Behaviour (spec "Tools and UI"):**

- **Lasso:**
  - With `lassoObjects`, a lasso also selects items (`selectItems`), and a tap on an item with the
    lasso tool selects that item alone (`item(at:)`).
  - Selecting items adds every stroke whose `on` is a selected item to `selection`, so they float
    and move with `selT`.
- **Selection containing a grid page:**
  - It **grows to the whole PDF**: all of `pages(gid)` and their strokes, unless it is exactly one
    grid page and nothing else.
  - With exactly one grid page, a drag shows the page following the pen. On lift it calls
    `reorder(page, toSlot: slot(for: page, at: dropPoint))` instead of baking `selT`. The scale
    handle then scales the whole grid (`setLayout` with `scale` × the drag's scale).
- **Baking:** on lift, `transform(selection, items: selectedItems, by: selT)`. Re-select the new
  stroke ids and the same items.
- **Menu:**
  - with items selected: Delete (`delete(selection, items: selectedItems)`);
  - Duplicate and Colour are hidden while items are selected **(planner's call; the spec lists
    only Delete for objects)**;
  - for a PDF also a "Layout" menu:
    - Grid / Free;
    - Columns 1–4 and Rows 1–2;
    - Gutter 0/12/24/48;
    - Scale 50/75/100/150 %;
    - "Own row" (toggle, hidden with 1 column or 1 row);
    - "Notes beside pages move along" (toggle);
    - "Select whole PDF".
- **The rotate handle** is hidden while `canRotate` is false.
- **Toolbar:** "Ink only / Ink + objects" as a toggle next to the tool picker, bound to
  `model.lassoObjects` → `ink.lassoObjects`.

- [ ] **Step 1:** implement the selection of items and the move, reorder and scale paths. Run
      `ios/typecheck.sh`. Expected: no errors.
- [ ] **Step 2:** implement the menu and the toolbar toggle. Run `ios/typecheck.sh`. Expected: no
      errors.
- [ ] **Step 3:** extend `-labPdfDemo` through the same code paths as touches (as `editDemo` does):
  - write a note beside page 3;
  - select page 3 alone and reorder it to slot 0;
  - switch to 2 columns and set "Own row" on page 2;
  - switch "Notes beside" off and reorder again.

  Run `ios/build.sh`, launch in the Simulator with `-lab -labPdfDemo` and take a screenshot after
  each step (sleep between them in the demo).

  Expected:
  - the note travels with page 3 on the first reorder and stays on the second;
  - the 2-column grid shows page 2 alone in its row.

- [ ] **Step 4: Commit** with the message "Ink lab: select, move, reorder and lay out pages".

---

### Task 8: Lab: insert-space tool, adding PDFs and images, saving

**Files:**

- Create: `ios/App/Lab/LabFiles.swift`: downloading, caching and uploading files.
- Modify:
  - `ios/App/Lab/InkView.swift`: the `.space` tool;
  - `ios/App/Lab/InkCanvas.swift`: the overlay guide;
  - `ios/App/Lab/InkLab.swift`: the Add menu and pickers;
  - `ios/App/Lab/LabSync.swift`: save and open items and `on`;
  - `ios/App/Lab/InkView.swift` `InkTool` (line 45).

**Interfaces:**

- Consumes:
  - Task 5: `insertSpace(at:by:_:)`, `SpaceAxis`;
  - Task 4: `placePdf`, `placeImage`;
  - Task 6: `PageCache.addPdf/addImage/pageSizes`;
  - Task 3: `load(_:items:)`;
  - Task 1: `InkCoding.decode` with `on`.
- Produces:
  - `InkTool.space`;
  - `enum LabFiles`, whose methods take `server: String`:
    - `static func data(_ fileId: String, server: String) async throws -> Data`: from
      `Caches/lab-files/<id>`, else `GET /files/<id>`, then cached;
    - `static func upload(_ data: Data, name: String, mime: String, tree: Bool, server: String) async throws -> String`:
      returns the new id (a UUID). With `tree`, it sends `projectId` = "" so the file lands in
      Unfiled;
    - `static func treePdfs(server: String) async throws -> [FileMeta]`: `GET /api/files`,
      filtered to `tree == true && mime == "application/pdf"`.
  - `LabSync.open` returns the strokes with `on` plus `items: [InkItem]`. `LabSync.save` PATCHes
    `items` from `doc.items` (no longer the server's).

**Behaviour:**

- **The insert-space tool:**
  - Pencil (or finger with "Fingers draw") down sets the line. The first 8 pt of movement decide
    the axis (mostly vertical → `.down`, else `.right`).
  - While dragging, the overlay shows the guide line and a band of the dragged size: blue when
    adding, grey when removing.
  - On lift, one `insertSpace(at: downPoint, …)` call. Nothing is moved while dragging **(planner's call: re-tiling
    every touch move would cost frames)**.
- **Add menu** in the toolbar:
  - "PDF from notes…": a sheet listing `treePdfs`;
  - "PDF from Files…": `UIDocumentPickerViewController(forOpeningContentTypes: [.pdf])`, then
    `upload(…, tree: true)`;
  - "Image…": `PHPickerViewController`. HEIC is converted to JPEG (quality 0.85) before
    `upload(…, tree: false)`.
  - Each one then calls `pages.addPdf`/`addImage` and `placePdf`/`placeImage`, centred in the view.
- **Open:** fetches the files of all items through `LabFiles.data` and hands them to `PageCache`.
- **Save:** uploads nothing new for items: files are uploaded when they are added.

- [ ] **Step 1:** implement the `.space` tool and its overlay. Run `ios/typecheck.sh`. Expected:
      no errors.
- [ ] **Step 2:** implement `LabFiles`, the Add menu and LabSync's items. Run `ios/typecheck.sh`
      and `ios/build.sh`. Expected: no errors.
- [ ] **Step 3:** extend `-labPdfDemo` with an insert space of 120 pt in the gutter after page 1,
      and with an image placed beside the grid. Screenshot in the Simulator. Expected: the pages after
      page 1 and their ink sit 120 pt lower; the image and the ink beside the grid below the line moved
      too.
- [ ] **Step 4: End to end.**
  - Start a scratch dev server: `DATA_DIR=<scratch> nix develop -c bun --bun vite dev --port 5299 --strictPort`.
  - In the Simulator, launch with `-lab -labSave http://127.0.0.1:5299`. Extend `-labSave` to run
    `-labPdfDemo` when given together with `-labPdfDemo`, uploading the demo PDF into the tree.
  - Open `/notes/ink-lab` in Playwright WebKit (as in the earlier session: playwright-core,
    `PLAYWRIGHT_BROWSERS_PATH` in the scratchpad) and take a screenshot.
  - Then launch with `-lab -labOpen http://127.0.0.1:5299` and take a screenshot.

  Expected: the web shows the pages, the image and the ink at the same positions as the
  Simulator, and the reopened lab matches too.

- [ ] **Step 5: Commit** with the message "Ink lab: insert space, adding PDFs and images, saving
      items".

---

### Task 9: Docs and final checks

**Files:**

- Modify:
  - `docs/native_swift.md` §4a (a new bullet: PDF pages and images, grid/free, ink ownership and
    "beside", insert space, rendering with the page cache, measured timings);
  - `CLAUDE.md` (the "Ink notes and the iPad app" bullet: one sentence on items in the lab and
    `on`).

- [ ] **Step 1:** write the docs, with the measured numbers from Task 6 step 3 and Task 8 step 4.
- [ ] **Step 2:** run all checks:
  - `ios/CommonplaceKit/test.sh`, `ios/typecheck.sh`, `ios/build.sh`;
  - `nix develop -c bun run check`;
  - `nix develop -c bun test`;
  - `nix develop -c bunx prettier --check` on the changed docs and `src/lib/ink.ts`.

  Expected: everything passes, except the known `tests/server.test.ts` rename test, which already
  failed before this work. Report it, don't fix it here.

- [ ] **Step 3: Commit** with the message "Docs: PDF pages and insert space in the ink lab".
