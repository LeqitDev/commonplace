// The strokes and items of an ink page and their editing: erasing (whole strokes, or cutting away
// what lies under the eraser), lasso selection, transforms, duplicate, recolour, undo/redo, and
// which page a stroke belongs to. Strokes are values: a change makes a new stroke with a new id, so
// shape caches keyed by id never go stale and undo restores an older array. The ink lab's Metal
// view draws what this holds. Placing, laying out, moving and deleting items: InkDocument+Items.swift.
import Foundation

/// `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`, as CGAffineTransform and the format's `t`.
public struct Affine: Equatable, Sendable, Codable {
	public var a: Float, b: Float, c: Float, d: Float, tx: Float, ty: Float

	public init(a: Float, b: Float, c: Float, d: Float, tx: Float, ty: Float) {
		(self.a, self.b, self.c, self.d, self.tx, self.ty) = (a, b, c, d, tx, ty)
	}

	public static let identity = Affine(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

	public static func translate(_ v: SIMD2<Float>) -> Affine { Affine(a: 1, b: 0, c: 0, d: 1, tx: v.x, ty: v.y) }

	public static func scale(_ s: Float, about p: SIMD2<Float>) -> Affine {
		Affine(a: s, b: 0, c: 0, d: s, tx: p.x - s * p.x, ty: p.y - s * p.y)
	}

	public static func rotate(_ angle: Float, about p: SIMD2<Float>) -> Affine {
		let (cs, sn) = (cos(angle), sin(angle))
		return Affine(a: cs, b: sn, c: -sn, d: cs, tx: p.x - cs * p.x + sn * p.y, ty: p.y - sn * p.x - cs * p.y)
	}

	public func apply(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty) }

	/// First `self`, then `o`.
	public func then(_ o: Affine) -> Affine {
		Affine(
			a: o.a * a + o.c * b, b: o.b * a + o.d * b, c: o.a * c + o.c * d, d: o.b * c + o.d * d,
			tx: o.a * tx + o.c * ty + o.tx, ty: o.b * tx + o.d * ty + o.ty)
	}

	public var inverse: Affine {
		let det = a * d - b * c
		let (ia, ib, ic, id) = (d / det, -b / det, -c / det, a / det)
		return Affine(a: ia, b: ib, c: ic, d: id, tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
	}

	/// How much lengths grow (√|det|): line widths follow it.
	public var scale: Float { abs(a * d - b * c).squareRoot() }
}

public enum InkGeometry {
	/// Distance from `p` to the segment `a`–`b`, and where along it the nearest point lies (0…1).
	public static func distance(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> (d: Float, h: Float) {
		let pa = p - a, ba = b - a
		let bb = (ba * ba).sum()
		let h = bb > 0 ? min(max((pa * ba).sum() / bb, 0), 1) : 0
		let v = pa - ba * h
		return ((v * v).sum().squareRoot(), h)
	}

	/// Even-odd rule.
	public static func inside(_ p: SIMD2<Float>, _ polygon: [SIMD2<Float>]) -> Bool {
		var inside = false
		var j = polygon.count - 1
		for i in polygon.indices {
			let (a, b) = (polygon[i], polygon[j])
			if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
			j = i
		}
		return inside
	}

	/// Whether a circle touches a stroke drawn as capsules between `pts`.
	public static func touches(_ pts: [InkPoint], _ p: SIMD2<Float>, _ radius: Float) -> Bool {
		guard let first = pts.first else { return false }
		if pts.count == 1 { return ((first.p - p) * (first.p - p)).sum().squareRoot() <= radius + first.r }
		for i in 1..<pts.count {
			let (d, h) = distance(p, pts[i - 1].p, pts[i].p)
			if d <= radius + pts[i - 1].r + (pts[i].r - pts[i - 1].r) * h { return true }
		}
		return false
	}
}

public struct DocStroke: Equatable, Sendable {
	public let id: Int
	/// Raw samples, before `t`.
	public var samples: [InkSample]
	public var t: Affine
	/// RGBA, 0…1.
	public var color: [Float]
	/// How the samples become the stroke: its own, so a later change of the pen leaves it as drawn.
	public var pen: InkPen
	/// Drawing order: a stroke with a higher `z` lies on top. A new stroke or a copy gets the next
	/// one; a moved, recoloured or cut stroke keeps its own. Saved with the stroke, so the order
	/// survives (the array is always in `z` order).
	public var z: Int = 0
	/// The PDF page item the stroke belongs to, nil = free.
	public var on: String? = nil
}

public struct InkBox: Equatable, Sendable {
	public var lo: SIMD2<Float>
	public var hi: SIMD2<Float>

