// The Commonplace server: its URL (set on first launch, `UserDefaults["server"]`), the login's
// cookies taken from the web view (Authelia logs in inside it), and the JSON API
// (`/api/<coll>[/<id>]`, `/api/upload`). API requests keep no cookies of their own and don't
// follow redirects to other hosts: they send exactly the web view's cookies for the server (in
// a Cookie header), so cookies a login portal hands out to a request that isn't logged in (an
// anonymous session) can't collect and be sent ahead of the real session cookie later. A redirect
// to another host (the login), a 401 or an HTML answer where JSON was expected reads as "not
// logged in", with what was sent and answered.
import CommonplaceKit
import Foundation
import WebKit

enum Server {
	/// Demos (`-labSave <server>`, `-labOpen <server>`) talk to this server instead of the set one.
	nonisolated(unsafe) static var override: URL?

	/// A typed server address as stored: trimmed, without a trailing slash; nil without a host.
	static func normalized(_ text: String) -> String? {
		var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard URL(string: t)?.host() != nil else { return nil }
		while t.hasSuffix("/") { t.removeLast() }
		return t
	}

	static var url: URL? {
		if let override { return override }
		guard let s = UserDefaults.standard.string(forKey: "server"), !s.isEmpty else { return nil }
		return URL(string: s)
	}

	enum Failure: LocalizedError {
		/// `login`: what was sent and answered ("2 cookies (a, b) → HTTP 302 to auth.example.org").
		case noServer, status(Int, String), notFile(String), login(String)
		var errorDescription: String? {
			switch self {
			case .noServer: "No server set."
			case .status(let code, let what): "\(what) → HTTP \(code)"
			case .notFile(let what): "\(what) → not the file (not logged in?)"
			case .login(let why): "Not logged in: open a page of the web app to log in. (\(why))"
			}
		}
	}

	static func base() throws -> URL {
		guard let url else { throw Failure.noServer }
		return url
	}

	/// The web view's cookies, as last read (`cookies()`).
	private static var jar: [HTTPCookie] = []

