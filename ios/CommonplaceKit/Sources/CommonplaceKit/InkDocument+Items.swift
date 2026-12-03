// Item operations of an ink document: placing PDFs and images, a PDF's layout (re-layout, reorder,
// own rows), moving and deleting items with their ink, and hit tests. Each public operation is one
// undo step (inside a gesture, part of it). Ink attached to a page (`on`) follows it: by the affine
// from the page's old rect to its new one, and strokes of pages that didn't move keep their ids.
import Foundation

extension InkDocument {
	// MARK: placing

	/// A PDF as a one-column grid whose top-left is `origin`, its pages in page order, on top of the
	/// other items. Returns the group id; the pages' item ids are "<gid>.<page>".
	@discardableResult
	public func placePdf(fileId: String, pages: [(w: Double, h: Double)], at origin: SIMD2<Float>) -> String {
		let gid = UUID().uuidString
		let layout = PdfLayout.grid()
		let rects = layout.gridRects(pages.map { GridPage(w: $0.w, h: $0.h, alone: false, space: 0) })
		let (ox, oy) = (Double(origin.x), Double(origin.y))
		let placed = rects.enumerated().map { i, r in
			InkItem(
				id: "\(gid).\(i)", x: ox + r.x, y: oy + r.y, w: r.width, h: r.height,
				content: .pdf(fileId: fileId, pdf: PdfPlacement(gid: gid, page: i, w: pages[i].w, h: pages[i].h, layout: layout, slot: i)))
		}
		if !placed.isEmpty { change { items += placed } }
		return gid
	}

	/// An image with its top-left at `origin`, on top of the other items. Returns its id.
	@discardableResult
	public func placeImage(fileId: String, w: Double, h: Double, at origin: SIMD2<Float>) -> String {
		let item = InkItem(id: UUID().uuidString, x: Double(origin.x), y: Double(origin.y), w: w, h: h, content: .image(fileId: fileId))
		change { items.append(item) }
		return item.id
	}

	// MARK: a PDF's layout

	/// Grid → free keeps the positions, → grid lays the pages out again. Switching `beside` (in a
	/// laid-out PDF) decides again which page the strokes of the PDF's pages and of its bands
	/// belong to.
	public func setLayout(_ gid: String, _ layout: PdfLayout) {
		guard let was = pages(gid).first?.pdf?.layout, was != layout else { return }
		change {
			relayout(gid) { pages, _ in
				for i in pages.indices { pages[i].pdf?.layout = layout }
			}
			if layout.layout != .free && was.besideOn != layout.besideOn { reown(gid) }
		}
	}

	/// Moves a page of a laid-out PDF to another slot; the slots are numbered 0..<n again.
	public func reorder(_ page: String, toSlot slot: Int) {
		guard let gid = laidOut(page) else { return }
		let ids = pages(gid).map(\.id)
		guard let from = ids.firstIndex(of: page) else { return }
		let to = min(max(slot, 0), ids.count - 1)
		guard from != to else { return }
		change {
			relayout(gid) { pages, _ in pages.insert(pages.remove(at: from), at: to) }
		}
	}

	/// Whether a page sits in a row of its own.
	public func setAlone(_ page: String, _ on: Bool) {
		guard let item = items.first(where: { $0.id == page }), let gid = item.pdf?.gid, (item.pdf?.alone ?? false) != on else { return }
		change {
			relayout(gid) { pages, _ in
				for i in pages.indices where pages[i].id == page { pages[i].pdf?.alone = on ? true : nil }
			}
		}
	}

	/// The slot of `page`'s PDF whose cell centre is nearest to `p` (where a dragged page drops).
	public func slot(for page: String, at p: SIMD2<Float>) -> Int {
		guard let gid = items.first(where: { $0.id == page })?.pdf?.gid else { return 0 }
		var best = (slot: 0, d: Float.infinity)
		for (i, r) in regions(gid).enumerated() {
			let (dx, dy) = ((r.cell.lo.x + r.cell.hi.x) / 2 - p.x, (r.cell.lo.y + r.cell.hi.y) / 2 - p.y)
			let d = dx * dx + dy * dy
			if d < best.d { best = (i, d) }
		}
		return best.slot
	}

	// MARK: moving and deleting

