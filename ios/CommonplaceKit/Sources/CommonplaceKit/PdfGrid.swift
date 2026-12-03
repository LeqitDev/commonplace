// Grid layout of PDF pages: `cols = n` fills row by row, `rows = n` column by column.
import Foundation

/** A page in layout order, at its natural (100%) size. */
public struct GridPage: Equatable, Sendable {
	public var w, h: Double
	/** The page starts a row of its own, and the next one starts another. */
	public var alone: Bool
	/** Empty room after the page, natural pt. */
	public var space: Double

	public init(w: Double, h: Double, alone: Bool, space: Double) {
		(self.w, self.h, self.alone, self.space) = (w, h, alone, space)
	}
}

public struct GridCell: Equatable, Sendable {
	/** Row index (cols) or column index (rows). */
	public var line: Int
	/** The page's cell: its column wide (the whole grid for an alone page), from its row's top to the next row's top. */
	public var cell: PageRect
	/** The row's whole extent across the flow. */
	public var band: PageRect
}

extension PdfLayout {
	public func gridRects(_ pages: [GridPage]) -> [PageRect] {
		switch layout {
		case .column, .row, .spread: return rects(pages.map { (w: $0.w, h: $0.h) })
		case .grid, .free: return lay(pages).map(\.rect)
		}
	}

	public func gridCells(_ pages: [GridPage]) -> [GridCell] {
		lay(pages).map { GridCell(line: $0.line, cell: $0.cell, band: $0.band) }
	}

	private struct Placed { var line: Int; var rect, cell, band: PageRect }

	private func lay(_ input: [GridPage]) -> [Placed] {
		let transposed = layout == .grid && cols == nil && rows != nil
		let n = max(1, (layout == .grid ? (transposed ? rows : cols) : nil) ?? 1)
		let pages = transposed ? input.map { GridPage(w: $0.h, h: $0.w, alone: $0.alone, space: $0.space) } : input
		let g = gap * scale
		// one pass: (line, column) per page
		var lines: [[Int]] = []
		for (i, p) in pages.enumerated() {
			if p.alone || lines.isEmpty || lines[lines.count - 1].count == n || pages[lines[lines.count - 1][0]].alone {
				lines.append([])
			}
			lines[lines.count - 1].append(i)
		}
		let colW = pages.map { $0.w * scale }.max() ?? 0
		let ncols = lines.map(\.count).max() ?? 0
		let total = ncols == 0 ? 0 : Double(ncols) * colW + Double(ncols - 1) * g
		var out = [Placed?](repeating: nil, count: pages.count)
		var y = 0.0
		for (line, members) in lines.enumerated() {
			let height = members.map { pages[$0].h * scale }.max() ?? 0
			let extent = height + (members.map { pages[$0].space }.max() ?? 0) * scale + g
			for (col, i) in members.enumerated() {
				let (w, h) = (pages[i].w * scale, pages[i].h * scale)
				let colX = Double(col) * (colW + g)
				let alone = pages[i].alone
				out[i] = Placed(
					line: line,
					rect: PageRect(x: colX + (colW - w) / 2, y: y, width: w, height: h),
					cell: PageRect(x: alone ? 0 : colX, y: y, width: alone ? total : colW, height: extent),
					band: PageRect(x: 0, y: y, width: total, height: extent))
			}
			y += extent
		}
		let placed = out.compactMap { $0 }
		func flip(_ r: PageRect) -> PageRect { PageRect(x: r.y, y: r.x, width: r.height, height: r.width) }
		return transposed
			? placed.map { Placed(line: $0.line, rect: flip($0.rect), cell: flip($0.cell), band: flip($0.band)) } : placed
	}
}
