// An ink note on the server: its strokes and items in, the document out (docs/native_swift.md §1).
// Tiles are content-addressed blobs (`Tiles.id`): one already in the note isn't uploaded again.
// The items' files were uploaded when they were added (`Files`). The note's `ink` is PATCHed
// whole (the server's patch replaces top-level keys), with the text it had and `If-Match` on the
// version read, so a change made elsewhere in between isn't overwritten blindly (412: read again,
// once, ours on top; a real merge comes with the offline step); title, folder and project
// survive. Tiles the note no longer names are deleted afterwards. Strokes the app doesn't draw
// (PencilKit ones of older notes) are kept as they came and saved with the rest.
import CommonplaceKit
import Foundation

/// A stroke as `InkDocument.load` takes it.
typealias LoadedStroke = (samples: [InkSample], t: Affine, color: [Float], pen: InkPen?, z: Int?, on: String?)

enum NoteSync {
	/// The lab's demo note (`-labSave`, `-labOpen`), created when missing.
	static let labId = "ink-lab"

	struct Opened {
		var note: Note
		var strokes: [LoadedStroke]
		var items: [InkItem]
		/// Strokes of other kinds, kept for saving.
		var foreign: [InkStroke]
	}

	enum Failure: LocalizedError {
		case gone
		var errorDescription: String? { "The note was deleted elsewhere." }
	}

	private static func note(_ id: String) async throws -> Note? {
		await Server.cookies()
		let (data, code) = try await Server.send(try Server.request("api/notes/\(id)"), "GET note", allow: [404])
		return code == 404 ? nil : try JSONDecoder().decode(Note.self, from: data)
	}

	/// The note with its strokes (in drawing order once loaded: `InkDocument.load` sorts by `z`).
	static func open(_ id: String) async throws -> Opened? {
		guard let note = try await note(id) else { return nil }
		let ink = note.ink ?? InkDoc()
		var strokes: [LoadedStroke] = []
		var foreign: [InkStroke] = []
		for key in ink.tiles.keys.sorted() {
			let (data, _) = try await Server.send(try Server.request("files/\(ink.tiles[key]!)"), "GET tile")
			for s in try JSONDecoder().decode(InkTile.self, from: data).strokes {
				if let d = InkCoding.decode(s) {
					strokes.append((d.samples, d.t, d.color, InkPen(d.pen), d.z, d.on))
				} else {
					foreign.append(s)
				}
			}
		}
		return Opened(note: note, strokes: strokes, items: ink.items, foreign: foreign)
	}

	/// Saves the document as note `id` (a missing note is created only with `create`: the lab's);
	/// returns a line for the user.
	@discardableResult
	static func save(_ doc: InkDocument, id: String, keeping foreign: [InkStroke] = [], create: Bool = false) async throws -> String {
		let existing = try await note(id)
		if existing == nil && !create { throw Failure.gone }
		let had = existing?.ink?.tiles ?? [:]
		// the tiles and the items of one moment (the document may change while uploads run)
		let (inked, items, strokes) = (InkCoding.tiles(doc, keeping: foreign), doc.items, doc.strokes.count)
		var tiles: [String: String] = [:]
		var uploaded = 0
		for (key, tile) in inked {
			let data = try Tiles.data(tile)
			let tid = Tiles.id(note: id, data: data)
			tiles[key] = tid
			if had.values.contains(tid) { continue }
			try await Server.upload(file: data, name: "tile.json", mime: "application/json", fields: [("id", tid)], "upload tile")
			uploaded += 1
		}
		if existing == nil {
			try await Server.write("POST", "api/notes", NewNote(id: id, title: "Ink lab", type: "ink", ink: InkDoc(items: items, tiles: tiles)), "POST note")
		} else if var current = existing {
			for attempt in 0..<2 {
				var ink = current.ink ?? InkDoc()
				ink.items = items
				ink.tiles = tiles
				let req = try Server.request("api/notes/\(id)", method: "PATCH", json: ["ink": ink], ifMatch: current.updatedAt)
				let (data, code) = try await Server.send(req, "PATCH note", allow: attempt == 0 ? [412, 404] : [404])
				if code == 404 { throw Failure.gone }
				if code != 412 { break }
				current = try JSONDecoder().decode(Note.self, from: data)  // changed meanwhile: on top of that
			}
		}
		// tiles nothing refers to any more (a failure only leaves a file behind)
		let kept = Set(tiles.values)
		for tid in Set(had.values).subtracting(kept) {
			_ = try? await Server.send(try Server.request("api/files/\(tid)", method: "DELETE"), "DELETE tile", allow: [404])
		}
		return "Saved \(strokes) strokes in \(tiles.count) tiles (\(uploaded) uploaded) and \(items.count) items"
	}

	/// A new, empty ink note in a project root or folder.
	static func create(title: String, projectId: String?, folderId: String?) async throws -> Note {
		let data = try await Server.write(
			"POST", "api/notes", NewNote(id: nil, title: title, type: "ink", ink: InkDoc(), projectId: projectId, folderId: folderId), "POST note")
		return try JSONDecoder().decode(Note.self, from: data)
	}

	private struct NewNote: Encodable {
		var id: String?
		let title, type: String
		let ink: InkDoc
		var projectId: String?
		var folderId: String?
	}
}
