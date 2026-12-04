// Copy and paste: a selection as a clip (strokes in the stored 'cp' form, items as stored, the
// copied box), which goes on the pasteboard as JSON under `InkClip.pasteboardType`, so it survives
// switching notes. Pasting centres the clip's box on a point: strokes and images get new ids, the
// pages of each copied PDF become a PDF of their own in a free layout (the same file and page
// numbers), and ink stays on the copy of its page.
import Foundation

public struct InkClip: Codable, Equatable, Sendable {
	public var strokes: [InkStroke]
	public var items: [InkItem]
	/// The copied box in document points: x, y, w, h.
	public var box: [Double]

	public static let pasteboardType = "local.commonplace.ink"

	/// The files the clip's items show, and whether each is a PDF.
	public var files: [String: Bool] {
		var out: [String: Bool] = [:]
		for item in items {
			switch item.content {
			case .pdf(let f, _): out[f] = true
			case .image(let f): out[f] = false
			default: break
			}
		}
		return out
	}
}

extension InkDocument {
	/// The strokes `ids`, the items `picked` and every stroke attached to them; nil if that is nothing.
	public func clip(_ ids: [Int], items picked: [String] = []) -> InkClip? {
		let want = Set(ids), mine = Set(picked)
		let copied = strokes.filter { want.contains($0.id) || ($0.on.map { mine.contains($0) } ?? false) }
		let its = items.filter { mine.contains($0.id) }
		var b = box(copied.map(\.id))
		for item in its {
			let r = rect(item)
			b = b.map { InkBox(lo: pointwiseMin($0.lo, r.lo), hi: pointwiseMax($0.hi, r.hi)) } ?? r
		}
		guard let b else { return nil }
		return InkClip(
			strokes: copied.map { InkCoding.encode($0) }, items: its,
			box: [Double(b.lo.x), Double(b.lo.y), Double(b.hi.x - b.lo.x), Double(b.hi.y - b.lo.y)])
	}

	/// Places a clip with its box centred on `p`, on top of everything, as one undo step. Returns
	/// the new strokes and items.
	@discardableResult
	public func paste(_ clip: InkClip, at p: SIMD2<Float>) -> (strokes: [Int], items: [String]) {
		guard clip.box.count == 4 else { return ([], []) }
		let d = SIMD2(p.x - Float(clip.box[0] + clip.box[2] / 2), p.y - Float(clip.box[1] + clip.box[3] / 2))
		let m = Affine.translate(d)
		// each copied PDF becomes a new one; its pages keep their order as slots
		var gids: [String: String] = [:]
		var order: [String: [Int]] = [:]
		for item in clip.items {
			guard let pl = item.pdf else { continue }
			if gids[pl.gid] == nil { gids[pl.gid] = UUID().uuidString }
			order[pl.gid, default: []].append(pl.order)
		}
		for k in order.keys { order[k]!.sort() }
		var renamed: [String: String] = [:]
		let placed = clip.items.map { item -> InkItem in
			var n = item
			n.x += Double(d.x)
			n.y += Double(d.y)
			if case .pdf(let f, var pl) = item.content, let g = gids[pl.gid] {
				pl.slot = order[pl.gid]!.firstIndex(of: pl.order)
				pl.gid = g
				pl.layout.layout = .free
				pl.alone = nil
				pl.space = nil
				n.content = .pdf(fileId: f, pdf: pl)
				n.id = "\(g).\(pl.page)"
			} else {
				n.id = UUID().uuidString
			}
			renamed[item.id] = n.id
			return n
		}
		var ids: [Int] = []
		change {
			items += placed
			let regions = gridRegions()
			for s in clip.strokes {
				guard let st = InkCoding.decode(s) else { continue }
				var copy = DocStroke(id: newId(), samples: st.samples, t: st.t.then(m), color: st.color, pen: InkPen(st.pen), z: newZ())
				copy.on = st.on.flatMap { renamed[$0] } ?? owner(of: copy, regions: regions)
				strokes.append(copy)
				ids.append(copy.id)
			}
		}
		return (ids, placed.map(\.id))
	}
}