	public init(lo: SIMD2<Float>, hi: SIMD2<Float>) {
		self.lo = lo
		self.hi = hi
	}

	// scalar on purpose: generic SIMD comparisons are very slow in Debug builds
	public func intersects(_ o: InkBox) -> Bool { lo.x <= o.hi.x && lo.y <= o.hi.y && hi.x >= o.lo.x && hi.y >= o.lo.y }
	public func grown(_ r: Float) -> InkBox { InkBox(lo: lo - r, hi: hi + r) }
}

extension InkItem {
	/// The placement, if the item is a PDF page (setting it changes only a PDF page's placement).
	public internal(set) var pdf: PdfPlacement? {
		get {
			if case .pdf(_, let p) = content { return p }
			return nil
		}
		set {
			if case .pdf(let f, _) = content, let p = newValue { content = .pdf(fileId: f, pdf: p) }
		}
	}
}

/// The box around points (scalar on purpose: generic SIMD comparisons are very slow in Debug builds).
func bounds(_ points: [SIMD2<Float>]) -> InkBox {
	var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
	for p in points {
		if p.x < lo.x { lo.x = p.x }
		if p.y < lo.y { lo.y = p.y }
		if p.x > hi.x { hi.x = p.x }
		if p.y > hi.y { hi.y = p.y }
	}
	return InkBox(lo: lo, hi: hi)
}

public final class InkDocument {
	/// In drawing order.
	public internal(set) var strokes: [DocStroke] = [] {
		didSet { layout += 1 }
	}
	/// Placed items (PDF pages, images, …), bottom first.
	public internal(set) var items: [InkItem] = [] {
		didSet { version += 1 }
	}
	/// Bumped by every change of `strokes` (position and grid catch up lazily).
	private var layout = 0
	/// Bumped by every change except `add` (which only appends).
	public private(set) var version = 0
	/// The pen of new strokes (every stroke keeps its own, `DocStroke.pen`).
	public var settings: PenSettings

	var shapes: [Int: [InkPoint]] = [:]
	private var boxes: [Int: InkBox] = [:]
	/// A history step: strokes and items together.
	private struct Snapshot {
		var strokes: [DocStroke]
		var items: [InkItem]
	}
	private var undoStack: [Snapshot] = []
	private var redoStack: [Snapshot] = []
	private var gestureStart: Snapshot?
	private var gestureChanged = false
	private var nextId = 1
	private var nextZ = 0

	// where strokes are: id → index, and a grid of 256 pt cells → ids (may hold ids that are
	// gone or moved; hits are checked exactly), so the eraser looks only at strokes near it
	private struct Cell: Hashable {
		var x: Int
		var y: Int
	}
	private static let cell: Float = 256
	private var position: [Int: Int] = [:]
	private var positionLayout = -1
	private var grid: [Cell: [Int]] = [:]
	private var gridded: Set<Int> = []

	private func cells(_ b: InkBox) -> [Cell] {
		let x0 = Int((b.lo.x / Self.cell).rounded(.down)), x1 = Int((b.hi.x / Self.cell).rounded(.down))
		let y0 = Int((b.lo.y / Self.cell).rounded(.down)), y1 = Int((b.hi.y / Self.cell).rounded(.down))
		guard x1 >= x0, y1 >= y0, (x1 - x0 + 1) * (y1 - y0 + 1) < 4096 else { return [] }
		return (y0...y1).flatMap { y in (x0...x1).map { Cell(x: $0, y: y) } }
	}

