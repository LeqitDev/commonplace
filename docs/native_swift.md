# Native iPad app for handwriting (`native_swift.md`)

## Context

Handwriting in the web app goes through Excalidraw in Safari: `PenBar` + `CanvasEditor.svelte` work around missing pinch-zoom, palm handling and undo, and the ink itself (perfect-freehand, simulated or flattened pressure) is far from what the Pencil can do. `plan4.md` asks "native Swift app or is the web app enough?". This plan answers it with a small native iPad app that:

- draws with **PencilKit** (Apple's ink, latency, palm rejection, pressure/tilt, double tap, squeeze, hover all come from the system),
- gives a Noteful-like **infinite canvas** holding strokes, PDFs, images, other files and markdown notes,
- talks to the existing JSON API, so notes live in the same tree and are **viewable in the web app**,
- shows the rest of Commonplace (calendar, tasks, mail, markdown, review, settings) as the web app in a web view.

Decisions taken with the user:

| Topic   | Decision                                                                                                                                                                               |
| ------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Format  | New note type `ink` with its own format; web gets a read-only viewer; the format leaves room for the web to add/move items (not strokes) later. Excalidraw canvases stay untouched.    |
| Scope   | Native notes tree + native ink canvas; everything else is the web app in a `WKWebView` (re-confirmed 2026-11-29 after the Header-shell redesign); since step 2 (2026-12-05, §3b) the app shows **only notes**: a native library and tabs, the web view only for the login.                                      |
| Offline | Notes that were opened are cached; offline edits are queued and sent later. Server gets a version check on save.                                                                       |
| Build   | Mac with **Xcode 26**, **free Apple ID**: installs expire after 7 days (re-run from Xcode; app data stays), no TestFlight, so no capabilities that need a paid account (push, iCloud). |
| Target  | **iPadOS 26** (the user's iPad), Swift 6 language mode.                                                                                                                                |

Guiding rule stays: system frameworks only (PencilKit, PDFKit, WebKit, Vision, URLSession), no third-party Swift packages.

## 1. Data format

`Note.type` gains `'ink'`; the note doc holds the small parts, stroke data lives in blobs.

```ts
// src/lib/ink.ts (types + pure helpers shared by viewer and tests)
interface InkDoc {
	v: 1;
	items: InkItem[]; // placed objects, drawn below the strokes, in array order
	tiles: Record<string, string>; // "<tx>,<ty>" → file id of that tile's strokes
	text?: string; // recognised handwriting, for search
}
type InkItem = { id: string; x: number; y: number; w: number; h: number } & (
	| { kind: 'image'; fileId: string }
	| {
			kind: 'pdf';
			fileId: string;
			pdf: {
				gid: string;
				page: number;
				w: number;
				h: number;
				layout:
					| PdfLayout
					| {
							layout: 'grid' | 'free';
							cols?: number;
							rows?: number;
							gap: number;
							scale: number;
							coverAlone?: boolean;
							beside?: boolean;
					  }; // grid: exactly one of cols/rows; beside nil = on
				slot?: number; // position in the layout when it differs from `page`
				alone?: boolean; // the page sits alone in its row
				space?: number; // empty space after the page, pt
			};
	  }
	| { kind: 'note'; noteId: string } // md note, shown as a card
	| { kind: 'file'; fileId: string } // any other media: preview / player / icon
	| { kind: 'text'; text: string } // typed markdown text box
);
// tile blob (application/json at /files/<id>)
interface InkTile {
	v: 1;
	strokes: InkStroke[];
}
interface InkStroke {
	id: string; // derived, see below
	ink: string; // PKInk.InkType raw value without "com.apple.ink.": pen | pencil | marker | monoline | fountainpen | watercolor | crayon | …
	color: string; // #rrggbbaa
	seed?: number; // PKStroke.randomSeed (pencil texture)
	t?: [number, number, number, number, number, number]; // affine transform a b c d tx ty, if not identity
	pts: number[]; // flat control points: x, y, w, h, opacity, force, azimuth, altitude, time (9 per point)
	mask?: string; // SVG path, only if the bitmap eraser left one (see M0)
	// the app's own engine (`ink: 'cp'`, 2026-12-03; `pts` is then empty):
	samples?: number[]; // flat raw samples: x, y, force (0…1), time (s since the stroke's start), 4 per sample
	pen?: InkPen; // width, pressure, curve, thinning, streamline, spline, taperStart, taperEnd
	z?: number; // drawing order across all tiles (higher on top), a stable number, not a position
	on?: string; // id of the PDF page item the stroke belongs to (moves with it); absent = free
}
```

- **Units**: points, y down, origin anywhere (negative coordinates allowed).
- **Tiles**: 1024 pt grid; a stroke belongs to the tile of its bounding box's top-left corner. Tiles are storage units only (the app loads all of a note's tiles into one `PKDrawing`); they keep a save small (only changed tiles are uploaded, the note PATCH carries ids) and let the web viewer load what is visible.
- **Tile ids are content-addressed**: `<noteId>.<fnv1a-64 hex of the tile JSON>`. Blobs never change (fits `/files/[id]`'s `immutable` cache header), unchanged tiles are never uploaded again, a retried upload is a no-op. FNV instead of SHA so `CommonplaceKit` stays Foundation-only. Tiles no longer referenced are deleted after the note PATCH succeeded.
- `pts` are PencilKit's uniform cubic B-spline control points (`PKStrokePath`), so the app rebuilds strokes without loss; `w/h` already contain the pressure effect, so the web doesn't need to know PencilKit's ink model. Numbers are rounded: x, y, w, h to 2 decimals, azimuth and altitude to 4 (the fountain pen's nib follows them), the rest to 3 (PencilKit keeps force to about 1e-3 and coordinates as Float32), `time` relative to the stroke start. M0 measures the size of a dense page.
- **'cp' strokes** (own engine, §4a): the raw samples and the pen are stored, not a computed outline, so the app can keep editing them (the precise eraser, pen changes), and the web computes the same circles with `inkPoints()` in `src/lib/ink.ts`, a line-by-line port of `InkShape.points` (Swift computes in Float32, TS in doubles: ≤ 0.0002 pt apart on the shared fixture `tests/fixtures/ink/cp-tile.json` → `cp-points.json`, which `UPDATE_INK_FIXTURES=1 ios/CommonplaceKit/test.sh` rewrites). The web draws a stroke as one SVG path: a quad along the outer tangents per capsule and a circle where the line bends, all wound clockwise, so `nonzero` fills each spot once (as the iPad's max-coverage pass; translucent ink doesn't darken where capsules overlap). Samples are rounded as stored (x, y 0.01, force 0.001, time 0.1 ms) the moment a stroke ends on the iPad (`InkCoding.quantized`), so the iPad never shows what the note wouldn't reproduce. A stroke's id is a hash of what is stored, so unchanged tiles keep their content ids across saves and reloads.
- **Stroke ids**: `PKStroke` has no identifier. The id is derived from `path.creationDate` + `randomSeed` (both survive lasso moves and the round trip) plus an index when the bitmap eraser split one stroke into several. M0 checks that they are unique.
- `ink` is PencilKit's raw value; the web maps inks it doesn't know (new ones in iPadOS 26) to `pen`.
- **PDFs** are stored once as the original file (not page JPEGs as in Excalidraw canvases): PDFKit draws them sharp at any zoom, the web uses the existing `pdfjs-dist`. Page placement reuses `PdfLayout`/`pdfLayout()` from `src/lib/canvas.ts` unchanged (same `pdf` shape as `customData.pdf`).

## 2. Server and web app changes (this repo)

Small and backwards compatible; old data needs no conversion.

1. `src/lib/types.ts`: `type: 'md' | 'canvas' | 'deck' | 'ink'`, `ink?: InkDoc`.
2. `src/routes/api/[coll]/[id]/+server.ts`: **version check**. `PATCH` with header `If-Match: "<updatedAt>"` answers `412` plus the current doc when it differs. No header = today's behaviour, so the web client is unaffected.
3. `src/lib/data.svelte.ts`: notes are loaded with `omit=content,scene`; add `ink`.
4. `src/lib/server/db.ts` `indexers.notes`: body of an ink note = `ink.text` + text items (`inkText()`).
5. `src/lib/ink.ts`: types, `tileOf()`, `spline()` (samples of the B-spline), `outline(stroke)` (variable-width outline of the samples via `perfect-freehand`, already in the tree through Excalidraw; added as a direct devDependency), `inkText()`.
6. **Module `ink`** (`requires: ['notes']`, `src/modules/ink/`): `module.ts` adds a `noteTypes` entry `{ type: 'ink', label: 'Ink note', editor: InkNote }`, which alone covers the "new" menus (`NewNoteMenu`, `FolderTree`), the editor on the note page and the "needs a module" fallback; no `fromMarkdown`, so the note page shows no type toggle. `InkViewer.svelte` (read-only): one transformed layer; pan/zoom with wheel + `touchMove()` from `canvas.ts`; items as DOM (`<img>`, pdfjs page canvases rendered when visible, `<iframe src="/embed/note/<id>">` for md notes, `<img>`/`<video>`/`<audio>`/link for files, `marked` for text boxes); strokes as one `<svg>` per visible tile (marker ink = low opacity + `mix-blend-mode: multiply`). Refetches the note on tab focus. `embed/note/[id]`: ink note → its `inkText()`.
7. **Native shell hooks** (`src/lib/native.ts`: `inApp()` = `window.webkit?.messageHandlers?.commonplace` exists, `post(msg)`), only active inside the app: the `Switcher` is hidden (the native sidebar switches apps; the project focus menu stays), the notes tree column is hidden (the tree is native), `(app)/+layout.svelte` posts `{ apps: [{ label, href }] }` from `apps()` so the native sidebar follows the modules that are on, and `InkNote` posts `{ open: id }` instead of showing the viewer. (Removed 2026-12-05 with step 2, §3b: the app shows no web pages any more.)
8. Docs: `MIGRATIONS.md` entry (new optional type and field, nothing to convert; deleted notes keep their files like canvases do), `CLAUDE.md` architecture section, `README.md` paragraph on the app.
9. Tests: `tests/server.test.ts` (412 path), `tests/logic.test.ts` (`tileOf`, `spline`, `outline`, `inkText`, `pdfLayout` against the shared fixture), fixtures in `tests/fixtures/ink/` that the Swift tests read too.

## 3. The app (`ios/`)

**As built (step 1, 2026-12-04; M3 with the own engine of §4a instead of PencilKit).** The plan below was written for PencilKit; what exists (the shell, Today's note and the web pages were replaced in step 2, §3b):

- `App/CommonplaceApp.swift`: the shell, or with any `-lab…` argument the editor alone on a scratch page (the demos of §4a).
- `App/Core/`:
  - `Server.swift`: the server URL (`UserDefaults["server"]`, asked on first launch) and `get/list/write/upload`.
    - API requests use their own `URLSession` without a cookie store. They send exactly the web view's cookies for the server, in a Cookie header (re-read when WebKit reports a change), and don't follow redirects to other hosts.
    - This fixed "not logged in" after a working web login (2026-12-04): before, requests that followed the redirect to the login portal kept that portal's cookies in `HTTPCookieStorage.shared` beside the copied session. Reproduced with a fake login proxy whose portal hands out an anonymous session cookie.
    - A cross-host redirect, a 401 or HTML where JSON was expected reads as "not logged in", together with the cookie names sent and the answer.
    - Authelia's session cookie without "Remember me" lives only as long as the app runs, as in a browser: after quitting, the web view asks for the login again.
  - `Files.swift`: the item file cache `Caches/files/<id>`; uploads go into the tree beside the note.
  - `Library.swift`: projects, folders, notes (`omit=content,scene,ink`), tree files; cached in `Caches/library.json`. It also holds the tree actions as on the web: new ink note/folder, rename, move (contents follow), delete (a folder's contents move up, a deck takes its cards), and today's note (created from `dailyTemplate`).
- `App/Shell/`:
  - `AppShell.swift`: `NavigationSplitView`, `.prominentDetail`, so the sidebar slides over the note in portrait and closes when something is picked.
  - `Sidebar.swift`: the web's `{ apps }` entries, Today's note, then `NotesTree.build` (CommonplaceKit, tested; the web's order). It has context menus, swipe to delete and a Move sheet, and remembers what is open.
  - `WebScreen.swift`: one shared `WKWebView`, which receives `{ open }` and `{ apps }`. Over web pages the native bar is hidden and a glass sidebar button floats at the top left, where the web leaves room inside the app (`AppInset.svelte` in the switcher and on the note and file pages).
- `App/Editor/` (the former `Lab/`):
  - `NoteEditor.swift`: `EditorModel` + view. It **autosaves** 2 s after the last change (a change = `doc.version`, the stroke count, the last stroke's id or the item count changed; polled every 0.5 s), when the note is left and when the app goes to the background. "Saved / Edited / Saving… / Not saved · Retry" shows beside the sidebar button. A failed save retries after 30 s. Below 760 pt of width the tool options fold into one button.
  - `NoteSync.swift`: open/save any ink note. **Strokes it can't draw (PencilKit ones of M0 notes) are kept** and saved with the rest (`InkCoding.tiles(doc, keeping:)`). A note deleted elsewhere isn't recreated (only the lab's `ink-lab` is).
  - `InkView`, `InkCanvas`, `PageCache`.
- Removed: the M0 spike (`Spike.swift`, `StrokeCoding.swift`, `LoginTest.swift`).
- Checks in the Simulator: `-server <url>` (UserDefaults' argument domain) and `-open <noteId | /path>`; with `-demoStrokes` an opened ink note gets the demo strokes, which autosave saves.

Not yet (next steps): offline cache, outbox and 412 merge (M6; today a 412 is read again once, with our ink on top); md note cards, files and text boxes as items (M5); handwriting search (M7).

**The original plan:**

```
ios/
  Commonplace.xcodeproj        app target, iPadOS 26, Swift 6; hand-written with synchronized folders
  Local.example.xcconfig       copy to Local.xcconfig (gitignored): DEVELOPMENT_TEAM, bundle id prefix
  CommonplaceKit/              local Swift package, Foundation only (`swift test` on macOS and Linux)
    Models.swift               Codable: Project, Folder, NoteMeta, InkDoc, InkItem, InkTile, InkStroke, FileMeta
    API.swift                  list/get/post/patch(ifMatch)/delete/upload/file over URLSession
    Tiles.swift                tileOf, bucket strokes → tiles, tile ids (FNV)
    Merge.swift                3-way merge of InkDoc + tiles (base, local, remote)
    PdfLayout.swift            port of pdfLayout() (same fixtures as the TS tests)
    Store.swift                on-disk cache + outbox
  App/
    CommonplaceApp.swift, Session.swift   server URL, login state, reachability
    Sidebar.swift                         notes tree + app entries from the web's app list
    WebScreen.swift                       WKWebView on the web app, message bridge
    InkScreen.swift, InkCanvas.swift      PKCanvasView wrapper, item layer, tool picker
    Items/                                ImageItem, PdfItem (PDFKit), NoteItem, FileItem, TextItem
    StrokeCoding.swift                    PKStroke ⇄ InkStroke
    Spike.swift                           M0 checks (removed once answered)
```

The project file uses Xcode 16+ synchronized folder groups, so a new Swift file needs no project edit.

**Auth**: the first launch asks for the server URL and opens it in the web view; Authelia's login happens there. The session cookie is copied from `WKHTTPCookieStore` to `HTTPCookieStorage.shared` (and kept in sync), so `URLSession` calls pass the proxy. A 401 or a redirect to the Authelia host from the API brings the login sheet back; unsent edits stay in the outbox meanwhile. Against a dev server without Authelia (`bun run dev --host` on the Mac, reached as `<mac>.local`, allowed by `NSAllowsLocalNetworking`) there is simply no login.

**Shell**: `NavigationSplitView`. Sidebar = projects → folders → notes and tree files (from `/api/projects|folders|files` and `/api/notes?omit=content,scene,ink`, cached for offline), plus the app entries (Calendar, Tasks, Mail, Review, Stats, Settings: whatever the web's `{ apps }` message lists, cached). Ink notes open natively; every other item and the app entries load the matching web route in one shared `WKWebView` (`applicationNameForUserAgent = "CommonplaceApp"`). The bridge message `{ open: id }` from the web (search palette, project links) switches to the native canvas. Create/rename/move/delete of notes in the tree use the generic API.

**Canvas**:

- `PKCanvasView` (a `UIScrollView`), `drawingPolicy = .pencilOnly`: the Pencil draws, fingers pan and pinch-zoom, palm rejection is the system's. A toggle allows finger drawing (also needed in the Simulator).
- Infinite: a very large fixed content area with the document origin in its centre (M0 checks PencilKit's behaviour at that size; fallback is a content area that grows and shifts the drawing).
- Item layer: a view below the transparent canvas that follows its offset and zoom; PDF pages are tiled layers drawn by `PDFPage.draw`, images are image views, md notes are cards showing a cached snapshot of `/embed/note/<id>` (tapping one makes it a live web view, so the note is edited with the real markdown editor), other files use QuickLook thumbnails and open in QuickLook.
- Tools: `PKToolPicker` (all inks of iPadOS 26, eraser, lasso, ruler, colours). Double tap, Pencil Pro squeeze and hover preview are handled by it according to the system settings; `UIPencilInteraction` is only added if a custom double-tap action is wanted.
- A "select" mode moves, resizes and deletes items; selecting a PDF group shows the layout panel (column / spread / row, scale, gap) and strokes lying on a page move along, as on the web.
- Insert: Files picker (PDF, images, anything), Photos, camera/document scanner, drag and drop from other apps, and "Embed note" (note picker over the cached tree).
- Undo/redo: PencilKit's `UndoManager`, item operations registered on the same one; three-finger gestures work as in Notes.

**Saving** (debounced ~2 s, and on background/close): strokes are bucketed into tiles, tiles whose id (content hash) changed are written locally and queued; new media files are queued under their client-generated ids; then the note is PATCHed with `{ ink }` only and `If-Match`. Local write first, network second.

**Offline and conflicts**: per opened note the store keeps the last server version (base), the local version and the files. The outbox is replayed when `NWPathMonitor` reports a connection and on foreground. On `412` the app fetches the remote doc and merges three ways: items by id, tiles by key; a tile changed on both sides is merged per stroke id (local deletions since base are respected, local wins on the same stroke). A 412 from a title change on the web merges trivially (remote `ink` = base) and is resent. Notes created offline get a client id and are POSTed later. A cached note whose `updatedAt` in the list differs is refreshed on open. Notes never opened are not available offline.

**Search**: after a save, changed tiles are rendered to an image and run through Vision text recognition (languages en + de); the joined result goes to `ink.text`, so handwriting is found by Commonplace's search.

## 3b. Step 2: notes only, library and tabs (2026-12-05)

The user's call: the app shows only notes, natively and made for the iPad. A tree in a sidebar with context menus doesn't suit it; the web pages (calendar, mail, md notes, files) go. This first round shows **ink notes and tree files** (PDFs, images, any other upload), not md, canvas or deck notes.

Decisions (user's):

- **Library = home**, like the Files app: one screen per folder (`NavigationStack`); back steps out of folders only.
- **Project picker** in the bar: the title is a menu (`toolbarTitleMenu`) with the projects (ungrouped first, then one section per group), Unfiled, and the archived ones in a submenu. In a folder, the same menu also offers Rename.
- **Tabs**: our own strip, one tab shown at a time (side by side comes later). The library hides the strip; a "back to note" button in its bar returns to the last tab, and the strip's grid button goes to the library.
- **Actions, Files-app style**:
  - "Select": tiles toggle, the bottom bar moves or deletes them.
  - "+": New ink note (asks the name, opens its tab), New folder, Import from Files (any type, several at once, into the folder shown).
  - Long press on a tile: Rename, Move to…, Delete, as a shortcut.

Calls made while building:

- **Grid of tiles**. Folders show their item count; ink notes are a blank page with the pen. Tree files show a QuickLook thumbnail: PDFs and images up to 30 MB are fetched for it, other files only once cached.
- **Folders always show**, even with only md notes inside (hiding them would make moves and deletes surprising).
- **QuickLook shows every non-ink file** in its tab, from a copy named like the file (`Files.local`: `Caches/open/<id>/<name>`, since QuickLook goes by the extension), with Share in the bar.
- **Tabs and the view persist.** Open tabs, the shown one and the library's project/path survive relaunches (`UserDefaults`: `tabs`, `browser.project`, `browser.path`). Each note's zoom and position is kept too (`viewports`), so a tab comes back where it was left.
- **Only the shown tab is live**: switching reopens the note from the server (its files come from the cache). A tab closes when its note/file is deleted here, or is missing after a good refresh.
- **The web view is only the login now.** When the API wants a login, a sheet loads the server's start page; it opens on its own at launch and later from the library's banner. Every page of the server that finishes loading tries the API again, and the sheet closes once it answers.
- **Not in this round**: Today's note (an md note) and search.
- **The web's hooks for the old shell are gone** (`src/lib/native.ts`, `AppInset.svelte`, the `{ apps }`/`{ open }` posts, the hidden tree column and switcher).
- **Settings** (the gear at the start of the library's bar, `App/Shell/Settings.swift`):
  - **Server**: the address, which can be changed. The library then forgets the old server's tree (`Library.reset()`, also its cache file), its tabs close at the next good refresh, and the login opens if the new server wants one. `ServerSetup` and Settings share `Server.normalized()`.
  - **Account**: status (Connected / Not logged in / Can't reach the server, the reason in the footer), Log in… (the login sheet over the settings), and Log out (after a confirm). Log out clears the web view's website data, which only holds this server and its login, so the API calls send no cookies.
  - A refresh worked when `failureText` is nil: `failure` holds only answers of the server, a network error leaves it nil.
  - Check: `-settings` opens it at launch.

Files:

- `App/Browser/`:
  - `Browser.swift`: the stack, project menu and path.
  - `FolderView.swift`: the grid, Select, "+", the alerts.
  - `MoveSheet.swift`: now for several items.
  - `Thumbnail.swift`.
- `App/Tabs/`:
  - `Tabs.swift`: the model and `Viewports`.
  - `TabStrip.swift`.
  - `FileViewer.swift`: QuickLook.
- `App/Shell/AppShell.swift` (library or strip + tab) and `WebScreen.swift` (`Web` + `LoginSheet`). `Sidebar.swift` is gone.
- CommonplaceKit: `NotesTree.contents` (one level: subfolders, ink notes without daily ones, tree files) and `NotesTree.path` (back up to the root, empty on a cycle), tested.

Checked in the Simulator (iPad Pro 11", scratch server, state set through `UserDefaults` and `-open`):
- md and canvas notes don't show; thumbnails of a PNG and a PDF appear.
- A folder's screen comes back after a relaunch.
- Ink note, PDF and image open in tabs, which survive a relaunch.
- Autosave still writes the ink.

The library shows the "back to note" button when tabs are open (tab state passed as a launch argument). Not yet driven by taps: Select/Move/Delete, the alerts, the project menu, import, switching tabs.

## 4. Milestones

| #     | Content                                                                                                                                                                                                                                                                                                                                 | Done when                                                                 |
| ----- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| M0    | Spikes on the iPad: huge `PKCanvasView` content + item layer under it while zooming; `PKStroke` → JSON → `PKStroke` round trip (all inks, lasso moves, bitmap eraser: does it leave masks? are derived stroke ids unique?), JSON size of a dense page; cookie hand-over through Authelia; perfect-freehand outline next to a screenshot | Each question has a yes/no and the format in §1 is confirmed or adjusted  |
| M1    | Server + format (§2, items 1–5, 8, 9)                                                                                                                                                                                                                                                                                                   | `bun run check && bun test && bun run build`                              |
| M2    | Web viewer + wire-up (§2, items 6–7)                                                                                                                                                                                                                                                                                                    | A hand-made fixture note shows in the browser, light and dark             |
| M3    | App skeleton: server URL, login, API, tree, web screens, bridge                                                                                                                                                                                                                                                                         | Tree matches the web app; calendar usable inside the app                  |
| M4    | Ink canvas online: draw, tools, tiles, save/load                                                                                                                                                                                                                                                                                        | A note written on the iPad shows in the web viewer after a reload         |
| M5    | Items: images, PDF with layout, md note cards, files, text boxes                                                                                                                                                                                                                                                                        | Annotated PDF looks the same on both sides                                |
| M6    | Offline cache, outbox, 412 merge                                                                                                                                                                                                                                                                                                        | Write in flight mode, reconnect, nothing lost; edit on two devices merges |
| M7    | Handwriting search, PDF/image export of a note, polish                                                                                                                                                                                                                                                                                  | Search for a handwritten word finds the note                              |
| Later | Web editing of items (add/move/resize/delete, PATCH with `If-Match`; brings an `InkDoc` merge helper to `ink.ts`)                                                                                                                                                                                                                       | –                                                                         |

**M0 status (2026-11-29)**: in the iPad Simulator (Xcode 27.2, `ios/build.sh`, launch arguments `-demo -upload <server>`) and on Mac Catalyst:

- The round trip is pixel-exact for pen, pencil, marker, fountainpen, monoline, watercolor and crayon (render bounds Δ 0, 0.0000% pixels differ). This holds for moved, rotated and scaled strokes, masks (SVG ⇄ path), seeds and creation dates. Split pieces get unique ids.
- PencilKit keeps point coordinates as **Float32** and force to about 1e-3. Two consequences:
  - Moved strokes are decoded back in canvas coordinates, not as small points plus a translation, which rendered about 2% of pixels differently.
  - The canvas side stays ≤ 1M pt: near ±500k points are off by at most 1/64 pt, while at 5M it is 0.12 pt.
- The fountain pen needs azimuth and altitude to 4 decimals.
- The canvas with the item layer (image + PDFKit page in a `CATiledLayer`) follows scrolling.
- The upload (tiles + `POST /api/notes`) works, and the web viewer draws the note in place, with the marker translucent and flat-ended like PencilKit's.
- Storage cost: about 47 bytes of JSON per control point.
- Raw ink names are lowercase (`fountainpen`).

On the iPad (2026-11-29, dev server on the Mac):

- 107 real Pencil strokes (pen, monoline, marker, one erased with the pixel eraser) round-trip pixel-exact. The eraser leaves a **mask** (the visible area) on the stroke and doesn't split it.
- `secondaryScale` is ≠ 1 on real strokes but doesn't change how they render, so it isn't stored.
- About 58 bytes of JSON per control point: a paragraph of 107 strokes made a 144 KB tile.
- The upload and the web viewer work.

What changed because of these runs:

- Points of transformed and masked strokes are stored relative to the origin too (the mask shifted with them, the translation adjusted). A rounded rotation applied to points near 500 000 moved them by up to 0.25 pt.
- The transform's a b c d are stored to 6 decimals, mask coordinates to 3.
- The web viewer clips masked strokes (SVG `clipPath` with the stroke's transform) and opens on the group nearest the origin when the content is too far apart to fit legibly.

Still open, on the iPad:

- the textured inks (pencil, crayon, watercolor, fountain pen) and lasso rotations with the real Pencil (rotation and masks are checked with synthetic strokes in the Simulator);
- zooming the huge canvas with a finger;
- JSON size of a real dense page (at ~51 B per point, a full page of handwriting may reach ~1 MB per tile: then gzip or a denser encoding);
- the Authelia cookie hand-over;
- whether the missing pencil/crayon/watercolor textures on the web matter (if they do: the PNG-per-tile fallback in §5).

## 4a. Ink lab: our own engine next to PencilKit (2026-12-03)

Why: PencilKit's inks can't be changed (no own smoothing, pressure curve, taper or rendering), and Noteful, whose writing feel the user likes, has its own engine ("InfiniteStroke"). The lab answers whether an own engine can get close enough before anything else is built on it. Nothing in the format, server or web changed.

- Open: "Ink lab" in the M0 spike's toolbar, or launch with `-lab` (`-labDemo` adds synthetic strokes for Simulator screenshots). Until 2026-12-04: left = ours, right = PencilKit (ink from the toolbar menu, same width and colour, same ruled paper); "Only ours" hid PencilKit. Since then the PencilKit side is gone (see "Editor layout" below); the comparisons and results here are history.
- `CommonplaceKit/InkShape.swift` (tested in `swift test`): raw samples → smoothing of position and force (`streamline`), radius from force (`pressure`, `curve`) and speed (`thinning`), Catmull-Rom between samples, tapers by arc length (the end only once the pen lifts, the tip stays round while writing). Recomputed for every frame from the whole stroke, predicted samples included like real ones. This is what the web viewer would port to TS.
- `App/Lab/InkView.swift`: Metal. At most one frame per display refresh and one on the GPU: a touch draws at once if that frame is free, else the display link or the end of the GPU frame draws it (the first version drew on every touch event and late-force update, waited for drawables and lagged badly). The live stroke grows in an `InkBuilder` (CommonplaceKit: stable points + a tail with the predicted samples, a late force replays from its sample; equal to `InkShape.points`, tested), since recomputing a long stroke costs ~9 ms per frame in a Debug build. Coalesced touches, predicted touches drawn ahead (`prediction`). A finished stroke stays an overlay until its late forces are in (≤ 0.3 s), then goes into the page texture once. A stroke = instanced capsules drawn as coverage with max blending (no seams, also translucent), then composited in its colour. Shaders are compiled at runtime from a string (no Metal toolchain download, `typecheck.sh` stays Swift-only). A setting change redrew all strokes with it until 2026-12-04; now it only applies to new strokes (see "A pen per stroke").
- `-labReplay` writes the demo strokes through the live path at 240 samples/s and prints the main-thread time per frame (Simulator, Debug: median 0.3 ms, p95 0.8 ms, one 10 ms frame for the first page).
- **Pan and zoom** (2026-12-03, `App/Lab/InkCanvas.swift`): a transparent `UIScrollView` over the Metal view (1,000,000 pt content, document origin in the middle, zoom 0.1–8×, as in the M0 spike) takes the fingers (`allowedTouchTypes = [.direct]`; with "Fingers draw" panning needs two) and hands the Pencil's touches on to the ink view. Its offset and zoom are the ink view's `Camera` (`screen = doc · zoom + translate`); samples are stored in document points, converted with the camera of the moment they arrive. Nothing is rasterised ahead: finished strokes sit in a growing GPU buffer per 1024 pt tile (append-only thanks to settling; undo truncates; a late force or a settings change rebuilds tiles), and every frame draws the visible tiles with the camera, so ink is sharp at any zoom (at least half a pixel wide when zoomed out). The paper is drawn per pixel (rules every 32 document pt, faded out below ~40 %). A finger stroke that becomes a pan or pinch is dropped. The PencilKit side scrolls and zooms the same way, its paper follows. "100 %" resets both.
- `-labStress` places ~1,200 handwriting-like strokes (140k segments, 4 tiles) and zooms 0.2× → 4× while panning for 4 s: Simulator, Debug, measured before the drawing-order change: main thread median 0.11 ms, p95 0.26 ms; GPU median 0.17 ms; no frame over 8 ms. **Outdated for the Simulator**: since the drawing order the same stress is 118 runs, and the Simulator's two-pass fallback then gives 5–24 GPU frames over 8 ms in every run (GPU median ~4 ms, with or without PDF pages; main thread median ~1.7 ms). A device draws one pass and has to be measured on the iPad. Then one stroke-eraser sweep diagonally through the page (~460 steps): 163 ms in total with the tile updates. `-labReplay` after the change: median 0.49 ms, p95 1.03 ms, real time.
- **Eraser and lasso** (2026-12-03): the editing lives in `CommonplaceKit/InkDocument.swift` (tested): `DocStroke { id, samples, t: Affine, color }` are values, every change makes new ids (shape caches by id stay valid, undo/redo = earlier stroke arrays, at most 100 steps; a gesture is one step and only if it changed something). `Affine` is the format's `t` (a b c d tx ty). Stroke eraser = strokes whose capsules the circle touches; precise eraser = samples under the circle removed and the stroke split there, the new ends put on the smoothed line (`InkShape.trace`), so the ink that stays doesn't move. A grid of 256 pt cells + an id index make an eraser step look only at nearby strokes (full page, Debug: 1.3 → 0.3 ms per step). Lasso = strokes with ≥ 50 % of their points inside; the selection leaves the tiles and is drawn with its own affine (move, scale at the bottom-right handle, rotate at the top handle, any finger or the Pencil; the scroll view doesn't pan from it), baked into new strokes on lift; menu Delete / Duplicate / Colour. A finger tap elsewhere ends the selection. Pencil double tap / squeeze follow the system setting (switch to eraser / previous tool). Strokes have their own colour. The PencilKit side gets the same tool (`PKEraserTool` vector/bitmap, `PKLassoTool`). `-labEditDemo` shows a lasso → rotate → duplicate → recolour → precise erase in the Simulator.
- **Saving** (2026-12-03, `App/Lab/LabSync.swift`, the cloud menu in the lab's toolbar): Save / Open the "Ink lab" note (id `ink-lab`) on the server set in the spike's Login test. Strokes → 'cp' strokes (`InkCoding` in CommonplaceKit) → tiles (`Tiles.bucket`, content ids); tiles already in the note aren't uploaded; the note's whole `ink` is PATCHed with `If-Match` (412 → read again, once), a missing note is POSTed; tiles no longer named are deleted afterwards. Open loads the 'cp' strokes of all tiles, each with its own pen (until 2026-12-04 it took the first stroke's pen for all). WebKit's cookie store may never answer while no web view has run in the launch (it then also held up the frame callbacks), so the cookie hand-over waits a second at most. Checked end to end against a scratch dev server: `-labSave <server>` (the edit demo, saved) and `-labOpen <server>` in the Simulator, the web viewer in Playwright's WebKit: same strokes, widths, cuts and colour order; opening again on the iPad gives the same picture.
- **Drawing order, thin lines, sharp web zoom** (2026-12-03): every stroke has `z` (`DocStroke.z`, a creation sequence: new strokes and copies on top, moved/recoloured/cut ones keep theirs; saved as `InkStroke.z`, `load()` sorts by it), and both sides draw in that order, each stroke composited on its own (a translucent stroke doesn't darken over itself, but does over others). iPad: tiles keyed by position only and sorted by `z`; consecutive strokes of one opaque colour form a run (a translucent stroke is a run of its own), drawn as coverage + composite within the run's box on screen (scissor). On a device the whole frame is **one render pass**: attachment 1 is a memoryless coverage texture, each run wipes its box, draws its coverage and composites it by reading attachment 1 in the fragment shader (programmable blending), so nothing goes to memory between runs. The Simulator can't read render targets in a shader and uses two passes per run through a coverage texture instead (chosen at runtime: the one-pass pipelines fail to compile there). Rendered with the app's shader source on an M2 Pro: both ways give the same pixels; 118 runs on a 2048 px page take 0.53 ms (one pass) vs 12.2 ms (two passes per run). The selection floats on top while selected. Web: one SVG for all loaded strokes, sorted by `z` (PencilKit strokes, which have none, first, in tile order); radii are kept ≥ half a device pixel as on the iPad (`capsulePath(pts, minR)`, `minR = 0.5 / (zoom · devicePixelRatio)`); 150 ms after the zoom stops the SVG is rebuilt (`{#key settled}`), since the CSS-scaled layer otherwise stays rasterised at the old scale (blurry after zooming in). A joint gets its circle unless the neighbouring quads' edges meet there exactly. Checked: the edit demo's crossings (red over older black, black over red, highlighter over ink) are the same pixel-wise in the Simulator and in the web viewer (Playwright WebKit); the SVG is rebuilt after the zoom rests (headless WebKit doesn't show the blur itself, so that part is checked on the user's browser).
- **PDF pages, images and insert space** (2026-12-03, spec `docs/superpowers/specs/2026-12-03-ink-pdf-pages-design.md`; format in `src/lib/ink.ts`, `MIGRATIONS.md`): items are placed in the lab and saved with the note (`ink.items`).
  - **Layouts**: a PDF is a grid (`cols` or `rows`, exactly one; `gridRects`/`gridCells` in CommonplaceKit) or `free` (every page where it was put). Column, row and spread layouts of the web stay as they are until an edit converts them: any choice in the Layout menu makes the same grid (a spread two columns), and insert space converts a `column` when it inserts downwards and a `row` when it inserts to the right (one column, one row); a spread is never converted by insert space (it stays one block). A page can sit `alone` in its row and has `slot` (its place in the layout) and `space` (room after it). `gap` and `space` are stored unscaled and scale with the grid, so changing the scale keeps the proportions; insert space adds `d / scale`, so the room on the canvas is `d`.
  - **Ink belongs to a page** (`DocStroke.on`, `InkStroke.on`, part of a 'cp' stroke's content id): a stroke is owned by the page its points are mostly on, cells of every grid before any "beside" band (a later grid first), so ink in a gutter doesn't drift to another PDF. With `beside` (default on) ink to the left or right of a row follows that row's first or last page; free pages own only their rect. Ownership is decided again when the effective regions change (free ↔ grid, beside on/off). Owned ink moves, scales and is deleted with its page; undo restores both.
  - **Editing** (`InkDocument.swift`, tested): place, move, delete, reorder (a dragged lone page drops into the slot it is nearest to, shown as a blue frame), set columns/rows/gutter/scale/own row, all as undo steps with the strokes. Selecting a grid page takes its whole PDF unless it is alone, and the layout menu (Grid/Free, Columns 1–4, Rows 1–2, Gutter, Scale, Own row ("Own column" in a rows grid), Notes beside pages move along) appears for pages of one PDF; rotate is off for items. Selected items are drawn after the unselected ones (still below all ink) so a dragged page follows the pen. While items are selected a finger only grabs the scale handle, or the body when the whole frame is inside the view; otherwise it pans or taps to deselect (the Pencil can grab the body anywhere). A tap selects an item only with `lassoObjects`.
  - **Insert space** (toolbar segment `arrow.up.and.down`): a drag with the Pencil (or a finger with "Fingers draw") on the line where room should appear. The first 8 screen pt decide the axis (down/right); a dashed guide and a band show the amount (blue adds, grey removes), nothing moves until the pen lifts. One step, undoable. What lies below (or right of) the line moves, cells before bands, ink with its page; pulling back stops at the first content, so an empty band is all that can be removed. PencilKit's side uses its lasso here.
  - **Drawing** (`PageCache.swift`, `InkView.drawItems`): pages are CoreGraphics bitmaps rendered on a serial background queue (a frame never waits on it), uploaded as mipmapped textures: a base texture of the whole page at a level (the px/pt the zoom needs, rounded up to a power of two, at least 256 px on the long side, at most `min(2048 / long side, 2)` px/pt; a page keeps its level while a higher one renders, and goes down only while the frame's textures plus those on their way would exceed the budget, the finest first, with new pages waiting white meanwhile), plus a sharp texture of the visible part (and an eighth of the view around it, pixel-aligned) when the screen needs more, requested 150 ms after the camera rests. Images use `CGImageSourceCreateThumbnailAtIndex`, capped at 4096 px on the long side (a bigger decode doesn't help the 256 MB budget; slightly soft at extreme zoom). An LRU by bytes (256 MB) evicts what wasn't drawn in the last frame; the worker skips a job whose page a frame finished after it was sent didn't draw. `-labPdfOverview` (60 pages in 6 columns at 11 %, then every page at 100 %, then the overview again): 34 MB resident for the overview, 255 MB after the walk, 253 MB back in the overview, at most 268,430,275 of 268,435,456 bytes at any time (before the levels every visible page had a ~11 MB base: ~640 MB). Items are drawn in the frame's first encoder, below the ink runs, with a white quad for a PDF page.
  - **Measured** (Simulator, Debug, `-labPdfStress`: 20 pages + the stress strokes, 4 s pan/zoom): drawing the items costs 0.02–0.15 ms on the main thread; with pages alone (no strokes) the main thread's median is 0.09 ms and the GPU's 0.11 ms (p95 0.18 ms, at most one frame over 8 ms). With the strokes: main thread median 1.75 ms, p95 2.94 ms, 0–1 frame over 8 ms; GPU median 4.05 ms, 5–24 frames over 8 ms, which the same stress without pages also has (the Simulator's two-pass runs, see above). The rare long main-thread frame is the first one of the pan (drawable wait 2.4–3.4 ms plus a 1.2 ms tile sync). A sharp page part arrives 163–180 ms after a zoom to 400 % (150 ms timer + rendering). The one-pass device path with pages has **not** been run.
  - **Saving**: `ink.items` holds the placements; a PDF from "PDF from Files" is uploaded as a notes-tree file (Unfiled), an image as a plain file, and opened notes fetch the files from `/files/<id>` into `Caches/lab-files`. Checked end to end against a scratch server (`-labPdfDemo -labSave <server>`, `-labOpen <server> -labPdfView`): the iPad, the web viewer (Playwright WebKit) and the reopened iPad show the same pages, image and ink; the 120 pt inserted below page 1 moved page 2 onward, the image and the loose line by exactly 120 pt and left the note above the line.
  - **To try by hand on the iPad** (not run anywhere yet): the Add menu (PDF from notes, PDF from Files, Image, including a HEIC photo, which is re-encoded as JPEG; Image uses the Photos picker only, not Files as the spec had it); the one-pass device path with pages (frame times); how selection, reorder and insert space feel with the Pencil and with fingers.
- Stats ("⋯ › Show stats", top left): Pencil samples/s, touch → screen time (median, p95; `presentedTime − touch.timestamp`, device only: the Simulator SDK has no presented handler) and frames per stroke. "⋯ › Copy pen settings" puts the pen as JSON on the pasteboard.
- Presets (in Pen settings): Default, Ballpoint, Fountain pen, Felt tip, Brush. Settings persist in `UserDefaults` (`inkLab.settings`).
- **Editor layout** (2026-12-04, the start of the note editor; `App/Lab/InkLab.swift`): our engine full screen, PencilKit removed, one top bar in Liquid Glass (bar buttons in ink, `.tint(.primary)`). Left: Close, then undo/redo as a group. Middle (`ToolGroups`, a `.principal` item with `sharedBackgroundVisibility(.hidden)` drawing its own `glassEffect` groups in a `GlassEffectContainer`): pen, eraser, select, insert space (the active one an ink circle), then the active tool's options as a second group that flows in and out: the pen's colours (`InkColors`, shared with the selection menu), the eraser's Strokes/Precise and three sizes, the lasso's Ink / Ink + objects. Right: Add (`+`), save (cloud), `⋯` (open the note, Pen settings, Fingers draw, Show stats, Zoom to 100 %, Copy pen settings, Clear ink… with a confirmation). A glass pill under the bar shows the zoom while zooming, sync results, "Undo"/"Redo" after the tap gestures and what a selection action did ("Copied", "Cut", "Duplicated", "Deleted"). The selection menu sits on interactive `UIGlassEffect` (it answers a press); iPads have no haptics, so the pill is the feedback.
- **A pen per stroke** (2026-12-04): `DocStroke.pen` (an `InkPen`, as stored with every 'cp' stroke) shapes the stroke; `InkDocument.settings` is only the pen of new strokes, so changing the width or any pen setting leaves drawn ink as it was. Cuts, moves, recolours, copies and pastes keep the pen; `load` and opening a note take each stroke's own (the lab no longer adopts the first stroke's pen). The format and the web were already per stroke (`inkPoints()` reads each stroke's `pen`), so nothing changed there.
- **Tap select, copy/paste, tap gestures** (2026-12-04): with the select tool a tap (the Pencil: a lasso under 8 screen pt; a finger: a touch that ends without panning) selects the topmost stroke within 10 screen pt (`InkDocument.stroke(at:radius:)`), else the item under it (a grid page alone, as before), else deselects; "Ink only" applies to the lasso only. With another tool a finger tap still just ends the selection. A finger waiting to be a tap doesn't keep the Pencil out. The selection menu is Cut · Copy · Duplicate · Colour · (Layout) · Delete. A copy is an `InkClip` (CommonplaceKit, tested: 'cp' strokes, the items, the copied box) as JSON on the system pasteboard under `local.commonplace.ink`. A long press (a finger in every tool except the pen while "Fingers draw" is on; the Pencil only with the select tool; never on the selection, so a drag may start with a pause) opens a `UIEditMenuInteraction` with Paste (disabled without a clip). Paste centres the clip on the press point as one undo step and selects it: strokes and images get new ids, the pages of each copied PDF become a new PDF in a free layout (same file and page numbers, slots in their order), ink on a copied page goes with the copy, other ink gets its page decided again; files of a clip from another note are fetched first (`PageCache.has`). A two-finger tap undoes, a three-finger tap redoes (`UITapGestureRecognizer`s on the canvas, fingers only; the tap's touches are cancelled for the ink view).

To judge on the iPad: write the same words on both halves and in Noteful; tune; note the latency bar. Results:

- 2026-12-03, after the frame pacing fix: "everything is perfect", on a par with Noteful and PencilKit. The first version (drawing on every touch event) lagged so much that it was unusable.
- 240 Pencil samples/s; touch → screen median 19.9 ms, p95 20.3 ms (with prediction off, so the stroke shows ~2.4 frames at 120 Hz behind the pen tip, which didn't bother the user).
- The pen that felt right is now `PenSettings()` (preset "Default"): width 2, pressure 0.25, curve 1.5, thinning 0.3, streamline 0.5, **no spline, no prediction, no tapers**. Tapers "snap" on lift (the end taper only exists once the pen is up), but the user doesn't like tapered strokes anyway, so that stays as is.
- Outcome: an own engine is viable; the next steps (pan/zoom, eraser, storing raw-sample strokes in `src/lib/ink.ts` with `InkShape` ported to TS, lasso) wait for the user's go.

Not built (only if the answer is yes): pan/zoom, eraser, lasso, textured inks, storing strokes (a second stroke kind of raw samples in `src/lib/ink.ts` and the web viewer).

## 5. Risks and open points

- **Xcode**: development now happens on a Mac, but only the Command Line Tools are installed. `CommonplaceKit` tests run with them (`cd ios/CommonplaceKit && swift test`, Swift Testing); the app target needs Xcode 26. With Xcode, builds and Simulator runs can be driven from the terminal (`xcodebuild`, `simctl`); Pencil-specific behaviour (pressure, palm, squeeze, hover) is only checked on the iPad.
- **Free Apple ID**: weekly re-install from Xcode; if that gets tiring, a paid account changes nothing in the code.
- **Look on the web** differs from PencilKit (textured pencil, marker blending). If that matters, the fallback is a PNG per tile uploaded by the app beside the vector data.
- **PencilKit limits**: zoom range and re-render behaviour of very large drawings; M0 decides whether one `PKDrawing` per note holds or the visible region has to be windowed.
- **Server must be reachable over HTTPS** (App Transport Security); plain HTTP only works for local-network names with `NSAllowsLocalNetworking`.
- **Tile metadata are `files` docs**, and the web client loads all `files` docs at startup (~150 B each). If that adds up, leave tile metas out of the client load.
- Deleting an ink note leaves its tile and media files in `DATA_DIR/files`, as canvas notes do today (undo on the web needs them); a `scripts/gc-files.ts` can follow if it adds up.

## 6. Verification

- Repo: `nix develop -c bun run check && bun test && bun run build`; Playwright run against a scratch `DATA_DIR` (port ≠ 5199, `127.0.0.1`): fixture ink note renders, pans/zooms, PDF page and embedded md note appear, tree shows the new type, search finds `ink.text`, PATCH with a stale `If-Match` returns 412.
- `CommonplaceKit`: `swift test` (tiles, merge, pdfLayout, model decoding against `tests/fixtures/ink/`), runnable on macOS and NixOS.
- App: `xcodebuild -project ios/Commonplace.xcodeproj -scheme Commonplace -destination 'generic/platform=iOS Simulator' build`.
- iPad (manual, per milestone): pressure/tilt strokes, palm resting while writing, double tap and squeeze, finger pan/zoom during writing, insert PDF + relayout, edit an embedded md note, flight-mode edit then sync, same note open in the browser shows the result after focus.
