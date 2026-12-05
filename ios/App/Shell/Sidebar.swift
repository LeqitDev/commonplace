// The sidebar: the web app's entries (Calendar, Tasks, …: whatever its `{ apps }` lists), Today's
// note, then the notes tree as the web shows it (`NotesTree`): one collapsible section per
// project, then Unfiled. Ink notes open in the native editor, everything else in the web view.
// Context menus: New ink note / New folder on a project or folder, Rename, Move to…, Delete on
// rows (swipe to delete too). Monochrome; a project's colour is a small dot, as on the web.
import CommonplaceKit
import SwiftUI

/// What the detail shows.
enum Destination: Hashable {
	/// An ink note in the native editor.
	case ink(String)
	/// A path of the web app.
	case web(String)
}

/// Where an ink or other note opens.
func destination(of note: Note) -> Destination {
	note.type == "ink" ? .ink(note.id) : .web("/notes/\(note.id)")
}

/// Open/closed sections and folders, kept between launches.
@Observable
final class TreeState {
	/// Ids of closed project sections (closed is the exception) and of open folders.
	private(set) var closed: Set<String> = TreeState.read("tree.closed")
	private(set) var open: Set<String> = TreeState.read("tree.open")

	private static func read(_ key: String) -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }

	func section(_ id: String) -> Binding<Bool> {
		Binding(
			get: { !self.closed.contains(id) },
			set: { on in
				if on { self.closed.remove(id) } else { self.closed.insert(id) }
				UserDefaults.standard.set(Array(self.closed), forKey: "tree.closed")
			})
	}

	func folder(_ id: String) -> Binding<Bool> {
		Binding(
			get: { self.open.contains(id) },
			set: { on in
				if on { self.open.insert(id) } else { self.open.remove(id) }
				UserDefaults.standard.set(Array(self.open), forKey: "tree.open")
			})
	}

	func show(_ folderId: String?) {
		guard let folderId, !open.contains(folderId) else { return }
		folder(folderId).wrappedValue = true
	}
}

struct Sidebar: View {
	@Bindable var library: Library
	let web: Web
	@Binding var selection: Destination?
	@State private var tree = TreeState()
	@State private var renaming: TreeNode?
	@State private var name = ""
	@State private var moving: TreeNode?
	@State private var deleting: TreeNode?
	@State private var failure: String?

	var body: some View {
		List(selection: $selection) {
			Section {
				ForEach(web.apps.filter { !$0.href.hasPrefix("/notes") }, id: \.href) { app in
					Label(app.label, systemImage: Self.icon(app.href)).tag(Destination.web(app.href))
				}
				Button {
					run { selection = .web("/notes/\(try await library.todayNote())") }
				} label: {
					Label("Today's note", systemImage: "calendar.day.timeline.left")
				}
			}
			if let why = library.failureText {
				Section {
					Label(why, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
					if library.failure.map({ if case .login = $0 { true } else { false } }) == true {
						Button("Log in") { selection = .web("/") }
					}
				}
			}
			ForEach(library.roots) { root in
				Section(isExpanded: tree.section(root.id)) {
					TreeRows(nodes: root.children, projectId: root.project?.id, tree: tree, actions: actions)
				} header: {
					HStack(spacing: 6) {
						if let c = root.project?.color { Circle().fill(Color(hex: c)).frame(width: 7, height: 7) }
						Text(root.project?.name ?? "Unfiled")
					}
					.contextMenu { newMenu(projectId: root.project?.id, folderId: nil) }
				}
			}
		}
		.listStyle(.sidebar)
		.navigationTitle("Commonplace")
		.refreshable { await library.refresh() }
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Menu {
					newMenu(projectId: nil, folderId: nil)
				} label: {
					Image(systemName: "square.and.pencil")
				}
			}
		}
		.alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
			TextField("Name", text: $name)
			Button("Cancel", role: .cancel) { renaming = nil }
			Button("Rename") {
				if let node = renaming { run { try await library.rename(node, to: name) } }
				renaming = nil
			}
		}
		.confirmationDialog(
			deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible
		) {
			Button("Delete", role: .destructive) {
				if let node = deleting {
					run {
						try await library.delete(node)
						if case .note(let n) = node, selection == destination(of: n) { selection = nil }
					}
				}
				deleting = nil
			}
		} message: {
			Text(deleteMessage)
		}
		.sheet(item: $moving) { node in
			MoveSheet(library: library, node: node) { projectId, folderId in
				moving = nil
				run {
					try await library.move(node, projectId: projectId, folderId: folderId)
					tree.show(folderId)
				}
			}
		}
		.alert("Couldn't do that", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
			Button("OK", role: .cancel) {}
		} message: {
			Text(failure ?? "")
		}
	}

	private var actions: TreeActions {
		TreeActions(
			rename: { node in
				name = node.name
				renaming = node
			},
			move: { moving = $0 },
			delete: { deleting = $0 },
			newMenu: { AnyView(newMenu(projectId: $0, folderId: $1)) })
	}

	@ViewBuilder private func newMenu(projectId: String?, folderId: String?) -> some View {
		Button("New ink note", systemImage: "pencil.and.scribble") {
			run {
				let n = try await library.newInkNote(projectId: projectId, folderId: folderId)
				tree.show(folderId)
				if let p = projectId { tree.section("project:\(p)").wrappedValue = true }
				selection = .ink(n.id)
				name = n.title
				renaming = .note(n)
			}
		}
		Button("New folder", systemImage: "folder.badge.plus") {
			run {
				let f = try await library.newFolder(projectId: projectId, parentId: folderId)
				tree.show(folderId)
				name = f.name
				renaming = .folder(f, children: [])
			}
		}
	}

	private var deleteTitle: String {
		switch deleting {
		case .folder: "Delete folder?"
		case .file: "Delete file?"
		default: "Delete note?"
		}
	}

	private var deleteMessage: String {
		switch deleting {
		case .folder: "Notes and subfolders inside move up one level."
		case .file: "The file is deleted permanently."
		default: "It can be brought back only from a backup."
		}
	}

	private func run(_ body: @escaping () async throws -> Void) {
		Task {
			do { try await body() } catch { failure = error.localizedDescription }
		}
	}

	/// SF Symbols for the web's apps, by path.
	static func icon(_ href: String) -> String {
		let k = href.split(separator: "/").first.map(String.init) ?? ""
		return [
			"calendar": "calendar", "tasks": "checklist", "mail": "envelope", "review": "rectangle.stack",
			"stats": "chart.bar", "settings": "gearshape", "projects": "folder",
		][k] ?? "square.grid.2x2"
	}
}

