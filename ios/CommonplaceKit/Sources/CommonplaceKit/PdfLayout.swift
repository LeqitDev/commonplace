// Port of `pdfLayout()` in src/lib/canvas.ts (checked against tests/fixtures/ink/pdf-layout.json).
import Foundation

public struct PageRect: Codable, Equatable, Sendable {
	public var x, y, width, height: Double
}

extension PdfLayout {
	/** Page rectangles relative to the group's top-left, from the pages' natural (100%) sizes. */
	public func rects(_ pages: [(w: Double, h: Double)]) -> [PageRect] {
		func size(_ p: (w: Double, h: Double)) -> (Double, Double) { (p.w * scale, p.h * scale) }
		var out: [PageRect] = []
		if layout != .spread {
			var at = 0.0
			for p in pages {
				let (w, h) = size(p)
				out.append(
					layout == .row
						? PageRect(x: at, y: 0, width: w, height: h)
						: PageRect(x: 0, y: at, width: w, height: h))
				at += (layout == .row ? w : h) + gap
			}
			return out
		}
		// two pages per row around a spine; left pages are right-aligned to it
		let spine = pages.map { size($0).0 }.max() ?? 0
		let slots: [Int?] = (coverAlone ? [nil] : []) + pages.indices.map { $0 }
		out = Array(repeating: PageRect(x: 0, y: 0, width: 0, height: 0), count: pages.count)
		var y = 0.0
		for r in stride(from: 0, to: slots.count, by: 2) {
			var height = 0.0
			for (side, slot) in slots[r..<min(r + 2, slots.count)].enumerated() {
				guard let i = slot else { continue }
				let (w, h) = size(pages[i])
				out[i] = PageRect(x: side == 0 ? spine - w : spine + gap, y: y, width: w, height: h)
				height = max(height, h)
			}
			y += height + gap
		}
		return out
	}
}
