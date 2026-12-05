// The notes tree as the web shows it (src/routes/(app)/notes/+layout.svelte, FolderTree.svelte):
// one root per project that isn't archived (by name), then Unfiled; inside, folders (by name,
// nested), then notes (daily notes are left out: they have "Today's note"), then the files
// uploaded into the tree. The "Move to…" sheet reads it; the file browser reads one level at a
// time (`contents`: only ink notes, the app shows no md/canvas/deck notes yet) and walks back up
// with `path`.
import Foundation

public indirect enum TreeNode: Equatable, Sendable, Identifiable {
	case folder(Folder, children: [TreeNode])
	case note(Note)
	case file(FileMeta)

	public var id: String {
		switch self {
		case .folder(let f, _): "folder:\(f.id)"
		case .note(let n): "note:\(n.id)"
		case .file(let f): "file:\(f.id)"
		}
	}

	/// A folder's contents (nil for a note or file, so a list shows no disclosure for them).
	public var children: [TreeNode]? {
		if case .folder(_, let c) = self { return c }
		return nil
	}
}

/// A project root (`project` nil = Unfiled).
public struct TreeRoot: Equatable, Sendable, Identifiable {
	public var project: Project?
	public var children: [TreeNode]
	public var id: String { project.map { "project:\($0.id)" } ?? "unfiled" }
}

public enum NotesTree {
	public static func build(projects: [Project], folders: [Folder], notes: [Note], files: [FileMeta]) -> [TreeRoot] {
		let live = projects.filter { $0.archived != true }.sorted { order($0.name, $1.name) }
		return live.map { p in
			TreeRoot(project: p, children: level(p.id, nil, folders, notes, files, seen: []))
		} + [TreeRoot(project: nil, children: level(nil, nil, folders, notes, files, seen: []))]
	}

	/// One level of the browser: subfolders (by name, without their contents), ink notes, then
	/// the tree files of a project root (`folder` nil) or folder. Daily notes are left out.
	public static func contents(
		project: String?, folder: String?, folders: [Folder], notes: [Note], files: [FileMeta]
	) -> [TreeNode] {
		let here = { (p: String?, f: String?) in (p ?? nil) == project && (f ?? nil) == folder }
		let subs = folders.filter { here($0.projectId, $0.parentId) && $0.id != folder }.sorted { order($0.name, $1.name) }
		let ink = notes.filter { $0.type == "ink" && $0.daily == nil && here($0.projectId, $0.folderId) }.sorted { order($0.title, $1.title) }
		let tree = files.filter { $0.tree == true && here($0.projectId, $0.folderId) }.sorted { order($0.name, $1.name) }
		return subs.map { .folder($0, children: []) } + ink.map(TreeNode.note) + tree.map(TreeNode.file)
	}

	/// The folders from the project root down to `folder` (itself last); empty for a root or when
	/// the chain doesn't reach a root (a missing folder, a cycle).
	public static func path(to folder: String?, folders: [Folder]) -> [Folder] {
		var out: [Folder] = []
		var seen = Set<String>()
		var cur = folder
		while let id = cur {
			// a cycle or a missing folder: no way back to a root
			guard !seen.contains(id), let f = folders.first(where: { $0.id == id }) else { return [] }
			seen.insert(id)
			out.append(f)
			cur = f.parentId
		}
		return out.reversed()
	}

	private static func order(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

	/// What lies in a project root (`parent` nil) or folder; `seen` guards against folder cycles.
	private static func level(
		_ project: String?, _ parent: String?, _ folders: [Folder], _ notes: [Note], _ files: [FileMeta], seen: Set<String>
	) -> [TreeNode] {
		let here = { (p: String?, f: String?) in (p ?? nil) == project && (f ?? nil) == parent }
		let subs = folders.filter { here($0.projectId, $0.parentId) && !seen.contains($0.id) }.sorted { order($0.name, $1.name) }
		let inside = notes.filter { $0.daily == nil && here($0.projectId, $0.folderId) }.sorted { order($0.title, $1.title) }
		let tree = files.filter { $0.tree == true && here($0.projectId, $0.folderId) }.sorted { order($0.name, $1.name) }
		return subs.map { f in .folder(f, children: level(project, f.id, folders, notes, files, seen: seen.union([f.id]))) }
			+ inside.map(TreeNode.note) + tree.map(TreeNode.file)
	}
}