	private func index() {
		guard positionLayout != layout else { return }
		positionLayout = layout
		position = Dictionary(uniqueKeysWithValues: strokes.enumerated().map { ($1.id, $0) })
		// mostly stale: start the grid over
		if gridded.count > 2 * strokes.count + 64 {
			grid = [:]
			gridded = []
		}
		for st in strokes where !gridded.contains(st.id) {
			gridded.insert(st.id)
			let b = box(st.id)
			let cs = cells(b)
			if cs.isEmpty && b.lo.x <= b.hi.x {
				grid[Cell(x: .min, y: .min), default: []].append(st.id)  // too big for cells: always a candidate
			}
			for c in cs { grid[c, default: []].append(st.id) }
		}
	}

	/// Indexes (ascending) of strokes whose box may meet `b`.
	private func near(_ b: InkBox) -> [Int] {
		index()
		var found = Set<Int>()
		for c in cells(b) + [Cell(x: .min, y: .min)] {
			for id in grid[c] ?? [] { if let i = position[id] { found.insert(i) } }
		}
		return found.sorted()
	}

	public init(settings: PenSettings = PenSettings()) { self.settings = settings }

	public var canUndo: Bool { !undoStack.isEmpty }
	public var canRedo: Bool { !redoStack.isEmpty }

	public func index(of id: Int) -> Int? {
		index()
		return position[id]
	}

	/// The finished stroke as circles in document points (`t` applied, radius scaled with it).
	public func shape(_ id: Int) -> [InkPoint] {
		if let s = shapes[id] { return s }
		guard let i = index(of: id) else { return [] }
		return shape(of: strokes[i])
	}

	/// `shape(_:)` of a stroke that may not be in `strokes` yet.
	func shape(of st: DocStroke) -> [InkPoint] {
		if let s = shapes[st.id] { return s }
		let k = st.t.scale
		let s = InkShape.points(st.samples, settings: st.pen.settings, final: true).map { InkPoint(st.t.apply($0.p), $0.r * k) }
		shapes[st.id] = s
		return s
	}

	public func box(_ id: Int) -> InkBox {
		if let b = boxes[id] { return b }
		let b = Self.box(shape(id))
		boxes[id] = b
		return b
	}

	/// `box(_:)` of a stroke that may not be in `strokes` yet (and without the position index, which
	/// a change to `strokes` rebuilds).
	func box(of st: DocStroke) -> InkBox {
		if let b = boxes[st.id] { return b }
		let b = Self.box(shape(of: st))
		boxes[st.id] = b
		return b
	}

	/// Scalar on purpose: generic SIMD comparisons are very slow in Debug builds.
	private static func box(_ shape: [InkPoint]) -> InkBox {
		var b = InkBox(lo: SIMD2(repeating: .infinity), hi: SIMD2(repeating: -.infinity))
		for p in shape {
			b.lo.x = min(b.lo.x, p.p.x - p.r)
			b.lo.y = min(b.lo.y, p.p.y - p.r)
			b.hi.x = max(b.hi.x, p.p.x + p.r)
			b.hi.y = max(b.hi.y, p.p.y + p.r)
		}
		return b
	}

	/// The box around several strokes.
	public func box(_ ids: [Int]) -> InkBox? {
		guard !ids.isEmpty else { return nil }
		var b = InkBox(lo: SIMD2(repeating: .infinity), hi: SIMD2(repeating: -.infinity))
		for id in ids {
			let s = box(id)
			b.lo = pointwiseMin(b.lo, s.lo)
			b.hi = pointwiseMax(b.hi, s.hi)
		}
		return b
	}

	// MARK: items and pages

