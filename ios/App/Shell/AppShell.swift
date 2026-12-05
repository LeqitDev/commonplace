// The app's shell (docs/native_swift.md §3b): the library (`Browser`) as home, or the shown tab
// under the tab strip: an ink note in the native editor, a tree file in QuickLook. Without a server
// it asks for one first; when the API wants a login, the web's login opens in a sheet (at launch
// on its own, later from the library's banner or the settings) and closes once the API answers.
// The settings (the library's gear) change the server and log in or out. Checks: `-open <id>`
// opens a note or file in a tab at launch (with `-demoStrokes` the editor adds the demo strokes to
// an ink note, which autosave then saves), `-settings` opens the settings.
import SwiftUI

struct AppShell: View {
	@State private var library = Library()
	@State private var tabs = Tabs()
	@State private var web = Web()
	@State private var loggingIn = false
	@State private var settings = false
	@AppStorage("server") private var server = ""
	@Environment(\.scenePhase) private var phase

	var body: some View {
		Group {
			if let t = tabs.shown {
				VStack(spacing: 0) {
					TabStrip(tabs: tabs, library: library)
					content(t).id(t)
				}
			} else {
				Browser(library: library, tabs: tabs, login: { loggingIn = true }, settings: { settings = true })
			}
		}
		.tint(.primary)
		.sheet(isPresented: Binding(get: { server.isEmpty }, set: { _ in })) {
			ServerSetup(server: $server)
		}
		// while the settings are up, they present the login themselves
		.sheet(isPresented: Binding(get: { loggingIn && !settings }, set: { loggingIn = $0 })) { LoginSheet(web: web) }
		.sheet(isPresented: $settings) { SettingsSheet(library: library, web: web, loggingIn: $loggingIn) }
		.task {
			web.onLoaded = {
				guard loggingIn else { return }
				Task {
					await refresh()
					if library.failureText == nil { loggingIn = false }
				}
			}
			await refresh(asking: true)
			// checks: `-open <noteId | fileId>` opens a tab at launch
			let args = ProcessInfo.processInfo.arguments
			if args.contains("-settings") { settings = true }
			if let i = args.firstIndex(of: "-open"), i + 1 < args.count {
				let id = args[i + 1]
				tabs.open(library.file(id) != nil ? .file(id) : .ink(id))
			}
		}
		.onChange(of: server) { _, s in
			guard !s.isEmpty else { return }
			library.reset()  // another server: nothing of the old one's tree shows meanwhile
			Task { await refresh(asking: true) }
		}
		.onChange(of: phase) { _, p in if p == .active { Task { await refresh() } } }
	}

	@ViewBuilder private func content(_ t: Tab) -> some View {
		switch t {
		case .ink(let id): NavigationStack { NoteEditor(noteId: id) }
		case .file(let id): NavigationStack { FileViewer(fileId: id, file: library.file(id)) }
		}
	}

	/// Refreshes the library; tabs of notes and files that are gone close. `asking`: a missing
	/// login opens the login sheet.
	private func refresh(asking: Bool = false) async {
		await library.refresh()
		if asking && library.needsLogin { loggingIn = true }
		guard library.failureText == nil else { return }
		let ids = Set(library.notes.map(\.id)).union(library.files.map(\.id))
		tabs.close(ids: Set(tabs.items.map(\.id)).subtracting(ids))
	}
}

/// First launch: the server's address. The login (Authelia) comes after it, when there is one.
private struct ServerSetup: View {
	@Binding var server: String
	@State private var text = ""

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField("https://commonplace.example.org", text: $text)
						.textContentType(.URL).keyboardType(.URL).autocorrectionDisabled()
						.textInputAutocapitalization(.never)
						.onSubmit(save)
				} footer: {
					Text("The address of your Commonplace server. If it sits behind a login, the login shows next.")
				}
			}
			.navigationTitle("Server")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { Button("Continue", action: save).disabled(Server.normalized(text) == nil) }
		}
		.interactiveDismissDisabled()
	}

	private func save() {
		if let t = Server.normalized(text) { server = t }
	}
}
