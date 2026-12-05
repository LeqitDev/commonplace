// The iPad app of Commonplace (docs/native_swift.md): the shell (sidebar + notes tree, the web app
// for the rest) and the native ink editor; `-lab` opens the editor alone on a scratch page.
import SwiftUI

@main
struct CommonplaceApp: App {
	private static let args = ProcessInfo.processInfo.arguments

	init() {
		// the demos' server (`-labSave <server>`, `-labOpen <server>`)
		for flag in ["-labSave", "-labOpen"] {
			if let i = Self.args.firstIndex(of: flag), i + 1 < Self.args.count { Server.override = URL(string: Self.args[i + 1]) }
		}
	}

	var body: some Scene {
		WindowGroup {
			if Self.args.contains(where: { $0.hasPrefix("-lab") }) {
				NavigationStack { NoteEditor(noteId: nil, demo: Self.args.contains("-labDemo")) }
			} else {
				AppShell()
			}
		}
	}
}
