// The docs of the Commonplace API that the app reads and writes (src/lib/types.ts, src/lib/ink.ts).
// Fields the app doesn't use are left out; a PATCH only sends what changed, so they survive.
import Foundation

public struct Project: Codable, Equatable, Identifiable, Sendable {
	public var id: String
	public var name: String
	public var color: String?
	public var icon: String?
	public var archived: Bool?
	public var group: String?
}

public struct Folder: Codable, Equatable, Identifiable, Sendable {
	public var id: String
	public var name: String
	public var parentId: String?
	public var projectId: String?
}

public struct FileMeta: Codable, Equatable, Identifiable, Sendable {
	public var id: String
	public var name: String
	public var mime: String
	public var size: Int
	public var tree: Bool?
	public var projectId: String?
	public var folderId: String?
}

/** A note as listed (`/api/notes?omit=content,scene,ink`) or fetched (then with `ink`). */
public struct Note: Codable, Equatable, Identifiable, Sendable {
	public var id: String
	public var title: String
	public var type: String?
	public var folderId: String?
	public var projectId: String?
	public var daily: String?
	public var updatedAt: String?
	public var ink: InkDoc?
}

// MARK: - Ink

public struct InkDoc: Codable, Equatable, Sendable {
	public var v: Int
	/** Placed objects, drawn below the strokes, in array order. */
	public var items: [InkItem]
	/** "<tx>,<ty>" → file id of the tile blob. */
	public var tiles: [String: String]
	/** Recognised handwriting, for search. */
	public var text: String?

	public init(items: [InkItem] = [], tiles: [String: String] = [:], text: String? = nil) {
		self.v = 1
		self.items = items
		self.tiles = tiles
		self.text = text
	}

	private enum Key: String, CodingKey { case v, items, tiles, text }

	/** Missing parts read as empty (as `emptyInk()` on the web), so a partial doc still opens. */
	public init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: Key.self)
		v = try c.decodeIfPresent(Int.self, forKey: .v) ?? 1
		items = try c.decodeIfPresent([InkItem].self, forKey: .items) ?? []
		tiles = try c.decodeIfPresent([String: String].self, forKey: .tiles) ?? [:]
		text = try c.decodeIfPresent(String.self, forKey: .text)
	}
}

public struct PdfLayout: Codable, Equatable, Sendable {
	public enum Kind: String, Codable, Sendable { case column, spread, row, grid, free }
	public var layout: Kind
	/** Spread only: page 1 sits alone on the right. */
	public var coverAlone: Bool
	public var gap: Double
	public var scale: Double
	/** Grid: columns, or rows (exactly one is set). */
	public var cols: Int? = nil
	public var rows: Int? = nil
	/** Grid: a page can sit beside another (nil = on). */
	public var beside: Bool? = nil
	public var besideOn: Bool { beside ?? true }

	public static let `default` = PdfLayout(layout: .column, coverAlone: true, gap: 24, scale: 1)

	public static func grid(cols: Int = 1) -> PdfLayout {
		PdfLayout(layout: .grid, coverAlone: false, gap: 24, scale: 1, cols: cols)
	}
}

extension PdfLayout {
	/// `coverAlone` may be missing (src/lib/ink.ts has it optional for grid and free): false.
	public init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		self.init(
			layout: try c.decode(Kind.self, forKey: .layout), coverAlone: try c.decodeIfPresent(Bool.self, forKey: .coverAlone) ?? false,
			gap: try c.decode(Double.self, forKey: .gap), scale: try c.decode(Double.self, forKey: .scale),
			cols: try c.decodeIfPresent(Int.self, forKey: .cols), rows: try c.decodeIfPresent(Int.self, forKey: .rows),
			beside: try c.decodeIfPresent(Bool.self, forKey: .beside))
	}
}

/** Where a PDF page sits in its group (as `customData.pdf` on canvases); `page` counts from 0. */
public struct PdfPlacement: Codable, Equatable, Sendable {
	public var gid: String
	public var page: Int
	public var w: Double
	public var h: Double
	public var layout: PdfLayout
	/** Position in the layout when it differs from `page` (reordered pages). */
	public var slot: Int? = nil
	/** The page sits alone in its row. */
	public var alone: Bool? = nil
	/** Empty space after the page, pt. */
	public var space: Double? = nil
	public var order: Int { slot ?? page }
}

public struct InkItem: Codable, Equatable, Identifiable, Sendable {
	public enum Content: Equatable, Sendable {
		case image(fileId: String)
		case pdf(fileId: String, pdf: PdfPlacement)
		/** A markdown note, shown as a card. */
		case note(noteId: String)
		/** Any other media. */
		case file(fileId: String)
		/** A typed markdown text box. */
		case text(String)
	}

	public var id: String
	public var x: Double
	public var y: Double
	public var w: Double
	public var h: Double
	public var content: Content