/// What the rows can ask the sidebar for.
struct TreeActions {
	var rename: (TreeNode) -> Void
	var move: (TreeNode) -> Void
	var delete: (TreeNode) -> Void
	var newMenu: (String?, String?) -> AnyView
}

/// Folders (collapsible, with their contents), notes and files of one level.
private struct TreeRows: View {
	let nodes: [TreeNode]
	let projectId: String?
	let tree: TreeState
	let actions: TreeActions

	var body: some View {
		ForEach(nodes) { node in
			switch node {
			case .folder(let f, let children):
				DisclosureGroup(isExpanded: tree.folder(f.id)) {
					TreeRows(nodes: children, projectId: projectId, tree: tree, actions: actions)
				} label: {
					Label(f.name, systemImage: "folder")
						.contextMenu {
							actions.newMenu(projectId, f.id)
							Divider()
							menu(node)
						}
				}
			case .note(let n):
				Label(n.title.isEmpty ? "Untitled" : n.title, systemImage: Self.icon(n))
					.tag(destination(of: n))
					.contextMenu { menu(node) }
					.swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { actions.delete(node) } }
			case .file(let x):
				Label(x.name, systemImage: Self.icon(x))
					.tag(Destination.web("/notes/file/\(x.id)"))
					.contextMenu { menu(node) }
					.swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { actions.delete(node) } }
			}
		}
	}

	@ViewBuilder private func menu(_ node: TreeNode) -> some View {
		Button("Rename", systemImage: "pencil") { actions.rename(node) }
		Button("Move to…", systemImage: "folder") { actions.move(node) }
		Button("Delete", systemImage: "trash", role: .destructive) { actions.delete(node) }
	}

	static func icon(_ n: Note) -> String {
		switch n.type {
		case "ink": "pencil.and.scribble"
		case "canvas": "scribble"
		case "deck": "rectangle.stack"
		default: "doc.text"
		}
	}

	static func icon(_ x: FileMeta) -> String {
		if x.mime == "application/pdf" { return "doc.richtext" }
		if x.mime.hasPrefix("image/") { return "photo" }
		if x.mime.hasPrefix("video/") { return "film" }
		if x.mime.hasPrefix("audio/") { return "waveform" }
		return "doc"
	}
}

/// "Move to…": every project root and folder (a folder can't go into itself or below itself).
private struct MoveSheet: View {
	let library: Library
	let node: TreeNode
	let pick: (_ projectId: String?, _ folderId: String?) -> Void
	@Environment(\.dismiss) private var dismiss

	private struct Target: Identifiable {
		var id: String
		var name: String
		var depth: Int
		var projectId: String?
		var folderId: String?
	}

	private var targets: [Target] {
		var out: [Target] = []
		func walk(_ nodes: [TreeNode], _ projectId: String?, _ depth: Int) {
			for case .folder(let f, let children) in nodes {
				if case .folder(let me, _) = node, library.contains(me.id, f.id) { continue }
				out.append(Target(id: f.id, name: f.name, depth: depth, projectId: projectId, folderId: f.id))
				walk(children, projectId, depth + 1)
			}
		}
		for root in library.roots {
			out.append(Target(id: root.id, name: root.project?.name ?? "Unfiled", depth: 0, projectId: root.project?.id, folderId: nil))
			walk(root.children, root.project?.id, 1)
		}
		return out
	}

	var body: some View {
		NavigationStack {
			List(targets) { t in
				Button {
					pick(t.projectId, t.folderId)
				} label: {
					Label(t.name, systemImage: t.folderId == nil ? "tray" : "folder")
						.padding(.leading, CGFloat(t.depth) * 18)
				}
				.foregroundStyle(.primary)
			}
			.navigationTitle("Move “\(node.name)”")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { Button("Cancel") { dismiss() } }
		}
	}
}

extension TreeNode {
	var name: String {
		switch self {
		case .folder(let f, _): f.name
		case .note(let n): n.title
		case .file(let x): x.name
		}
	}
}

extension Color {
	/// "#rrggbb" (the web's project colours); grey when it doesn't read.
	init(hex: String) {
		let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
		guard h.count >= 6, let v = UInt32(h.prefix(6), radix: 16) else {
			self = .gray
			return
		}
		self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
	}
}