	/// A PDF's pages in layout order.
	public func pages(_ gid: String) -> [InkItem] {
		items.filter { $0.pdf?.gid == gid }.sorted { $0.pdf!.order < $1.pdf!.order }
	}

	public func rect(_ item: InkItem) -> InkBox {
		InkBox(lo: SIMD2(Float(item.x), Float(item.y)), hi: SIMD2(Float(item.x + item.w), Float(item.y + item.h)))
	}

	/// The item the points belong to (spec "Page region"): an item holding at least half of them,
	/// the topmost first; else the region of a grid PDF's page: first its cell (every grid before
	/// any band, so a grid's gutters stay its own beside another grid), then with `beside` its row's
	/// band beyond the grid; the PDF placed last first; else nil. Items in `except` don't count.
	public func owner(of points: [SIMD2<Float>], except: Set<String> = []) -> String? {
		owner(of: points, except: except, regions: gridRegions())
	}

	/// `owner(of:except:)` with the grid regions built once (`gridRegions()`) for many strokes.
	func owner(of points: [SIMD2<Float>], except: Set<String> = [], regions: [Region]) -> String? {
		guard !points.isEmpty else { return nil }
		let bb = bounds(points)
		func most(_ inside: (SIMD2<Float>) -> Bool) -> Bool {
			var n = 0
			for p in points where inside(p) { n += 1 }
			return n * 2 >= points.count
		}
		for item in items.reversed() where !except.contains(item.id) {
			let b = rect(item)
			guard b.intersects(bb) else { continue }
			// scalar on purpose: generic SIMD comparisons are very slow in Debug builds
			if most({ $0.x >= b.lo.x && $0.x <= b.hi.x && $0.y >= b.lo.y && $0.y <= b.hi.y }) { return item.id }
		}
		for r in regions where !except.contains(r.id) && r.cell.intersects(bb) && most(r.inCell) { return r.id }
		for r in regions where r.band != nil && !except.contains(r.id) && r.reaches(bb) && most(r.holds) { return r.id }
		return nil
	}

	/// The regions of every grid PDF (not free ones), the PDF placed last first, each one's last
	/// page first.
	func gridRegions() -> [Region] {
		var gids: [String] = []
		for item in items.reversed() {
			if let p = item.pdf, p.layout.layout != .free, !gids.contains(p.gid) { gids.append(p.gid) }
		}
		return gids.flatMap { regions($0).reversed() }
	}

	/// Where ink counts as being on a grid PDF's page, in layout order.
	struct Region {
		var id: String
		var cell: InkBox
		/// With `beside`: the row's band, from `cell`'s along-flow range; `first`/`last` own the part
		/// before/after the grid across the flow.
		var band: InkBox?
		var transposed: Bool
		var first: Bool
		var last: Bool

		func inCell(_ p: SIMD2<Float>) -> Bool {
			p.x >= cell.lo.x && p.x <= cell.hi.x && p.y >= cell.lo.y && p.y <= cell.hi.y
		}

		func holds(_ p: SIMD2<Float>) -> Bool {
			if inCell(p) { return true }
			guard let b = band else { return false }
			let (u, v) = transposed ? (p.y, p.x) : (p.x, p.y)
			let (u0, u1, v0, v1) = transposed ? (b.lo.y, b.hi.y, b.lo.x, b.hi.x) : (b.lo.x, b.hi.x, b.lo.y, b.hi.y)
			return v >= v0 && v <= v1 && ((first && u < u0) || (last && u > u1))
		}

		/// Whether points within `bb` may lie in the region.
		func reaches(_ bb: InkBox) -> Bool {
			if cell.intersects(bb) { return true }
			guard let b = band else { return false }
			let (u0, u1, v0, v1) = transposed ? (bb.lo.y, bb.hi.y, bb.lo.x, bb.hi.x) : (bb.lo.x, bb.hi.x, bb.lo.y, bb.hi.y)
			let (bu0, bu1, bv0, bv1) = transposed ? (b.lo.y, b.hi.y, b.lo.x, b.hi.x) : (b.lo.x, b.hi.x, b.lo.y, b.hi.y)
			return v0 <= bv1 && v1 >= bv0 && ((first && u0 < bu0) || (last && u1 > bu1))
		}
	}