	/// Moves the strokes `ids` and the items `items` (free pages and images: translate and uniform
	/// scale of their rect; a page of a laid-out PDF moves the whole PDF: its origin mapped by `m`,
	/// `layout.scale` times `m.scale`), and every stroke attached to a moved item, each once. Strokes
	/// of `ids` not attached to a moved item are moved by `m` and their page decided again. Returns
	/// the new ids of all moved strokes, in drawing order.
	public func transform(_ ids: [Int], items moved: [String] = [], by m: Affine) -> [Int] {
		let wanted = Set(moved)
		var gids: [String] = []  // laid-out PDFs, moved whole
		var free: [String] = []  // free pages, images, …
		var attached: Set<String> = []
		for item in items where wanted.contains(item.id) {
			if let p = item.pdf, p.layout.layout != .free {
				if !gids.contains(p.gid) {
					gids.append(p.gid)
					attached.formUnion(pages(p.gid).map(\.id))
				}
			} else {
				free.append(item.id)
				attached.insert(item.id)
			}
		}
		let want = Set(ids)
		let loose = strokes.filter { want.contains($0.id) && !($0.on.map { attached.contains($0) } ?? false) }.map(\.id)
		guard !loose.isEmpty || !attached.isEmpty else { return [] }
		let s = Double(m.scale)
		var out: [Int] = []
		change {
			for gid in gids {
				out += relayout(gid) { pages, origin in
					origin = Self.apply(m, origin)
					for i in pages.indices { pages[i].pdf?.layout.scale *= s }
				}
			}
			var follow: [String: Affine] = [:]
			let only = Set(free)
			for i in items.indices where only.contains(items[i].id) {
				let old = items[i]
				let lo = Self.apply(m, SIMD2(old.x, old.y))
				(items[i].x, items[i].y, items[i].w, items[i].h) = (lo.x, lo.y, old.w * s, old.h * s)
				if let f = Self.fit(old, items[i]) { follow[old.id] = f }
			}
			out += self.follow(follow)
			out += move(Dictionary(uniqueKeysWithValues: loose.map { ($0, m) }), reown: Set(loose))
		}
		let done = Set(out)
		return strokes.filter { done.contains($0.id) }.map(\.id)
	}

	/// Deletes the strokes `ids`, the items `items` and every stroke attached to them. A laid-out
	/// PDF's remaining pages close up.
	public func delete(_ ids: [Int], items gone: [String] = []) {
		let ids = Set(ids), gone = Set(gone)
		func dropped(_ st: DocStroke) -> Bool { ids.contains(st.id) || (st.on.map { gone.contains($0) } ?? false) }
		guard strokes.contains(where: dropped) || items.contains(where: { gone.contains($0.id) }) else { return }
		change {
			strokes.removeAll(where: dropped)
			var gids: [String] = []
			for item in items where gone.contains(item.id) {
				if let gid = item.pdf?.gid, !gids.contains(gid) { gids.append(gid) }
			}
			for gid in gids { relayout(gid) { pages, _ in pages.removeAll { gone.contains($0.id) } } }
			items.removeAll { gone.contains($0.id) }
		}
	}

	// MARK: hit tests

	/// The topmost item under `p`.
	public func item(at p: SIMD2<Float>) -> String? {
		items.last { item in
			let b = rect(item)
			return p.x >= b.lo.x && p.x <= b.hi.x && p.y >= b.lo.y && p.y <= b.hi.y
		}?.id
	}

	/// Items with at least half of an 8 × 8 grid of points over their rect inside the lasso.
	public func selectItems(lasso: [SIMD2<Float>]) -> [String] {
		guard lasso.count > 2 else { return [] }
		let lb = bounds(lasso)
		return items.compactMap { item in
			let b = rect(item)
			guard b.intersects(lb) else { return nil }
			let (w, h) = (b.hi.x - b.lo.x, b.hi.y - b.lo.y)
			var n = 0
			for j in 0..<8 {
				for i in 0..<8 where InkGeometry.inside(SIMD2(b.lo.x + w * (Float(i) + 0.5) / 8, b.lo.y + h * (Float(j) + 0.5) / 8), lasso) {
					n += 1
				}
			}
			return n >= 32 ? item.id : nil
		}
	}

	// MARK: re-layout