	public init(id: String, x: Double, y: Double, w: Double, h: Double, content: Content) {
		(self.id, self.x, self.y, self.w, self.h, self.content) = (id, x, y, w, h, content)
	}

	private enum Key: String, CodingKey { case id, x, y, w, h, kind, fileId, pdf, noteId, text }

	public init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: Key.self)
		id = try c.decode(String.self, forKey: .id)
		x = try c.decode(Double.self, forKey: .x)
		y = try c.decode(Double.self, forKey: .y)
		w = try c.decode(Double.self, forKey: .w)
		h = try c.decode(Double.self, forKey: .h)
		switch try c.decode(String.self, forKey: .kind) {
		case "image": content = .image(fileId: try c.decode(String.self, forKey: .fileId))
		case "pdf":
			content = .pdf(
				fileId: try c.decode(String.self, forKey: .fileId),
				pdf: try c.decode(PdfPlacement.self, forKey: .pdf))
		case "note": content = .note(noteId: try c.decode(String.self, forKey: .noteId))
		case "text": content = .text(try c.decode(String.self, forKey: .text))
		// unknown kinds (a newer web) show as a file, so nothing is lost on the next save
		default: content = .file(fileId: (try? c.decode(String.self, forKey: .fileId)) ?? "")
		}
	}

	public func encode(to encoder: Encoder) throws {
		var c = encoder.container(keyedBy: Key.self)
		try c.encode(id, forKey: .id)
		try c.encode(x, forKey: .x)
		try c.encode(y, forKey: .y)
		try c.encode(w, forKey: .w)
		try c.encode(h, forKey: .h)
		switch content {
		case .image(let f):
			try c.encode("image", forKey: .kind)
			try c.encode(f, forKey: .fileId)
		case .pdf(let f, let p):
			try c.encode("pdf", forKey: .kind)
			try c.encode(f, forKey: .fileId)
			try c.encode(p, forKey: .pdf)
		case .note(let n):
			try c.encode("note", forKey: .kind)
			try c.encode(n, forKey: .noteId)
		case .file(let f):
			try c.encode("file", forKey: .kind)
			try c.encode(f, forKey: .fileId)
		case .text(let t):
			try c.encode("text", forKey: .kind)
			try c.encode(t, forKey: .text)
		}
	}
}

/** A tile blob: the strokes whose top-left corner lies in one 1024 pt cell. */
public struct InkTile: Codable, Equatable, Sendable {
	public var v: Int
	public var strokes: [InkStroke]
	public init(strokes: [InkStroke]) {
		self.v = 1
		self.strokes = strokes
	}
}

public struct InkStroke: Codable, Equatable, Identifiable, Sendable {
	public var id: String
	/** PKInk.InkType raw value without "com.apple.ink." (pen, pencil, marker, fountainpen, …), or
	 * "cp" for a stroke of the app's own engine (`samples` + `pen`, see InkCoding.swift). */
	public var ink: String
	/** #rrggbbaa */
	public var color: String
	/** PKStroke.randomSeed. */
	public var seed: UInt32?
	/** Affine transform a b c d tx ty, nil = identity. */
	public var t: [Double]?
	/** Control points, `InkStroke.pointSize` numbers each. */
	public var pts: [Double]
	/** SVG path left by the bitmap eraser. */
	public var mask: String?
	/** "cp": raw samples, `InkStroke.sampleSize` numbers each (before `t`). */
	public var samples: [Double]?
	/** "cp": how the samples become the stroke. */
	public var pen: InkPen?
	/** "cp": drawing order across all tiles (higher on top); a stable number, not a position. */
	public var z: Int?
	/** The id of the PDF page item the stroke belongs to (moves with it); nil = free. */
	public var on: String?

	/** x, y, w, h, opacity, force, azimuth, altitude, time */
	public static let pointSize = 9
	/** "cp" samples: x, y, force, time (s since the stroke's start). */
	public static let sampleSize = 4

	public init(
		id: String, ink: String, color: String, seed: UInt32? = nil, t: [Double]? = nil,
		pts: [Double], mask: String? = nil, samples: [Double]? = nil, pen: InkPen? = nil, z: Int? = nil,
		on: String? = nil
	) {
		(self.id, self.ink, self.color, self.seed, self.t, self.pts, self.mask, self.samples, self.pen, self.z, self.on) =
			(id, ink, color, seed, t, pts, mask, samples, pen, z, on)
	}
}

/** The shape settings of the app's own pen, as stored with each "cp" stroke (`InkPen` in
 * src/lib/ink.ts; `PenSettings` without what doesn't change the finished stroke). */
public struct InkPen: Codable, Equatable, Sendable {
	public var width: Double
	public var pressure: Double
	public var curve: Double
	public var thinning: Double
	public var streamline: Double
	public var spline: Bool
	public var taperStart: Double
	public var taperEnd: Double
}