	/// The grid input of pages (in slot order).
	func gridPages(_ pages: [InkItem]) -> [GridPage] {
		pages.map { GridPage(w: $0.pdf!.w, h: $0.pdf!.h, alone: $0.pdf!.alone ?? false, space: $0.pdf!.space ?? 0) }
	}

	/// A PDF's page regions in layout order; `beside` overrides the layout's, and `as` gives the
	/// regions the pages would have in another layout at the same origin.
	func regions(_ gid: String, beside: Bool? = nil, as other: PdfLayout? = nil) -> [Region] {
		let pages = pages(gid)
		guard let first = pages.first, let placed = first.pdf?.layout else { return [] }
		let layout = other ?? placed
		let grid = gridPages(pages)
		// the group's origin, from where its first page sits
		let r0 = placed.gridRects(grid)[0]
		let (ox, oy) = (first.x - r0.x, first.y - r0.y)
		func box(_ r: PageRect) -> InkBox {
			InkBox(lo: SIMD2(Float(ox + r.x), Float(oy + r.y)), hi: SIMD2(Float(ox + r.x + r.width), Float(oy + r.y + r.height)))
		}
		let cells = layout.gridCells(grid)
		let transposed = layout.layout == .row || (layout.layout == .grid && layout.cols == nil && layout.rows != nil)
		let besideOn = beside ?? layout.besideOn
		return cells.indices.map { i in
			let c = cells[i]
			return Region(
				id: pages[i].id, cell: box(c.cell), band: besideOn ? box(c.band) : nil, transposed: transposed,
				first: i == 0 || cells[i - 1].line != c.line, last: i == cells.count - 1 || cells[i + 1].line != c.line)
		}
	}

	func owner(of st: DocStroke, regions: [Region]) -> String? { owner(of: shape(of: st).map(\.p), regions: regions) }

	// MARK: undo

	private var snapshot: Snapshot { Snapshot(strokes: strokes, items: items) }

	private func restore(_ s: Snapshot) {
		strokes = s.strokes
		items = s.items
	}

	/// Everything until `endGesture()` is one undo step, if it changed anything.
	public func beginGesture() {
		gestureStart = snapshot
		gestureChanged = false
	}

	public func endGesture() {
		if let start = gestureStart, gestureChanged {
			undoStack.append(start)
			if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
			redoStack = []
		}
		gestureStart = nil
	}

	/// Undo steps kept (each is a copy of the stroke and item lists; the strokes' samples are shared).
	public static let undoLimit = 100

	func change(bump: Bool = true, _ body: () -> Void) {
		if gestureStart == nil {
			undoStack.append(snapshot)
			if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
			redoStack = []
		} else {
			gestureChanged = true
		}
		body()
		if bump { version += 1 }
	}

	@discardableResult
	public func undo() -> Bool {
		guard let prev = undoStack.popLast() else { return false }
		redoStack.append(snapshot)
		restore(prev)
		version += 1
		return true
	}

	@discardableResult
	public func redo() -> Bool {
		guard let next = redoStack.popLast() else { return false }
		undoStack.append(snapshot)
		restore(next)
		version += 1
		return true
	}

	// MARK: editing

	func newId() -> Int {
		defer { nextId += 1 }
		return nextId
	}

	func newZ() -> Int {
		defer { nextZ += 1 }
		return nextZ
	}

	@discardableResult
	public func add(_ samples: [InkSample], color: [Float], t: Affine = .identity) -> Int {
		var st = DocStroke(id: newId(), samples: samples, t: t, color: color, pen: InkPen(settings), z: newZ())
		st.on = owner(of: st, regions: gridRegions())
		change(bump: false) { strokes.append(st) }
		return st.id
	}

