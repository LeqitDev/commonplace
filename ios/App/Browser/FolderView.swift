// One screen of the library: a project root or folder as a grid of tiles (folders, ink notes,
// tree files; md/canvas/deck notes aren't shown yet: `NotesTree.contents`). Tapping a folder goes
// into it, a note or file opens in a tab. Actions as in the Files app:
// - "Select": tiles toggle, the bottom bar moves or deletes them;
// - "+": New ink note, New folder, Import from Files;
// - the title's menu renames the folder and switches the project;
// - a long press on a tile: Rename, Move to…, Delete;
// - the gear at the bar's start opens the settings (server, login).
import CommonplaceKit
import SwiftUI

struct FolderView: View {
	let library: Library
	let tabs: Tabs
	let projectId: String?
	let folderId: String?
	@Binding var path: [String]
	let login: () -> Void
	let settings: () -> Void
	let projectMenu: () -> AnyView

	@State private var selecting = false
	@State private var selected: Set<String> = []
	@State private var prompt: Prompt?
	@State private var text = ""
	@State private var moving: [TreeNode]?
	@State private var deleting: [TreeNode]?
	@State private var importing = false
	@State private var busy = false
	@State private var failure: String?

	/// What the text alert asks for.
	private enum Prompt {
		case rename(TreeNode), newNote, newFolder
	}

	private var nodes: [TreeNode] {
		NotesTree.contents(project: projectId, folder: folderId, folders: library.folders, notes: library.notes, files: library.files)
	}

	private var title: String {
		if let folderId { return library.folder(folderId)?.name ?? "Folder" }
		return projectId.flatMap { id in library.projects.first { $0.id == id }?.name } ?? "Unfiled"
	}