	/// Reads the web view's cookies. WebKit's cookie store may never answer while no web view has
	/// run in this launch, so it gets three seconds; without an answer the last ones read stay.
	static func cookies() async {
		let store = WKWebsiteDataStore.default().httpCookieStore
		let found: [HTTPCookie]? = await withCheckedContinuation { done in
			let once = Once()
			store.getAllCookies { c in if once.claim() { done.resume(returning: c) } }
			DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if once.claim() { done.resume(returning: nil) } }
		}
		if let found { jar = found }
	}

	/// The cookies a browser would send to `url` (domain, path, secure, not expired).
	static func cookies(for url: URL) -> [HTTPCookie] {
		guard let host = url.host()?.lowercased() else { return [] }
		let path = url.path().isEmpty ? "/" : url.path()
		let now = Date()
		return jar.filter { c in
			if let e = c.expiresDate, e < now { return false }
			if c.isSecure && url.scheme != "https" { return false }
			var d = c.domain.lowercased()
			let wide = d.hasPrefix(".")
			if wide { d.removeFirst() }
			guard host == d || (wide && host.hasSuffix("." + d)) else { return false }
			return path.hasPrefix(c.path)
		}
		// the most specific path first, as browsers do
		.sorted { $0.path.count > $1.path.count }
	}

	/// API requests: no cookie store of their own, no redirects to other hosts.
	private static let session: URLSession = {
		let c = URLSessionConfiguration.default
		c.httpCookieStorage = nil
		c.httpShouldSetCookies = false
		c.httpCookieAcceptPolicy = .never
		return URLSession(configuration: c, delegate: StayOnHost(), delegateQueue: nil)
	}()

	/// The first of two callers wins.
	private final class Once: @unchecked Sendable {
		private var done = false
		private let lock = NSLock()
		func claim() -> Bool {
			lock.lock()
			defer { lock.unlock() }
			if done { return false }
			done = true
			return true
		}
	}

	/// A request to a path of the server (`api/notes`, `files/<id>`).
	static func request(
		_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: (any Encodable)? = nil, ifMatch: String? = nil
	) throws -> URLRequest {
		var url = try base().appending(path: path)
		if !query.isEmpty { url.append(queryItems: query) }
		var req = URLRequest(url: url)
		req.httpMethod = method
		if let json {
			req.setValue("application/json", forHTTPHeaderField: "Content-Type")
			req.httpBody = try JSONEncoder().encode(json)
		}
		if let ifMatch { req.setValue("\"\(ifMatch)\"", forHTTPHeaderField: "If-Match") }
		return req
	}

	/// What a request sent, for "not logged in".
	private static func sent(_ req: URLRequest) -> String {
		let names = req.url.map(cookies(for:))?.map(\.name) ?? []
		return names.isEmpty ? "no cookies sent" : "\(names.count) cookies sent (\(names.joined(separator: ", ")))"
	}

	@discardableResult
	static func send(_ req: URLRequest, _ what: String, allow: Set<Int> = []) async throws -> (Data, Int) {
		let (data, res) = try await response(req, what, allow: allow)
		return (data, res?.statusCode ?? 0)
	}

	/// `send` with the whole response (its headers).
	static func response(_ req: URLRequest, _ what: String, allow: Set<Int> = []) async throws -> (Data, HTTPURLResponse?) {
		var req = req
		req.httpShouldHandleCookies = false
		if let url = req.url {
			for (k, v) in HTTPCookie.requestHeaderFields(with: cookies(for: url)) { req.setValue(v, forHTTPHeaderField: k) }
		}
		let (data, res) = try await session.data(for: req)
		let http = res as? HTTPURLResponse
		let code = http?.statusCode ?? 0
		if (300..<400).contains(code), let to = http?.value(forHTTPHeaderField: "Location") {
			let host = URL(string: to, relativeTo: req.url)?.host() ?? to
			throw Failure.login("\(sent(req)); \(what) → HTTP \(code) to \(host)")
		}
		if code == 401 { throw Failure.login("\(sent(req)); \(what) → HTTP 401") }
		guard (200..<300).contains(code) || allow.contains(code) else { throw Failure.status(code, what) }
		return (data, http)
	}

	/// GET and decode JSON; an HTML page (a login) instead of JSON reads as `.login`.
	static func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as type: T.Type) async throws -> T {
		await cookies()
		let (data, res) = try await response(try request(path, query: query), "GET \(path)")
		if (res?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().hasPrefix("text/html") {
			throw Failure.login("GET \(path) → a web page, not data")
		}
		return try JSONDecoder().decode(T.self, from: data)
	}

	/// A list of a collection, leaving out docs that don't read as `T` (an old shape) rather than
	/// failing the whole list.
	static func list<T: Decodable>(_ coll: String, query: [URLQueryItem] = [], as type: T.Type) async throws -> [T] {
		try await get("api/\(coll)", query: query, as: [Lossy<T>].self).compactMap(\.value)
	}

	/// A list entry that may not read (then nil).
	private struct Lossy<T: Decodable>: Decodable {
		let value: T?
		init(from decoder: Decoder) throws { value = try? T(from: decoder) }
	}

	/// POST/PATCH/DELETE with a JSON body; returns the answer's body.
	@discardableResult
	static func write(_ method: String, _ path: String, _ body: (any Encodable)? = nil, _ what: String) async throws -> Data {
		await cookies()
		return try await send(try request(path, method: method, json: body), what).0
	}

	/// `POST /api/upload` as multipart: `file` plus the given fields; returns the response body.
	@discardableResult
	static func upload(file: Data, name: String, mime: String, fields: [(String, String)], _ what: String) async throws -> Data {
		await cookies()
		let boundary = UUID().uuidString
		var body = Data()
		for (k, v) in fields {
			body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".data(using: .utf8)!)
		}
		let filename = name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
		body.append(
			"--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n"
				.data(using: .utf8)!)
		body.append(file)
		body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
		var req = try request("api/upload", method: "POST")
		req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
		req.httpBody = body
		return try await send(req, what).0
	}
}

/// A redirect to another host (the login portal) isn't followed: the answer is the redirect.
/// (The completion-handler form: the async one crashes the Swift 6.2 compiler here.)
nonisolated final class StayOnHost: NSObject, URLSessionTaskDelegate, Sendable {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
	) {
		completionHandler(request.url?.host() == response.url?.host() ? request : nil)
	}
}
