// Ink lab: the strokes and items of our engine as an ink note on the server ("Ink lab", id
// `ink-lab`), so the web viewer shows them (exactly: it runs the same stroke maths,
// src/lib/ink.ts). Tiles are content-addressed blobs (`Tiles.id`): one already in the note isn't
// uploaded again. The items (PDF pages, images) are the document's; their files were uploaded
// when they were added (`LabFiles`). The note's `ink` is PATCHed whole (the server's patch
// replaces top-level keys, it doesn't merge into them), with the text it had and `If-Match` on
// the version read, so a change made elsewhere in between isn't overwritten (412: read again,
// once); title, folder and project survive. A missing note is created. Tiles the note no longer names are deleted after that (as planned in
// docs/native_swift.md §1). Logging in (Authelia) happens in the spike's "Login test"; its cookies
// are handed to URLSession here.
import CommonplaceKit
import Foundation
import WebKit

enum LabSync {
	static let noteId = "ink-lab"

	enum Failure: LocalizedError {
		case noServer, status(Int, String), notFile(String)
		var errorDescription: String? {
			switch self {
			case .noServer: "Set the server in the spike's Login test first."
			case .status(let code, let what): "\(what) → HTTP \(code) (not logged in?)"
			case .notFile(let what): "\(what) → not the file (a login page? not logged in?)"
			}
		}
	}

	static func base(_ server: String) throws -> URL {
		guard !server.isEmpty, let url = URL(string: server) else { throw Failure.noServer }
		return url
	}

	/// The login's cookies (Authelia) for URLSession. WebKit's cookie store may never answer while
	/// no web view has run in this launch, so it gets a second at most.
	static func cookies() async {
		let store = WKWebsiteDataStore.default().httpCookieStore
		let found: [HTTPCookie] = await withCheckedContinuation { done in
			let once = Once()
			store.getAllCookies { c in if once.claim() { done.resume(returning: c) } }
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if once.claim() { done.resume(returning: []) } }
		}
		for c in found { HTTPCookieStorage.shared.setCookie(c) }
	}

	/// The first of two callers wins.
	private final class Once: @unchecked Sendable {
		private var done = false
		private let lock = NSLock()
		func claim() -> Bool {
			lock.lock()
			defer { lock.unlock() }
			if done { return false }
			done = true
			return true
		}
	}

	@discardableResult
	static func send(_ req: URLRequest, _ what: String, allow: Set<Int> = []) async throws -> (Data, Int) {
		let (data, res) = try await response(req, what, allow: allow)
		return (data, res?.statusCode ?? 0)
	}

	/// `send` with the whole response (its headers).
	static func response(_ req: URLRequest, _ what: String, allow: Set<Int> = []) async throws -> (Data, HTTPURLResponse?) {
		let (data, res) = try await URLSession.shared.data(for: req)
		let http = res as? HTTPURLResponse
		let code = http?.statusCode ?? 0
		guard (200..<300).contains(code) || allow.contains(code) else { throw Failure.status(code, what) }
		return (data, http)
	}

	private static func note(_ base: URL) async throws -> Note? {
		let (data, code) = try await send(URLRequest(url: base.appending(path: "api/notes/\(noteId)")), "GET note", allow: [404])
		return code == 404 ? nil : try JSONDecoder().decode(Note.self, from: data)
	}

	/// Saves the document; returns a line for the user.
	static func save(_ doc: InkDocument, server: String) async throws -> String {
		let base = try base(server)
		await cookies()
		let existing = try await note(base)
		let had = existing?.ink?.tiles ?? [:]
		// the tiles and the items of one moment (the document may change while uploads run)
		let (inked, items, strokes) = (InkCoding.tiles(doc), doc.items, doc.strokes.count)
		var tiles: [String: String] = [:]
		var uploaded = 0
		for (key, tile) in inked {
			let data = try Tiles.data(tile)
			let id = Tiles.id(note: noteId, data: data)
			tiles[key] = id
			if had.values.contains(id) { continue }
			try await LabFiles.post(base, file: data, name: "tile.json", mime: "application/json", fields: [("id", id)], "upload tile")
			uploaded += 1
		}
		if existing == nil {
			var req = URLRequest(url: base.appending(path: "api/notes"))
			req.httpMethod = "POST"
			req.setValue("application/json", forHTTPHeaderField: "Content-Type")
			req.httpBody = try JSONEncoder().encode(
				NewNote(id: noteId, title: "Ink lab", type: "ink", ink: InkDoc(items: items, tiles: tiles)))
			_ = try await send(req, "POST note")
		} else if var current = existing {
			for attempt in 0..<2 {
				var ink = current.ink ?? InkDoc()
				ink.items = items
				ink.tiles = tiles
				var req = URLRequest(url: base.appending(path: "api/notes/\(noteId)"))
				req.httpMethod = "PATCH"
				req.setValue("application/json", forHTTPHeaderField: "Content-Type")
				if let v = current.updatedAt { req.setValue("\"\(v)\"", forHTTPHeaderField: "If-Match") }
				req.httpBody = try JSONEncoder().encode(["ink": ink])
				let (data, code) = try await send(req, "PATCH note", allow: attempt == 0 ? [412] : [])
				if code != 412 { break }
				current = try JSONDecoder().decode(Note.self, from: data)  // changed meanwhile: on top of that
			}
		}
		// tiles nothing refers to any more (a failure only leaves a file behind)
		let kept = Set(tiles.values)
		for id in Set(had.values).subtracting(kept) {
			var req = URLRequest(url: base.appending(path: "api/files/\(id)"))
			req.httpMethod = "DELETE"
			_ = try? await send(req, "DELETE tile", allow: [404])
		}
		return "Saved \(strokes) strokes in \(tiles.count) tiles (\(uploaded) uploaded) and \(items.count) items to \(base.appending(path: "notes/\(noteId)"))"
	}

	/// The note's own-engine strokes (in drawing order once loaded: `InkDocument.load` sorts by
	/// `z`) with the item each belongs to, its items, and the pen of the first stroke (the lab
	/// draws everything with one pen).
	static func open(server: String) async throws -> (
		strokes: [(samples: [InkSample], t: Affine, color: [Float], z: Int?, on: String?)], items: [InkItem], pen: PenSettings?
	) {
		let base = try base(server)
		await cookies()
		guard let note = try await note(base), let ink = note.ink else { return ([], [], nil) }
		var strokes: [(samples: [InkSample], t: Affine, color: [Float], z: Int?, on: String?)] = []
		var pen: PenSettings?
		for key in ink.tiles.keys.sorted() {
			let (data, _) = try await send(URLRequest(url: base.appending(path: "files/\(ink.tiles[key]!)")), "GET tile")
			for s in try JSONDecoder().decode(InkTile.self, from: data).strokes {
				guard let d = InkCoding.decode(s) else { continue }  // PencilKit strokes: not ours
				strokes.append((d.samples, d.t, d.color, d.z, d.on))  // the document sorts by z
				if pen == nil { pen = d.pen }
			}
		}
		return (strokes, ink.items, pen)
	}

	private struct NewNote: Encodable {
		let id, title, type: String
		let ink: InkDoc
	}
}
