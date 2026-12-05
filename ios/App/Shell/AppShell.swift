// The app's shell (docs/native_swift.md §3): a split view with the sidebar (the web's apps and the
// notes tree) and the detail: the native editor for an ink note, the web app for everything else.
// Without a server it asks for one first. `-lab` skips the shell and opens the editor on a scratch
// page for the demos (`-labDemo`, `-labEditDemo`, …); `-labSave/-labOpen <server>` talk to that
// server's `ink-lab` note. `-open <noteId | /path>` opens a note or web page at launch (checks; with `-demoStrokes` the
// editor adds the demo strokes to an ink note, which autosave then saves).
import SwiftUI

struct AppShell: View {
	@State private var library = Library()
	@State private var web = Web()
	@State private var selection: Destination?
	@State private var columns = NavigationSplitViewVisibility.all
	@AppStorage("server") private var server = ""
	@Environment(\.scenePhase) private var phase

	var body: some View {
		NavigationSplitView(columnVisibility: $columns) {
			Sidebar(library: library, web: web, selection: $selection)
		} detail: {
			switch selection {
			case .ink(let id):
				NavigationStack { NoteEditor(noteId: id) }.id(id)
			case .web(let path):
				// the page has its own bar: the sidebar button floats over its top-left corner, where
				// the web leaves room inside the app (AppInset.svelte)
				WebScreen(web: web)
					.ignoresSafeArea(edges: .bottom)
					.toolbar(.hidden, for: .navigationBar)
					.overlay(alignment: .topLeading) {
						Button { columns = .all } label: {
							Image(systemName: "sidebar.leading").font(.system(size: 16, weight: .medium)).frame(width: 40, height: 40)
						}
						.buttonStyle(.plain)
						.glassEffect(.regular.interactive(), in: .circle)
						.padding(.leading, 10)
						.padding(.top, 10)
						.accessibilityLabel("Show sidebar")
					}
					.onAppear { web.load(path) }
					.onChange(of: path) { _, p in web.load(p) }
			case nil:
				ContentUnavailableView("Pick a note", systemImage: "pencil.and.scribble", description: Text("Or make one with the button above the tree."))
			}
		}
		// the sidebar slides over the note in portrait (as in Notes), so the editor keeps its width
		.navigationSplitViewStyle(.prominentDetail)
		.tint(.primary)
		.sheet(isPresented: Binding(get: { server.isEmpty }, set: { _ in })) {
			ServerSetup(server: $server)
		}
		.task {
			web.onOpen = { id in selection = .ink(id) }
			// after a login (or any page of the app): the tree catches up if it couldn't load
			web.onLoaded = { if library.failure != nil { Task { await library.refresh() } } }
			await library.refresh()
			// checks: `-open <noteId>` opens a note at launch
			let args = ProcessInfo.processInfo.arguments
			if let i = args.firstIndex(of: "-open"), i + 1 < args.count {
				let target = args[i + 1]
				selection = target.hasPrefix("/") ? .web(target) : library.note(target).map(destination) ?? .ink(target)
			}
		}
		.onChange(of: server) { _, s in
			guard !s.isEmpty else { return }
			Task { await library.refresh() }
			// shows the web app, which also brings the login when there is one
			selection = .web("/")
		}
		.onChange(of: phase) { _, p in if p == .active { Task { await library.refresh() } } }
		// a picked note or app takes the screen (the sidebar comes back with its button)
		.onChange(of: selection) { _, s in if s != nil { columns = .detailOnly } }
	}
}

/// First launch: the server's address. The login (Authelia) comes with the first page.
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
			.toolbar { Button("Continue", action: save).disabled(URL(string: text)?.host() == nil) }
		}
		.interactiveDismissDisabled()
	}

	private func save() {
		let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard URL(string: t)?.host() != nil else { return }
		server = t.hasSuffix("/") ? String(t.dropLast()) : t
	}
}