	/// Lays a PDF out again after `edit` changed its pages or its origin (call inside `change`).
	/// `pages` come in slot order and their order afterwards is the slots (numbered 0..<n again);
	/// pages removed from it leave the document (their ink stays: delete it first). `origin` is the
	/// group's top-left (for a free PDF the pages' top-left corner). A laid-out PDF is placed again
	/// from its layout at the origin; a free one keeps its positions. Each page whose rect changed
	/// takes its strokes (`on` == page) along by the affine from its old rect to its new one; other
	/// strokes keep their ids. Returns the new ids of the moved strokes.
	@discardableResult
	func relayout(_ gid: String, _ edit: (_ pages: inout [InkItem], _ origin: inout SIMD2<Double>) -> Void) -> [Int] {
		let old = pages(gid)
		var origin = origin(old)
		var new = old
		edit(&new, &origin)
		for i in new.indices { new[i].pdf?.slot = i }
		if let layout = new.first?.pdf?.layout, layout.layout != .free {
			let rects = layout.gridRects(gridPages(new))
			for i in new.indices {
				let r = rects[i]
				let (x, y) = (origin.x + r.x, origin.y + r.y)
				// a page that stays keeps its numbers exactly (the origin comes back with rounding)
				func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }
				if !(same(new[i].x, x) && same(new[i].y, y) && same(new[i].w, r.width) && same(new[i].h, r.height)) {
					(new[i].x, new[i].y, new[i].w, new[i].h) = (x, y, r.width, r.height)
				}
			}
		}
		let now = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) })
		items = items.compactMap { $0.pdf?.gid == gid ? now[$0.id] : $0 }
		var moves: [String: Affine] = [:]
		for page in old {
			if let n = now[page.id], let m = Self.fit(page, n) { moves[page.id] = m }
		}
		return follow(moves)
	}

	/// A PDF's top-left: a laid-out one's from its first page and the layout's offset for it, a free
	/// one's the corner of its pages.
	private func origin(_ pages: [InkItem]) -> SIMD2<Double> {
		guard let first = pages.first, let layout = first.pdf?.layout else { return .zero }
		if layout.layout == .free { return SIMD2(pages.map(\.x).min()!, pages.map(\.y).min()!) }
		let r0 = layout.gridRects(gridPages(pages))[0]
		return SIMD2(first.x - r0.x, first.y - r0.y)
	}

	/// The page of a laid-out (not free) PDF.
	private func laidOut(_ page: String) -> String? {
		guard let p = items.first(where: { $0.id == page })?.pdf, p.layout.layout != .free else { return nil }
		return p.gid
	}

	/// Translate plus uniform scale from one rect to another, nil when it didn't change.
	private static func fit(_ a: InkItem, _ b: InkItem) -> Affine? {
		guard (a.x, a.y, a.w, a.h) != (b.x, b.y, b.w, b.h) else { return nil }
		let s = a.w > 0 ? b.w / a.w : 1
		return Affine(a: Float(s), b: 0, c: 0, d: Float(s), tx: Float(b.x - s * a.x), ty: Float(b.y - s * a.y))
	}

	/// `m` applied to a point in doubles.
	private static func apply(_ m: Affine, _ p: SIMD2<Double>) -> SIMD2<Double> {
		SIMD2(
			Double(m.a) * p.x + Double(m.c) * p.y + Double(m.tx),
			Double(m.b) * p.x + Double(m.d) * p.y + Double(m.ty))
	}

	/// Moves the strokes attached to the items in `moves` by their item's affine (inside `change`).
	private func follow(_ moves: [String: Affine]) -> [Int] {
		guard !moves.isEmpty else { return [] }
		var plan: [Int: Affine] = [:]
		for st in strokes {
			if let on = st.on, let m = moves[on] { plan[st.id] = m }
		}
		return move(plan)
	}

	/// Moves strokes in place, each by its own affine: new ids, the same `z` and `on`, shapes mapped
	/// along. `reown`: ids whose page is decided again afterwards. Inside `change`; returns the new ids.
	private func move(_ plan: [Int: Affine], reown: Set<Int> = []) -> [Int] {
		guard !plan.isEmpty else { return [] }
		let regions = reown.isEmpty ? [] : gridRegions()
		var out: [Int] = []
		for i in strokes.indices {
			let old = strokes[i]
			guard let m = plan[old.id] else { continue }
			var new = DocStroke(id: newId(), samples: old.samples, t: old.t.then(m), color: old.color, z: old.z, on: old.on)
			if let s = shapes[old.id] { shapes[new.id] = s.map { InkPoint(m.apply($0.p), $0.r * m.scale) } }
			if reown.contains(old.id) { new.on = owner(of: new, regions: regions) }
			strokes[i] = new
			out.append(new.id)
		}
		return out
	}

	/// Decides again which page the strokes of a PDF's pages and of its bands (as with `beside`)
	/// belong to; those whose page changes get new ids (inside `change`).
	private func reown(_ gid: String) {
		let own = Set(pages(gid).map(\.id))
		let all = gridRegions()
		let wide = regions(gid, beside: true)
		for i in strokes.indices {
			let st = strokes[i]
			let pts = shape(of: st).map(\.p)
			let bb = bounds(pts)
			guard (st.on.map { own.contains($0) } ?? false) || wide.contains(where: { $0.reaches(bb) && pts.contains(where: $0.holds) })
			else { continue }
			let on = owner(of: pts, regions: all)
			guard on != st.on else { continue }
			let new = DocStroke(id: newId(), samples: st.samples, t: st.t, color: st.color, z: st.z, on: on)
			shapes[new.id] = shapes[st.id]
			strokes[i] = new
		}
	}
}
