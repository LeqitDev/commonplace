# Ink lab: PDF pages and images on the canvas, insert space (design)

2026-12-03. Agreed with the user in conversation. Calls marked **(my call)** were made by Claude and
can be corrected. Background: `docs/native_swift.md` §1 (format) and §4a (the ink lab and its own
Metal ink engine).

## Intent

The user takes notes in the iPad app with our own ink engine (the "Ink lab"). They want their PDFs
in the same place as their other notes for a lecture or project:

- **Lecture slides** with short notes or drawings on and beside them.
- **Papers**: highlighting passages, writing out interesting points next to them.
- **Simply viewing** a PDF in the same place as the related notes.

This needs PDF pages on the canvas that they can arrange, draw on, and make room around. They also
asked for a OneNote-style "insert space" tool. It turned out to be the same need ("give me room
under this slide"), so both are one project.

## Goals

1. **Place a PDF in a note.** Either a PDF already in the notes tree, or a new one from the Files
   app (uploaded into the notes tree).
2. **Two layouts per PDF**, switchable in the PDF's menu:
   - **Grid:**
     - The PDF has columns _or_ rows, plus a gutter and a scale. Columns fill row by row; rows fill
       column by column (a horizontal strip). The other count follows from the number of pages.
     - Dragging a page **reorders** it.
     - A page can be given **a row of its own**. The pages after it move one place on and the cells
       beside it stay empty, as room for notes. In the user's words: "slide 7 stays in the grid, the
       others move one place away".
       - **(my call)** "Own row" breaks the fill before and after the page.
         - The page sits in the first column of its row.
         - The page before it keeps its place.
         - The next page starts a new row.
       - In a one-column grid this changes nothing, so the toggle is hidden there. One column makes
         room for notes with extra space instead.
       - With `rows`, the same applies transposed ("own column").
     - A page can have **extra space after it**, made with the insert-space tool.
     - Changing the columns, gutter or scale keeps both the own rows and the extra space.
   - **Free:** each page moves and scales on its own.
   - Grid → free keeps the pages where they are. Free → grid lays them out again.
   - For slides the user will mostly use **one column**, so that is the default.
3. **Draw on pages:**
   - Ink lying on a page (or in its extra space) belongs to that page. It moves and scales with the
     page: on a drag, a reorder, or a grid change.
   - **Notes beside a page** in a grid move with it too (the user's answer). This applies to ink
     level with the page, on either side and at any distance, unless it lies on another object.
     It can be switched off per PDF ("Notes beside pages move along", on by default). With the
     switch off, only ink on the page and in its extra space belongs to it.
4. **Move ink on its own.** The lasso picks up ink only by default, so notes can be pulled off a
   slide. A switch makes it pick up pages (and images) too. Dropped ink belongs to whatever page it
   lands on, or to none.
5. **Highlight with the existing translucent highlighter** (freehand).
6. **Insert space (vertical):**
   - A tool. Put the Pencil down to set a horizontal line, then drag down to make room or up to take
     room away.
   - Everything below the line moves, **across the whole width** of the canvas, not only the
     visible part (agreed; matches OneNote).
   - When the line falls inside a grid PDF, the room becomes extra space after the page above the
     line. A later grid change therefore keeps it.
   - **Horizontal** (a vertical line, room to the right) works the same way.
     - A grid laid out in **rows** turns horizontal room into extra space and treats vertical room
       as one block. **(my call)**
     - A grid in **columns** does the opposite: vertical room becomes extra space, and horizontal
       room moves it as one block.
7. **Images:** PNG, JPEG or HEIC from Photos or Files, placed freely. They move and scale, carry
   their ink like a free page, and are picked up by the lasso's "objects" switch. **(my call)**: the
   user's list named images; they need the same machinery as a free page.
8. **The web viewer shows the result unchanged:**
   - Page positions are saved per page, so it needs no grid logic.
   - Strokes are saved as today.
9. **Smoothness:**
   - Panning and zooming a note with a 20-page PDF stays as smooth as ink alone: no frame over
     8 ms on device, as in the earlier `-labStress` measurements.
   - Pages are sharp at every zoom shortly after zooming stops.
   - A page is never blank: a lower-resolution version shows while the sharp one renders.

## Non-goals (for this project)

- Snapping highlights to the PDF's text lines, or selecting PDF text. Freehand highlighting is
  enough for now; text-aware highlighting is a possible later feature.
- Editing the PDF's own content (moving its printed lines or text).
- Rotating pages or images (the format's items have no rotation). The rotate handle is hidden while
  a selection contains an object.
- SVG items. iOS has no public renderer for arbitrary SVG, so they would need a library. **(my call)**
- Exporting an annotated PDF.
- Markdown note cards, file cards and text boxes on the iPad. The format has them and the web
  shows them, but they are not part of this project.
- Moving the engine out of the lab into real ink notes.
- Separate projects from the same list, each brainstormed on its own later:
  - two-finger tap = undo;
  - paper templates (checkered, dotted, other spacings) and regions with another paper.

## Anti-goals

- Ink drifting off its page: after any move, reorder or grid change, notes must still sit on the
  slide they were written on.
- The canvas getting slower because of PDFs: a stutter while panning would undo what the own engine
  was built for.
- Losing the room made for notes when the grid is changed.
- The web showing a different arrangement than the iPad.

## Constraints

- **Where it lives:**
  - The engine lives in the lab: `ios/App/Lab/` for the views and Metal, `CommonplaceKit` for the
    model and the maths.
  - Model logic goes into CommonplaceKit, which is Foundation-only and tested with `swift test` via
    `ios/CommonplaceKit/test.sh`.
  - UIKit, PDFKit/CoreGraphics and Metal stay in the app.
- **Format** (`src/lib/ink.ts`, Swift `Models.swift`): changes must be optional fields, with old
  notes still read. Add an entry to `MIGRATIONS.md`, and update `docs/native_swift.md` §1 and §4a and
  the ink pointer in `CLAUDE.md`.
- **Items are drawn below all ink, in array order** (as the format already says).
- **Saving:**
  - It goes through `LabSync`: the whole `ink` is PATCHed with `If-Match`.
  - `LabSync` must now write `items` from the document. Today it keeps the server's items.
  - It uploads new image files.
  - PDFs from Files are uploaded into the tree. They land in the note's project and folder, or
    Unfiled for the lab note, which has none.
- **Upload API:** `/api/upload` takes `file`, optional `id`, and `projectId`/`folderId`; with either
  of the last two the file becomes a tree item.
- **Undo:** the document's undo/redo (100 steps, one step per gesture) covers item changes too.
- **Rendering:** the existing one-pass Metal frame (memoryless coverage, programmable blending, the
  two-pass fallback on the Simulator) stays as it is.

## Approaches

**How the iPad draws pages under the ink.** Two were weighed; the user picked **A**.

- **A. Pages inside our Metal renderer (chosen).**
  - Each page is rendered from the PDF (CoreGraphics) into GPU textures at the current zoom, and
    rendered sharper after the zoom stops. It is drawn in the same frame as the paper and the ink.
  - **Pros:** lasso, selection frame, moving and scaling work the same way for pages and ink.
    Nothing can drift between layers while panning.
  - **Cons:** we write the page cache ourselves (resolution levels, memory budget).
- **B. Apple's PDF view under a transparent ink layer.**
  - **Pros:** Apple's sharp rendering for free.
  - **Cons:**
    - two layers have to follow every pan and zoom in step;
    - the paper would need a third layer under the pages;
    - lasso and selection would need two separate code paths.

  This is the layering PencilKit forced, and part of why we left it.

- **A third option** (pre-rendering pages to images at upload, as the Excalidraw canvas does) was
  dropped: it is never sharp at high zoom, and the format already stores the original PDF.

**How the grid is saved (my call).**

- Each page stays an item with its final `x, y, w, h`, so the web draws it unchanged.
- The layout settings and the per-page extras are stored beside it, and the iPad computes the
  positions from them.
- The alternative, storing only the settings and computing positions on the web too, would have
  meant porting the grid to TS and keeping a shared fixture, for no gain: the web only reads.

**How ink knows its page (my call).**

- Each stroke stores the id of the page (or image) it belongs to.
- The alternative is guessing from geometry at move time, as the web canvas does. It goes wrong
  when a stroke crosses a page edge, with overlapping free pages, and for notes in the extra space
  below a page.

## The design

### Format (`src/lib/ink.ts`, `Models.swift`)

**PDF page items.** `pdf` on a page item gains three optional fields:

```ts
pdf: {
	gid: string; // the PDF's group (one per placed PDF)
	page: number; // page in the file, from 0
	w: number; h: number; // natural size in pt
	layout: InkPdfLayout; // the same value on every page of the group
	slot?: number; // place in the grid order (missing = page)
	alone?: boolean; // grid: this page has a row (or column) of its own
	space?: number; // grid: extra pt after this page's row (or column)
}
```

**`InkPdfLayout`** extends the existing `PdfLayout` (whose `column` / `spread` / `row` are still read
for old data) with two kinds:

- `{ layout: 'grid', cols?: number, rows?: number, gap, scale, beside?: boolean }`: exactly one of
  `cols`/`rows`; `gap` is the gutter; `beside` (missing = true) is the "notes beside pages move
  along" switch.
- `{ layout: 'free', scale }`.

An old `column` reads as a grid with 1 column, `row` as 1 row. `spread` keeps its own layout until
changed. **(my call)**

**Strokes.** `InkStroke.on?: string` is the item id the stroke belongs to; missing means none.

**Who reads what:**

- The web ignores the new fields, since it draws items by position. Only the TS types change.
- The Excalidraw canvas's `PdfLayout` stays untouched. The ink format gets its own type.

### Model (CommonplaceKit)

**Document state:**

- `InkDocument` holds `items: [InkItem]` beside `strokes`.
- A history snapshot is `(strokes, items)`.
- `DocStroke` gains `on: String?`.

**Grid layout:** a pure function. Pages in slot order, cols/rows, gap, scale, `alone`, `space` →
rects relative to the group's origin. Tested.

- With `cols`: own rows break the fill (see goal 2); `space` adds below that page's row.
- **(my call)** Several columns:
  - A row's extra space is the largest `space` among its pages.
  - Insert space adds to the page in the row whose column holds the line's x, or to the first page
    when the line is outside the grid's width.
  - Ink in a row's extra space belongs to the page above it in the same column.
  - On a reorder, the room travels with its page, as does its ink.
  - This only matters for multi-column grids, which aren't the slide case.
- With `rows`: the same, transposed.

**Page region** (where ink counts as being on a page):

- **Grid:**
  - its cell;
  - plus the gutter and extra space below it (with rows: to the right of it);
  - for a page with a row of its own, the whole row width of the grid;
  - with `beside` on, its row's band beyond the grid on both sides, without limit (with rows: its
    column's band above and below). With several columns, the part left of the grid goes to the
    row's first page and the part right of it to the row's last page.
- **Free, and images:** the item's rect. **(my call)** `beside` is a grid setting: free pages and
  images can be anywhere, so "level with it" has no clear owner there.
- Ink that lies on another item belongs to that item, never to a band. Ties go to the topmost.
- **Switching `beside`** decides again, for every stroke belonging to the PDF or lying in its bands,
  which page it belongs to. It is one undo step. **(my call)**

**Which page a stroke belongs to:**

- The page or image whose region holds ≥ 50 % of the stroke's points (as the lasso's rule). Ties go
  to the topmost item.
- It is decided when a stroke ends, when the lasso drops strokes, and for duplicates.
- Pieces of a precise-eraser cut keep their stroke's page.
- Insert space doesn't change it.

**Operations, each one undo step:**

- `placePdf(fileId, pageSizes, at:)`: a one-column grid at the point, slots in page order.
- `setLayout(gid, InkPdfLayout)`:
  - grid → free freezes the positions;
  - free → grid re-lays the pages;
  - attached strokes follow every page whose rect changed, by the affine from its old rect to its
    new one.
- `moveItems(ids, by: Affine)` (free pages, images; translate and uniform scale), with their ink.
  - **Grid pages:** a selection holding exactly one grid page and nothing else reorders.
  - **(my call)** Any other selection that holds a grid page grows to the whole PDF:
    - a drag moves the group's origin;
    - the scale handle scales the origin's position and `layout.scale`;
    - everything else in the selection moves and scales as usual.
  - The PDF menu also has "Select whole PDF".
- `reorder(page, toSlot:)` (grid).
- `setAlone(page, Bool)`.
- `deleteItems(ids)`, which deletes their ink too **(my call; undoable)**.
- `insertSpace(line, by: d, axis)` (below).
- `placeImage`.

**Insert space**, vertical; horizontal is the same transposed:

- **What moves:** every stroke whose box top is ≥ the line's y, and every item whose top is ≥ y,
  moves down by `d`. Strokes crossing the line stay.
- **Attached strokes** move with their item, wherever they lie.
- **A grid the line passes through** (between its top and bottom, any x):
  - `space += d` on the page whose slot row holds the line, or the row above it when the line is in
    a gutter;
  - then the grid is re-laid.
- Pulling up (`d < 0`) can't take more than the empty band below the line (nothing may cross it),
  nor push a page's `space` below 0. **(my call)**
- **Across the grid's flow** (horizontal room for a `cols` grid, vertical room for a `rows` grid),
  the grid is one block: it moves when its edge is past the line, and otherwise stays.
- **Along the flow,** the room becomes `space`, as above.

### The lab (app)

**Rendering (approach A):**

- **Draw order:** paper, then items (textured quads in array order, opaque white page backgrounds),
  then ink runs in `z` order, then selection, settling and live strokes as today.
- **Page cache:**
  - Every visible page gets a base texture at a moderate resolution (for example ≤ 2048 px on the
    long side), rendered off the main thread with CoreGraphics from a `CGPDFDocument`.
  - When the zoom needs more than the base, a sharp texture of just the visible part of the page
    is rendered about 150 ms after the zoom stops. It is drawn over the base while it matches the
    view.
  - Textures live in an LRU with a memory budget (for example 256 MB).
  - Rendering never blocks a frame; a page shows its base until the sharper one is ready.
- **Images:** one texture each, downsampled to what the zoom needs. A large photo shouldn't sit in
  memory at full size.
- **The PDF file** is downloaded from `/files/<id>` once and kept in the app's Caches directory by
  file id.

**Tools and UI:**

- **Insert space** is a new tool in the tool picker. A guide line and the moved region are shown
  while dragging.
- **Lasso switch:** "Ink only / Ink + objects". With objects:
  - an item counts as selected when ≥ 50 % of its area is inside the lasso;
  - a tap on a page or image with the lasso tool selects it alone.
- **A selected page or image:**
  - **Free:** move and scale (aspect kept) with the existing frame and handles. Its ink comes
    along.
  - **Grid:** dragging moves it and shows where it would drop, and dropping reorders. The scale
    handle changes the whole grid's scale.
  - **Selection menu:** Delete. For a PDF page also: Layout (Grid/Free), Columns/Rows, Gutter,
    Scale, "Own row" (toggle, hidden for one column), "Notes beside pages move along" (toggle),
    "Select whole PDF".
- **Adding things:** "Add" in the toolbar with:
  - "PDF from notes": a list of tree files whose mime is PDF, from `/api/files`;
  - "PDF from Files…";
  - "Image…".

  The new item is placed at the centre of the view.

- **Launch argument** `-labPdfDemo`: places a generated multi-page PDF, writes on pages, reorders,
  sets an own row and inserts space, for Simulator screenshots and timings (like `-labEditDemo`).

**Saving and opening:**

- **Save:**
  - writes `items` and `on` from the document;
  - uploads new images (plain files) and new PDFs from Files (into the tree);
  - then the PATCH as today.
- **Open:** reads items and strokes with `on`, and fetches the files that are needed.

## Verification

- **CommonplaceKit tests:**
  - grid rects: cols, rows, own rows, space, scale, old `column`/`row` read as grids;
  - attachment rule;
  - each operation moves exactly the right strokes and items;
  - insert space across and below a grid, and pulling up clamps;
  - undo/redo across item operations;
  - format round trip of `on`, `slot`, `alone`, `space`.
- **`bun test`:** TS types compile; an ink fixture with grid items still renders positions in the
  viewer.
- **Simulator:**
  - `-labPdfDemo` screenshots: ink stays on its slide after reorder, own row and insert space;
  - a timing run that pans and zooms over 20 pages, as `-labStress` does.
- **End to end:** `-labSave` against a scratch dev server, then the web viewer in Playwright WebKit
  shows pages and ink at the same positions.
- **On the iPad (user):** smoothness and sharpness while panning and zooming a real slide deck.

## Left to the builder

- The texture tiling and LRU details, resolution steps and thread setup, within the requirements
  above.
- How the page-drag drop target is shown in grid mode.
- The exact UI of the layout controls (menu, popover, steppers).
- Hit-testing details, handle sizes, and how the lasso switch is shown.
- Splitting the work into steps.