	/// Several strokes as one undo step.
	@discardableResult
	public func add(all list: [(samples: [InkSample], color: [Float])]) -> [Int] {
		var ids: [Int] = []
		let regions = gridRegions()
		let pen = InkPen(settings)
		change(bump: false) {
			for (samples, color) in list {
				var st = DocStroke(id: newId(), samples: samples, t: .identity, color: color, pen: pen, z: newZ())
				st.on = owner(of: st, regions: regions)
				strokes.append(st)
				ids.append(st.id)
			}
		}
		return ids
	}

	/// Replaces everything with stored strokes and items (opening a note), strokes in `z` order
	/// (strokes without one keep their place after the one before), each with its pen (nil: the
	/// current one): not an undo step, history cleared.
	public func load(
		_ list: [(samples: [InkSample], t: Affine, color: [Float], pen: InkPen?, z: Int?, on: String?)], items: [InkItem] = []
	) {
		var z = -1
		let placed = list.enumerated().map { i, s in
			z = s.z ?? (z + 1)
			return (i: i, z: z, s: s)
		}
		strokes = placed.sorted { ($0.z, $0.i) < ($1.z, $1.i) }.map {
			DocStroke(id: newId(), samples: $0.s.samples, t: $0.s.t, color: $0.s.color, pen: $0.s.pen ?? InkPen(settings), z: $0.z, on: $0.s.on)
		}
		self.items = items
		nextZ = (strokes.map(\.z).max() ?? -1) + 1
		undoStack = []
		redoStack = []
		version += 1
	}

	public func clear() {
		guard !strokes.isEmpty else { return }
		change { strokes = [] }
	}

	/// The Pencil's final force for a sample (not an undo step). True if the stroke exists.
	@discardableResult
	public func setForce(_ id: Int, _ i: Int, _ force: Float) -> Bool {
		guard let k = index(of: id), i < strokes[k].samples.count else { return false }
		strokes[k].samples[i].force = force
		shapes[id] = nil
		boxes[id] = nil
		gridded.remove(id)  // its box may have grown: listed again
		return true
	}

	private func hit(_ p: SIMD2<Float>, _ radius: Float) -> [Int] {
		let probe = InkBox(lo: p, hi: p).grown(radius)
		return near(probe).filter { i in
			let id = strokes[i].id
			return box(id).intersects(probe) && InkGeometry.touches(shape(id), p, radius)
		}
	}

	/// The topmost stroke the circle touches (a tap with the select tool).
	public func stroke(at p: SIMD2<Float>, radius: Float) -> Int? {
		hit(p, radius).max().map { strokes[$0].id }
	}

	/// Stroke eraser: removes every stroke the circle touches.
	@discardableResult
	public func eraseStrokes(at p: SIMD2<Float>, radius: Float) -> Bool {
		let hits = Set(hit(p, radius))
		guard !hits.isEmpty else { return false }
		change { strokes = strokes.enumerated().filter { !hits.contains($0.offset) }.map(\.element) }
		return true
	}

