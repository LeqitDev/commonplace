// Strokes → tiles: a stroke belongs to the 1024 pt cell of its bounding box's top-left corner
// (as `tileOf()`/`strokeBox()` in src/lib/ink.ts). A tile's file id is its content hash, so an
// unchanged tile keeps its id and is never uploaded again.
import Foundation

public enum Tiles {
	public static let size = 1024.0

	/** Key of the cell a point lies in ("tx,ty"; negative coordinates floor). */
	public static func key(_ x: Double, _ y: Double) -> String {
		"\(Int((x / size).rounded(.down))),\(Int((y / size).rounded(.down)))"
	}

	/** Bounding box of the control points, transform applied, widened by half the point width. */
	public static func box(_ s: InkStroke) -> (x: Double, y: Double, w: Double, h: Double) {
		let t = s.t ?? [1, 0, 0, 1, 0, 0]
		var (x0, y0, x1, y1) = (Double.infinity, Double.infinity, -Double.infinity, -Double.infinity)
		if let samples = s.samples, let pen = s.pen {
			// the app's own strokes: the samples, widened by the widest the pen can get
			let r = pen.width * (abs(t[0] * t[3] - t[1] * t[2])).squareRoot()
			var i = 0
			while i + 1 < samples.count {
				let (px, py) = (samples[i], samples[i + 1])
				let x = t[0] * px + t[2] * py + t[4]
				let y = t[1] * px + t[3] * py + t[5]
				(x0, y0, x1, y1) = (min(x0, x - r), min(y0, y - r), max(x1, x + r), max(y1, y + r))
				i += InkStroke.sampleSize
			}
			return (x0, y0, x1 - x0, y1 - y0)
		}
		var i = 0
		while i + 2 < s.pts.count {
			let (px, py, r) = (s.pts[i], s.pts[i + 1], s.pts[i + 2] / 2)
			let x = t[0] * px + t[2] * py + t[4]
			let y = t[1] * px + t[3] * py + t[5]
			(x0, y0, x1, y1) = (min(x0, x - r), min(y0, y - r), max(x1, x + r), max(y1, y + r))
			i += InkStroke.pointSize
		}
		return (x0, y0, x1 - x0, y1 - y0)
	}

	/** The strokes by cell, in drawing order. */
	public static func bucket(_ strokes: [InkStroke]) -> [String: InkTile] {
		var out: [String: InkTile] = [:]
		for s in strokes {
			let b = box(s)
			out[key(b.x, b.y), default: InkTile(strokes: [])].strokes.append(s)
		}
		return out
	}

	/** The blob as uploaded: compact JSON with sorted keys, so equal tiles give equal bytes. */
	public static func data(_ tile: InkTile) throws -> Data {
		let e = JSONEncoder()
		e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
		return try e.encode(tile)
	}

	/** `<noteId>.<FNV-1a 64 of the blob, hex>` */
	public static func id(note: String, data: Data) -> String {
		var h: UInt64 = 0xcbf2_9ce4_8422_2325
		for b in data {
			h ^= UInt64(b)
			h = h &* 0x100_0000_01b3
		}
		let hex = String(h, radix: 16)
		return "\(note).\(String(repeating: "0", count: 16 - hex.count))\(hex)"
	}
}

extension InkStroke {
	/** Numbers rounded for storage: x, y, w, h to 2 decimals, azimuth and altitude to 4 (the
	 * fountain pen's nib follows them), the rest to 3 (PencilKit keeps force to about 1e-3);
	 * the transform's a b c d to 6, tx ty to 3. */
	public var quantized: InkStroke {
		var s = self
		s.pts = pts.enumerated().map { i, n in
			let k = [100.0, 100, 100, 100, 1000, 1000, 10000, 10000, 1000][i % InkStroke.pointSize]
			return (n * k).rounded() / k
		}
		// a b c d to 6 decimals: a rotation's cos/sin to 3 would move the far end of a long stroke
		s.t = t?.enumerated().map { i, n in let k = i < 4 ? 1e6 : 1e3; return (n * k).rounded() / k }
		return s
	}
}
