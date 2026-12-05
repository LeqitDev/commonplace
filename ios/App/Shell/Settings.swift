// The app's settings (the library bar's gear, docs/native_swift.md §3b): the server's address,
// which can be changed (the library forgets the old server's tree, its tabs close), and the
// account: whether the API answers, Log in (the server's login page in the web view) and Log out
// (the web view's cookies go).
import SwiftUI

struct SettingsSheet: View {
	let library: Library
	let web: Web
	@Binding var loggingIn: Bool
	@AppStorage("server") private var server = ""
	@State private var text = ""
	@State private var confirmingLogOut = false
	@State private var loggingOut = false
	@Environment(\.dismiss) private var dismiss

	/// The typed address when it is valid and another one.
	private var candidate: String? {
		Server.normalized(text).flatMap { $0 == server ? nil : $0 }
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField("https://commonplace.example.org", text: $text)
						.textContentType(.URL).keyboardType(.URL).autocorrectionDisabled()
						.textInputAutocapitalization(.never)
						.onSubmit(change)
					Button("Change server", action: change).disabled(candidate == nil)
				} header: {
					Text("Server")
				} footer: {
					Text("The address of your Commonplace server. When it changes, the tabs of the old one close.")
				}
				Section {
					status
					Button("Log in…") { loggingIn = true }
					Button("Log out", role: .destructive) { confirmingLogOut = true }.disabled(loggingOut)
				} header: {
					Text("Account")
				} footer: {
					if let why = library.failureText, !library.needsLogin {
						Text(why)
					} else {
						Text("The login is the server's own page (Authelia, for example), shown inside the app.")
					}
				}
			}
			.navigationTitle("Settings")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { Button("Done") { dismiss() }.fontWeight(.semibold) }
		}
		.tint(.primary)
		.onAppear {
			text = server
			Task { await library.refresh() }
		}
		// the login opens from here while the settings are up (one sheet over the other)
		.sheet(isPresented: $loggingIn) { LoginSheet(web: web) }
		.confirmationDialog("Log out?", isPresented: $confirmingLogOut, titleVisibility: .visible) {
			Button("Log out", role: .destructive) {
				Task {
					loggingOut = true
					await web.logOut()
					await library.refresh()
					loggingOut = false
				}
			}
		} message: {
			Text("The app forgets the login. Notes stay on the server.")
		}
	}

	/// "Connected", "Not logged in", "Can't reach the server" (why: in the footer), or "Checking…".
	private var status: some View {
		let (text, icon): (String, String) =
			if library.refreshing || loggingOut { ("Checking…", "ellipsis") }
			else if library.failureText == nil { ("Connected", "checkmark.circle") }
			else if library.needsLogin { ("Not logged in", "person.crop.circle.badge.exclamationmark") }
			else { ("Can't reach the server", "exclamationmark.triangle") }
		return HStack {
			Text("Status")
			Spacer()
			Image(systemName: icon).foregroundStyle(.secondary)
			Text(text).foregroundStyle(.secondary)
		}
	}

	private func change() {
		guard let c = candidate else { return }
		server = c  // the shell forgets the old tree and loads the new one (`AppShell`)
		text = c
	}
}
