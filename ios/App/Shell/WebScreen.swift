// The web app's login in a WKWebView (docs/native_swift.md §3b): the app shows no web pages any
// more, but the login (Authelia) lives on the web, and the API calls take the web view's cookies
// (`Server.cookies()`). The login sheet loads the server's start page, which brings the login when
// there is one; every page of the server that finishes loading lets the shell try the API again.
import SwiftUI
import WebKit

@Observable
final class Web: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
	let view: WKWebView
	/// A page of the app's own server finished loading (after a login: try the API again).
	var onLoaded: (() -> Void)?

	override init() {
		let config = WKWebViewConfiguration()
		config.applicationNameForUserAgent = "CommonplaceApp"
		view = WKWebView(frame: .zero, configuration: config)
		super.init()
		view.navigationDelegate = self
		view.isInspectable = true
		// a login (or a renewed session) reaches the API calls at once
		WKWebsiteDataStore.default().httpCookieStore.add(self)
	}

	nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
		Task { @MainActor in await Server.cookies() }
	}

	/// The server's start page (the login comes first when there is one).
	func start() {
		guard let base = Server.url else { return }
		view.load(URLRequest(url: base))
	}

	/// Logs out: the web view's cookies and storage go (they belong to this server and its login
	/// only), and the API calls send none from now on.
	func logOut() async {
		await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
		view.load(URLRequest(url: URL(string: "about:blank")!))
		await Server.cookies()
	}

	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		if webView.url?.host() == Server.url?.host() { onLoaded?() }
	}
}

/// The login: the web view in a sheet; it closes itself once the API answers (`AppShell`).
struct LoginSheet: View {
	let web: Web
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			WebView(web: web)
				.ignoresSafeArea(edges: .bottom)
				.navigationTitle("Log in")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar { Button("Cancel") { dismiss() } }
		}
		.onAppear { web.start() }
	}
}

private struct WebView: UIViewRepresentable {
	let web: Web

	func makeUIView(context: Context) -> WKWebView { web.view }
	func updateUIView(_ view: WKWebView, context: Context) {}
}
