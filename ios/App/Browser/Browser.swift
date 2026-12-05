// The library (docs/native_swift.md §3b), the app's home: one project's (or Unfiled's) folders as a
// navigation stack, a folder per screen (`FolderView`). The title is a menu that switches the
// project (as the web's switcher does); back steps out of folders only. The choice and the path
// are kept between launches.
import CommonplaceKit
import SwiftUI

struct Browser: View {
	let library: Library
	let tabs: Tabs
	/// Opens the login sheet (the failure banner's button).
	let login: () -> Void
	/// Opens the settings (the bar's gear).
	let settings: () -> Void
	/// A project id, "unfiled", or "" = the first project.
	@AppStorage("browser.project") private var chosen = ""
	@State private var path: [String] = UserDefaults.standard.stringArray(forKey: "browser.path") ?? []

	/// The project shown (nil = Unfiled).
	private var projectId: String? {
		if chosen == "unfiled" { return nil }
		if library.projects.contains(where: { $0.id == chosen }) { return chosen }
		return library.liveProjects.first?.id
	}

	var body: some View {
		NavigationStack(path: $path) {
			folder(nil)
				.navigationDestination(for: String.self) { folder($0) }
		}
		.onChange(of: path) { _, p in UserDefaults.standard.set(p, forKey: "browser.path") }
		.onChange(of: library.folders, initial: true) { trim() }
		.onChange(of: projectId) { trim() }
	}

	private func folder(_ id: String?) -> some View {
		FolderView(
			library: library, tabs: tabs, projectId: projectId, folderId: id, path: $path, login: login, settings: settings,
			projectMenu: { AnyView(projectMenu) })
	}

	/// Keeps the path to folders that still exist in the shown project, each inside the one before.
	private func trim() {
		var parent: String?
		var keep: [String] = []
		for id in path {
			guard let f = library.folder(id), f.projectId == projectId, f.parentId == parent else { break }
			keep.append(id)
			parent = id
		}
		if keep != path { path = keep }
	}

	/// Projects without a group, then one section per group, Unfiled, and the archived ones folded.
	@ViewBuilder private var projectMenu: some View {
		let live = library.liveProjects
		let groups = Array(Set(live.compactMap(\.group))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
		ForEach(live.filter { $0.group == nil }) { item($0) }
		ForEach(groups, id: \.self) { g in
			Section(g) { ForEach(live.filter { $0.group == g }) { item($0) } }
		}
		Section {
			Button {
				pick("unfiled")
			} label: {
				Label("Unfiled", systemImage: projectId == nil ? "checkmark" : "tray")
			}
			let archived = library.projects.filter { $0.archived == true }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
			if !archived.isEmpty {
				Menu("Archived", systemImage: "archivebox") { ForEach(archived) { item($0) } }
			}
		}
	}

	private func item(_ p: Project) -> some View {
		Button {
			pick(p.id)
		} label: {
			// menus draw their icons in one colour: the chosen one is ticked, the rest show their dot
			Label(p.name, systemImage: p.id == projectId ? "checkmark" : "circle.fill")
		}
		.tint(p.color.map { Color(hex: $0) } ?? .secondary)
	}

	private func pick(_ id: String) {
		guard id != chosen || !path.isEmpty else { return }
		chosen = id
		path = []
	}
}