	/// Precise eraser: removes the samples under the circle and splits the strokes there. The new
	/// ends lie on the smoothed line (a piece starting there continues smoothing exactly as before),
	/// so the ink that stays doesn't move.
	@discardableResult
	public func eraseCut(at p: SIMD2<Float>, radius: Float) -> Bool {
		var replaced: [Int: [DocStroke]] = [:]
		for i in hit(p, radius) {
			let st = strokes[i]
			let k = st.t.scale
			let tr = InkShape.trace(st.samples, settings: st.pen.settings)
			let pos = tr.map { st.t.apply($0.p) }
			var keep = tr.indices.map { j in
				let v = pos[j] - p
				return (v * v).sum().squareRoot() > radius + tr[j].r * k
			}
			// samples far apart: drop the nearer end of a piece the circle crosses
			for j in 1..<max(tr.count, 1) where keep[j - 1] && keep[j] {
				let (d, h) = InkGeometry.distance(p, pos[j - 1], pos[j])
				if d <= radius + (tr[j - 1].r + (tr[j].r - tr[j - 1].r) * h) * k { keep[h < 0.5 ? j - 1 : j] = false }
			}
			// the circle only touches the raw end beyond the smoothed line: drop the nearest sample
			if !keep.contains(false), let j = pos.indices.min(by: { ((pos[$0] - p) * (pos[$0] - p)).sum() < ((pos[$1] - p) * (pos[$1] - p)).sum() }) {
				keep[j] = false
			}
			var pieces: [DocStroke] = []
			var run: [InkSample] = []
			/// A piece's ends at a cut sit on the smoothed line (a stroke's own end is its raw sample).
			func smoothed(_ j: Int) -> InkSample {
				var x = st.samples[j]
				x.p = tr[j].p
				x.force = tr[j].force
				return x
			}
			for j in st.samples.indices {
				if keep[j] {
					run.append(run.isEmpty && j > 0 ? smoothed(j) : st.samples[j])
				} else if !run.isEmpty {
					run[run.count - 1] = smoothed(j - 1)
					pieces.append(DocStroke(id: newId(), samples: run, t: st.t, color: st.color, pen: st.pen, z: st.z, on: st.on))
					run = []
				}
			}
			if !run.isEmpty { pieces.append(DocStroke(id: newId(), samples: run, t: st.t, color: st.color, pen: st.pen, z: st.z, on: st.on)) }
			replaced[i] = pieces
		}
		guard !replaced.isEmpty else { return false }
		change {
			var out: [DocStroke] = []
			for (i, st) in strokes.enumerated() { out += replaced[i] ?? [st] }
			strokes = out
		}
		return true
	}

	/// Strokes with at least half their points inside the lasso.
	public func select(lasso: [SIMD2<Float>]) -> [Int] {
		guard lasso.count > 2 else { return [] }
		var lb = InkBox(lo: SIMD2(repeating: .infinity), hi: SIMD2(repeating: -.infinity))
		for p in lasso {
			lb.lo = pointwiseMin(lb.lo, p)
			lb.hi = pointwiseMax(lb.hi, p)
		}
		return strokes.compactMap { st in
			guard box(st.id).intersects(lb) else { return nil }
			let pts = shape(st.id)
			let inside = pts.filter { InkGeometry.inside($0.p, lasso) }.count
			return !pts.isEmpty && inside * 2 >= pts.count ? st.id : nil
		}
	}

	/// New strokes (new ids) from `ids` changed by `make` (not in shape), in place.
	private func replace(_ ids: [Int], _ make: (DocStroke, Int) -> DocStroke) -> [Int] {
		let want = Set(ids)
		var out: [Int] = []
		change {
			for i in strokes.indices where want.contains(strokes[i].id) {
				let old = strokes[i]
				let new = make(old, newId())
				shapes[new.id] = shapes[old.id]
				strokes[i] = new
				out.append(new.id)
			}
		}
		return out
	}

	public func recolor(_ ids: [Int], _ color: [Float]) -> [Int] {
		replace(ids) { st, id in DocStroke(id: id, samples: st.samples, t: st.t, color: color, pen: st.pen, z: st.z, on: st.on) }
	}

	/// Copies on top, moved by `offset`.
	public func duplicate(_ ids: [Int], offset: SIMD2<Float>) -> [Int] {
		let want = Set(ids)
		let m = Affine.translate(offset)
		var out: [Int] = []
		let regions = gridRegions()
		change {
			for st in strokes where want.contains(st.id) {
				var copy = DocStroke(id: newId(), samples: st.samples, t: st.t.then(m), color: st.color, pen: st.pen, z: newZ())
				if let s = shapes[st.id] { shapes[copy.id] = s.map { InkPoint(m.apply($0.p), $0.r) } }
				copy.on = owner(of: copy, regions: regions)
				strokes.append(copy)
				out.append(copy.id)
			}
		}
		return out
	}
}
