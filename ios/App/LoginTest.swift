// M0 question 3: log in through Authelia in a web view, hand its cookies to URLSession, call the API.
import SwiftUI
import WebKit

struct LoginTest: View {
	@Binding var server: String
	@State private var shown: URL?
	@State private var result = ""
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			VStack(spacing: 0) {
				HStack {
					TextField("https://commonplace.example.org", text: $server)
						.textContentType(.URL).keyboardType(.URL).autocorrectionDisabled()
						.textInputAutocapitalization(.never).textFieldStyle(.roundedBorder)
						.onSubmit { shown = URL(string: server) }
					Button("Open") { shown = URL(string: server) }
					Button("Test API") { Task { result = await testApi() } }
				}
				.padding()
				if !result.isEmpty {
					Text(result).font(.callout.monospaced()).textSelection(.enabled)
						.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
				}
				if let shown { WebLogin(url: shown) } else { Spacer() }
			}
			.navigationTitle("Login test")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { Button("Done") { dismiss() } }
		}
	}

	private func testApi() async -> String {
		guard let base = URL(string: server) else { return "No server URL." }
		let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
		for c in cookies { HTTPCookieStorage.shared.setCookie(c) }
		do {
			let (data, res) = try await URLSession.shared.data(from: base.appending(path: "api/projects"))
			let http = res as? HTTPURLResponse
			let moved = http?.url?.host() != base.host() ? " → redirected to \(http?.url?.host() ?? "?") (not logged in?)" : ""
			return """
				\(cookies.count) cookies copied (\(cookies.map(\.name).joined(separator: ", ")))
				GET /api/projects → \(http?.statusCode ?? 0)\(moved)
				\(String(decoding: data.prefix(200), as: UTF8.self))
				"""
		} catch {
			return "error: \(error)"
		}
	}
}

struct WebLogin: UIViewRepresentable {
	let url: URL

	func makeUIView(context: Context) -> WKWebView {
		let config = WKWebViewConfiguration()
		config.applicationNameForUserAgent = "CommonplaceApp"
		let view = WKWebView(frame: .zero, configuration: config)
		view.load(URLRequest(url: url))
		return view
	}

	func updateUIView(_ view: WKWebView, context: Context) {
		if view.url == nil { view.load(URLRequest(url: url)) }
	}
}