	var body: some View {
		ScrollView {
			if let why = library.failureText {
				banner(why)
			}
			LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 20, alignment: .top)], spacing: 28) {
				ForEach(nodes) { tile($0) }
			}
			.padding(.horizontal, 24)
			.padding(.vertical, 20)
		}
		.overlay {
			if nodes.isEmpty && library.failureText == nil {
				ContentUnavailableView(
					"Nothing here yet", systemImage: "pencil.and.scribble",
					description: Text("Make an ink note or import files with the + button."))
			}
		}
		.refreshable { await library.refresh() }
		.navigationTitle(title)
		.navigationBarTitleDisplayMode(.inline)
		.toolbarTitleMenu {
			if let folderId, let f = library.folder(folderId) {
				Button("Rename", systemImage: "pencil") { ask(.rename(.folder(f, children: []))) }
				Divider()
			}
			projectMenu()
		}
		.toolbar { toolbar }
		.alert(promptTitle, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
			TextField("Name", text: $text)
			Button("Cancel", role: .cancel) { prompt = nil }
			Button(promptAction) { answer() }
		}
		.confirmationDialog(
			deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible
		) {
			Button("Delete", role: .destructive) { if let d = deleting { delete(d) } }
		} message: {
			Text(deleteMessage)
		}
		.sheet(item: Binding(get: { moving.map(Moving.init) }, set: { if $0 == nil { moving = nil } })) { m in
			MoveSheet(library: library, nodes: m.nodes) { projectId, folderId in
				moving = nil
				run {
					for n in m.nodes { try await library.move(n, projectId: projectId, folderId: folderId) }
					done()
				}
			}
		}
		.fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
			guard case .success(let urls) = result else { return }
			busy = true
			Task {
				let failed = await library.importFiles(urls, projectId: projectId, folderId: folderId)
				busy = false
				if failed > 0 { failure = failed == 1 ? "A file couldn't be imported." : "\(failed) files couldn't be imported." }
			}
		}
		.alert("Couldn't do that", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
			Button("OK", role: .cancel) {}
		} message: {
			Text(failure ?? "")
		}
		.onChange(of: nodes.map(\.id)) { _, ids in selected.formIntersection(ids) }
	}

	// MARK: tiles

	private func tile(_ node: TreeNode) -> some View {
		let on = selected.contains(node.id)
		return VStack(spacing: 6) {
			Thumbnail(node: node)
				.overlay(alignment: .bottomTrailing) {
					if selecting {
						Image(systemName: on ? "checkmark.circle.fill" : "circle")
							.font(.title2)
							.foregroundStyle(on ? Color.primary : Color.secondary)
							.background(Circle().fill(.background).padding(2))
					}
				}
			Text(node.name).font(.callout).lineLimit(2).multilineTextAlignment(.center)
			Text(detail(node)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
		}
		.frame(maxWidth: .infinity)
		.padding(8)
		.background(on ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 12))
		.contentShape(.rect(cornerRadius: 12))
		.onTapGesture { tap(node) }
		.contextMenu {
			if !selecting {
				Button("Rename", systemImage: "pencil") { ask(.rename(node)) }
				Button("Move to…", systemImage: "folder") { moving = [node] }
				Button("Delete", systemImage: "trash", role: .destructive) { deleting = [node] }
			}
		}
		.accessibilityAddTraits(.isButton)
	}

	private func detail(_ node: TreeNode) -> String {
		switch node {
		case .folder(let f, _):
			let n = NotesTree.contents(project: projectId, folder: f.id, folders: library.folders, notes: library.notes, files: library.files).count
			return n == 1 ? "1 item" : "\(n) items"
		case .note: return "Ink note"
		case .file(let x): return ByteCountFormatter.string(fromByteCount: Int64(x.size), countStyle: .file)
		}
	}

	private func tap(_ node: TreeNode) {
		if selecting {
			if selected.contains(node.id) { selected.remove(node.id) } else { selected.insert(node.id) }
			return
		}
		switch node {
		case .folder(let f, _): path.append(f.id)
		case .note(let n): tabs.open(.ink(n.id))
		case .file(let x): tabs.open(.file(x.id))
		}
	}

	private func banner(_ why: String) -> some View {
		HStack(spacing: 12) {
			Label(why, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
			Spacer()
			if library.needsLogin { Button("Log in", action: login).buttonStyle(.bordered) }
		}
		.padding(12)
		.background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10))
		.padding(.horizontal, 24)
		.padding(.top, 12)
	}

	// MARK: bar

	@ToolbarContentBuilder private var toolbar: some ToolbarContent {
		if !selecting {
			ToolbarItem(placement: .topBarLeading) {
				Button("Settings", systemImage: "gearshape", action: settings)
			}
		}
		if selecting {
			ToolbarItem(placement: .topBarTrailing) {
				Button("Done") { done() }.fontWeight(.semibold)
			}
			ToolbarItemGroup(placement: .bottomBar) {
				Button("Move…", systemImage: "folder") { moving = chosen }.disabled(selected.isEmpty)
				Spacer()
				Text(selected.isEmpty ? "Select items" : "\(selected.count) selected").font(.footnote).foregroundStyle(.secondary)
				Spacer()
				Button("Delete", systemImage: "trash", role: .destructive) { deleting = chosen }.disabled(selected.isEmpty)
			}
		} else {
			if let back = tabs.last ?? tabs.items.last {
				ToolbarItem(placement: .topBarTrailing) {
					Button {
						tabs.back()
					} label: {
						HStack(spacing: 6) {
							Text(back.title(library)).lineLimit(1).frame(maxWidth: 160)
							Image(systemName: "arrow.right")
						}
						.font(.subheadline)
					}
					.accessibilityLabel("Back to \(back.title(library))")
				}
			}
			ToolbarItemGroup(placement: .topBarTrailing) {
				Menu {
					Button("New ink note", systemImage: "pencil.and.scribble") { ask(.newNote) }
					Button("New folder", systemImage: "folder.badge.plus") { ask(.newFolder) }
					Divider()
					Button("Import from Files…", systemImage: "square.and.arrow.down") { importing = true }
				} label: {
					if busy { ProgressView() } else { Image(systemName: "plus") }
				}
				.accessibilityLabel("New")
				Button("Select") { selecting = true }.disabled(nodes.isEmpty)
			}
		}
	}

	// MARK: actions

	/// The selected nodes, in the grid's order.
	private var chosen: [TreeNode] { nodes.filter { selected.contains($0.id) } }

	private func done() {
		selecting = false
		selected = []
	}

	private func ask(_ p: Prompt) {
		switch p {
		case .rename(let node): text = node.name
		case .newNote: text = ""
		case .newFolder: text = ""
		}
		prompt = p
	}

	private var promptTitle: String {
		switch prompt {
		case .rename: "Rename"
		case .newNote: "New ink note"
		case .newFolder: "New folder"
		case nil: ""
		}
	}

	private var promptAction: String {
		if case .rename = prompt { "Rename" } else { "Create" }
	}

	private func answer() {
		guard let p = prompt else { return }
		prompt = nil
		let name = text
		run {
			switch p {
			case .rename(let node): try await library.rename(node, to: name)
			case .newNote:
				let n = try await library.newInkNote(title: name, projectId: projectId, folderId: folderId)
				tabs.open(.ink(n.id))
			case .newFolder: _ = try await library.newFolder(name: name, projectId: projectId, parentId: folderId)
			}
		}
	}

	private var deleteTitle: String {
		guard let d = deleting else { return "" }
		if d.count > 1 { return "Delete \(d.count) items?" }
		switch d.first {
		case .folder: return "Delete folder?"
		case .file: return "Delete file?"
		default: return "Delete note?"
		}
	}

	private var deleteMessage: String {
		guard let d = deleting else { return "" }
		var lines: [String] = []
		if d.contains(where: { if case .folder = $0 { true } else { false } }) {
			lines.append("What is inside a folder moves up one level.")
		}
		if d.contains(where: { if case .note = $0 { true } else { false } }) {
			lines.append("Notes can be brought back only from a backup.")
		}
		if d.contains(where: { if case .file = $0 { true } else { false } }) {
			lines.append("Files are deleted permanently.")
		}
		return lines.joined(separator: " ")
	}

	private func delete(_ d: [TreeNode]) {
		deleting = nil
		run {
			for n in d {
				try await library.delete(n)
				switch n {
				case .note(let x): tabs.close(ids: [x.id])
				case .file(let x): tabs.close(ids: [x.id])
				case .folder: break
				}
			}
			done()
		}
	}

	private func run(_ body: @escaping () async throws -> Void) {
		Task {
			do { try await body() } catch { failure = error.localizedDescription }
		}
	}
}

/// The nodes of the Move sheet (`sheet(item:)` wants something identifiable).
private struct Moving: Identifiable {
	let nodes: [TreeNode]
	var id: String { nodes.map(\.id).joined(separator: ",") }
}
