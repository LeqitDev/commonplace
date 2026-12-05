// The notes tree's data: projects, folders, notes (without their bodies) and the files uploaded
// into the tree, from the generic API. Refreshed at launch, on foreground and by pulling the
// library; the last lists are kept in Caches so the tree shows at once (and while offline). The
// actions follow the web's (src/modules/notes/tree.svelte.ts): a folder's contents follow it into
// another project, deleting a folder moves its contents up one level, a deck takes its cards
// along, and deleting a file deletes its blob (no undo).
import CommonplaceKit
import Foundation
import UniformTypeIdentifiers

@Observable
final class Library {
	private(set) var projects: [Project] = []
	private(set) var folders: [Folder] = []
	private(set) var notes: [Note] = []
	private(set) var files: [FileMeta] = []
	private(set) var refreshing = false
	/// Why the last refresh failed, when the server answered it (nil after a good one, and for
	/// network errors: check `failureText` for "did it work").
	private(set) var failure: Server.Failure?
	/// Why the last refresh failed, any reason; nil after a good one.
	private(set) var failureText: String?

	var roots: [TreeRoot] { NotesTree.build(projects: projects, folders: folders, notes: notes, files: files) }

	func note(_ id: String) -> Note? { notes.first { $0.id == id } }
	func file(_ id: String) -> FileMeta? { files.first { $0.id == id } }
	func folder(_ id: String) -> Folder? { folders.first { $0.id == id } }

	/// Projects that aren't archived, by name (the browser's menu; Unfiled comes after them).
	var liveProjects: [Project] {
		projects.filter { $0.archived != true }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}

	/// Whether the last refresh failed for want of a login.
	var needsLogin: Bool {
		if case .login = failure { true } else { false }
	}

	init() { readCache() }

	// MARK: loading

	private struct Snapshot: Codable {
		var projects: [Project]
		var folders: [Folder]
		var notes: [Note]
		var files: [FileMeta]
	}

