// The web app in one shared WKWebView: markdown notes, files, calendar, mail … everything the app
// doesn't draw itself. The page knows it runs in the app by the `commonplace` message handler
// (src/lib/native.ts): it hides its own switcher and notes tree, posts `{ apps }` (the app
// entries that are on) and `{ open: id }` when an ink note is opened (search, links). Logging in
// (Authelia) happens here too: the page simply shows the login; after it the API calls take the
// cookies (`Server.cookies()`).
import SwiftUI
import WebKit

/// An entry of the web's switcher (`apps()` in src/lib/apps.svelte.ts).
struct WebApp: Codable, Hashable {
	var label: String
	var href: String
}

@Observable
final class Web: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKHTTPCookieStoreObserver {
	let view: WKWebView
	/// The app entries the web posted (kept between launches).
	private(set) var apps: [WebApp] = Web.storedApps()
	/// `{ open: id }`: an ink note to open natively.
	var onOpen: ((String) -> Void)?
	/// A page of the app's own server finished loading (after a login: refresh the tree).
	var onLoaded: (() -> Void)?
	/// The path last asked for (`load`), to skip loading the same page again.
	private var asked: String?

	override init() {
		let config = WKWebViewConfiguration()
		config.applicationNameForUserAgent = "CommonplaceApp"
		view = WKWebView(frame: .zero, configuration: config)
		super.init()
		config.userContentController.add(self, name: "commonplace")
		view.navigationDelegate = self
		view.allowsBackForwardNavigationGestures = true
		view.isInspectable = true
		// a login (or a renewed session) reaches the API calls at once
		WKWebsiteDataStore.default().httpCookieStore.add(self)
	}

	nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
		Task { @MainActor in await Server.cookies() }
	}

	/// Shows a path of the web app (`/calendar`, `/notes/<id>`).
	func load(_ path: String, force: Bool = false) {
		guard let base = Server.url, force || path != asked else { return }
		asked = path
		view.load(URLRequest(url: base.appending(path: path)))
	}

	func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
		guard let body = message.body as? [String: Any] else { return }
		if let id = body["open"] as? String {
			onOpen?(id)
		}
		if let list = body["apps"] as? [[String: Any]] {
			let parsed = list.compactMap { a -> WebApp? in
				guard let label = a["label"] as? String, let href = a["href"] as? String else { return nil }
				return WebApp(label: label, href: href)
			}
			if parsed != apps {
				apps = parsed
				UserDefaults.standard.set(try? JSONEncoder().encode(parsed), forKey: "webApps")
			}
		}
	}

	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		if webView.url?.host() == Server.url?.host() { onLoaded?() }
	}

	/// The web's last list, else the usual entries until the first page posts its own.
	private static func storedApps() -> [WebApp] {
		if let d = UserDefaults.standard.data(forKey: "webApps"), let a = try? JSONDecoder().decode([WebApp].self, from: d) {
			return a
		}
		return [
			WebApp(label: "Calendar", href: "/calendar"), WebApp(label: "Tasks", href: "/tasks"),
			WebApp(label: "Mail", href: "/mail"), WebApp(label: "Review", href: "/review"),
			WebApp(label: "Stats", href: "/stats"), WebApp(label: "Settings", href: "/settings"),
		]
	}
}

struct WebScreen: UIViewRepresentable {
	let web: Web

	func makeUIView(context: Context) -> WKWebView { web.view }
	func updateUIView(_ view: WKWebView, context: Context) {}
}