	private static var cache: URL {
		FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "library.json")
	}

	private func readCache() {
		guard let d = try? Data(contentsOf: Self.cache), let s = try? JSONDecoder().decode(Snapshot.self, from: d) else { return }
		(projects, folders, notes, files) = (s.projects, s.folders, s.notes, s.files)
	}

	private func writeCache() {
		let s = Snapshot(projects: projects, folders: folders, notes: notes, files: files)
		try? JSONEncoder().encode(s).write(to: Self.cache, options: .atomic)
	}

	/// Forgets the server's tree (another server was set): nothing of the old one shows while the
	/// new one loads or wants a login.
	func reset() {
		(projects, folders, notes, files) = ([], [], [], [])
		failure = nil
		failureText = nil
		try? FileManager.default.removeItem(at: Self.cache)
	}

	func refresh() async {
		guard Server.url != nil, !refreshing else { return }
		refreshing = true
		defer { refreshing = false }
		do {
			let p = try await Server.list("projects", as: Project.self)
			let f = try await Server.list("folders", as: Folder.self)
			let n = try await Server.list("notes", query: [URLQueryItem(name: "omit", value: "content,scene,ink")], as: Note.self)
			let x = try await Server.list("files", as: FileMeta.self).filter { $0.tree == true }
			(projects, folders, notes, files) = (p, f, n, x)
			failure = nil
			failureText = nil
			writeCache()
		} catch {
			failure = error as? Server.Failure
			failureText = error.localizedDescription
		}
	}

	// MARK: actions

	/// A new ink note in a project root or folder.
	func newInkNote(title: String, projectId: String?, folderId: String?) async throws -> Note {
		let n = try await NoteSync.create(title: named(title, "Untitled"), projectId: projectId, folderId: folderId)
		notes.append(n)
		return n
	}

	func newFolder(name: String, projectId: String?, parentId: String?) async throws -> Folder {
		let body: [String: String?] = ["name": named(name, "New folder"), "projectId": projectId, "parentId": parentId]
		let f = try JSONDecoder().decode(Folder.self, from: try await Server.write("POST", "api/folders", body, "POST folder"))
		folders.append(f)
		return f
	}

	func rename(_ node: TreeNode, to name: String) async throws {
		let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !name.isEmpty else { return }
		switch node {
		case .folder(let f, _):
			try await patch("folders", f.id, ["name": name])
			update(&folders, f.id) { $0.name = name }
		case .note(let n):
			try await patch("notes", n.id, ["title": name])
			update(&notes, n.id) { $0.title = name }
		case .file(let x):
			try await patch("files", x.id, ["name": name])
			update(&files, x.id) { $0.name = name }
		}
	}

	/// Whether folder `id` is `target` or one of its ancestors (a folder can't go into itself).
	func contains(_ id: String, _ target: String?) -> Bool {
		var f = target
		var seen = Set<String>()
		while let cur = f, !seen.contains(cur) {
			if cur == id { return true }
			seen.insert(cur)
			f = folders.first { $0.id == cur }?.parentId
		}
		return false
	}

	/// Moves a note, file or folder (with everything inside) into a project root or folder.
	func move(_ node: TreeNode, projectId: String?, folderId: String?) async throws {
		let place: [String: String?] = ["projectId": projectId, "folderId": folderId]
		switch node {
		case .note(let n):
			try await patch("notes", n.id, place)
			update(&notes, n.id) { ($0.projectId, $0.folderId) = (projectId, folderId) }
		case .file(let x):
			try await patch("files", x.id, place)
			update(&files, x.id) { ($0.projectId, $0.folderId) = (projectId, folderId) }
		case .folder(let f, _):
			guard !contains(f.id, folderId) else { return }
			try await patch("folders", f.id, ["projectId": projectId, "parentId": folderId])
			update(&folders, f.id) { ($0.projectId, $0.parentId) = (projectId, folderId) }
			// everything inside follows into the other project
			var inside: Set<String> = [f.id]
			var grew = true
			while grew {
				let more = folders.filter { $0.parentId.map(inside.contains) ?? false }.map(\.id)
				grew = !Set(more).isSubset(of: inside)
				inside.formUnion(more)
			}
			for sub in folders where inside.contains(sub.id) && sub.id != f.id && sub.projectId != projectId {
				try await patch("folders", sub.id, ["projectId": projectId])
				update(&folders, sub.id) { $0.projectId = projectId }
			}
			for n in notes where n.folderId.map(inside.contains) ?? false && n.projectId != projectId {
				try await patch("notes", n.id, ["projectId": projectId])
				update(&notes, n.id) { $0.projectId = projectId }
			}
			for x in files where x.folderId.map(inside.contains) ?? false && x.projectId != projectId {
				try await patch("files", x.id, ["projectId": projectId])
				update(&files, x.id) { $0.projectId = projectId }
			}
		}
		writeCache()
	}

	func delete(_ node: TreeNode) async throws {
		switch node {
		case .note(let n):
			if n.type == "deck" {
				struct Card: Decodable { let id: String }
				for c in try await Server.list("cards", query: [URLQueryItem(name: "deckId", value: n.id)], as: Card.self) {
					try await Server.write("DELETE", "api/cards/\(c.id)", nil, "DELETE card")
				}
			}
			try await Server.write("DELETE", "api/notes/\(n.id)", nil, "DELETE note")
			notes.removeAll { $0.id == n.id }
		case .file(let x):
			try await Server.write("DELETE", "api/files/\(x.id)", nil, "DELETE file")
			files.removeAll { $0.id == x.id }
		case .folder(let f, _):
			// its notes, files and subfolders move up one level
			let parent = f.parentId
			for n in notes where n.folderId == f.id {
				try await patch("notes", n.id, ["folderId": parent])
				update(&notes, n.id) { $0.folderId = parent }
			}
			for x in files where x.folderId == f.id {
				try await patch("files", x.id, ["folderId": parent])
				update(&files, x.id) { $0.folderId = parent }
			}
			for sub in folders where sub.parentId == f.id {
				try await patch("folders", sub.id, ["parentId": parent])
				update(&folders, sub.id) { $0.parentId = parent }
			}
			try await Server.write("DELETE", "api/folders/\(f.id)", nil, "DELETE folder")
			folders.removeAll { $0.id == f.id }
		}
		writeCache()
	}

	/// Uploads files picked in Files into a project root or folder (as they are); returns how many
	/// couldn't be read or sent.
	func importFiles(_ urls: [URL], projectId: String?, folderId: String?) async -> Int {
		var failed = 0
		for url in urls {
			let scoped = url.startAccessingSecurityScopedResource()
			defer { if scoped { url.stopAccessingSecurityScopedResource() } }
			guard let data = try? Data(contentsOf: url) else {
				failed += 1
				continue
			}
			let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
			do {
				_ = try await Files.upload(data, name: url.lastPathComponent, mime: mime, tree: Files.Place(projectId: projectId, folderId: folderId))
			} catch {
				failed += 1
			}
		}
		await refresh()
		return failed
	}

	// MARK: helpers

	private func named(_ name: String, _ fallback: String) -> String {
		let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
		return t.isEmpty ? fallback : t
	}

	private func patch(_ coll: String, _ id: String, _ body: [String: String?]) async throws {
		try await Server.write("PATCH", "api/\(coll)/\(id)", body, "PATCH \(coll)")
	}

	private func update<T: Identifiable>(_ list: inout [T], _ id: T.ID, _ change: (inout T) -> Void) {
		if let i = list.firstIndex(where: { $0.id == id }) { change(&list[i]) }
	}
}
