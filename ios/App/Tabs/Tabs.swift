// The open tabs (docs/native_swift.md §3b): ink notes and tree files, in the order they were opened,
// one shown at a time, or none = the library. `last` is the tab the library's "back" button returns
// to. Kept between launches. Only the shown tab is a live editor; a note's view (zoom, position)
// is kept per note (`Viewports`), so coming back to a tab finds it where it was left.
import Foundation

enum Tab: Codable, Hashable, Identifiable {
	case ink(String)
	case file(String)

	/// The note's or file's id.
	var id: String {
		switch self {
		case .ink(let id), .file(let id): id
		}
	}
}

@Observable
final class Tabs {
	private(set) var items: [Tab] = []
	/// The tab on screen; nil = the library.
	private(set) var shown: Tab?
	/// The tab shown last (the library's way back).
	private(set) var last: Tab?

	private struct Stored: Codable {
		var items: [Tab]
		var shown: Tab?
		var last: Tab?
	}

	init() {
		guard let d = UserDefaults.standard.data(forKey: "tabs"), let s = try? JSONDecoder().decode(Stored.self, from: d) else { return }
		(items, shown, last) = (s.items, s.shown, s.last)
	}

	private func store() {
		UserDefaults.standard.set(try? JSONEncoder().encode(Stored(items: items, shown: shown, last: last)), forKey: "tabs")
	}

	/// Shows the tab, opening it after the others when it isn't open yet.
	func open(_ t: Tab) {
		if !items.contains(t) { items.append(t) }
		shown = t
		last = t
		store()
	}

	/// To the library (the tabs stay open).
	func home() {
		shown = nil
		store()
	}

	/// From the library back to the last tab.
	func back() {
		guard let t = last ?? items.last else { return }
		open(t)
	}

	/// Closes a tab; when it was on screen its neighbour takes its place (the library after the last).
	func close(_ t: Tab) {
		guard let i = items.firstIndex(of: t) else { return }
		items.remove(at: i)
		if shown == t { shown = items.isEmpty ? nil : items[min(i, items.count - 1)] }
		if last == t { last = shown ?? items.last }
		if let s = shown { last = s }
		store()
	}

	/// Closes the tabs of these notes/files (deleted).
	func close(ids: Set<String>) {
		for t in items where ids.contains(t.id) { close(t) }
	}
}

/// The view of each ink note as last left (zoom, translation), kept between launches.
enum Viewports {
	private static let key = "viewports"

	static func camera(_ noteId: String) -> Camera? {
		guard let v = (UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]])?[noteId], v.count == 3 else { return nil }
		return Camera(zoom: v[0], translate: SIMD2(v[1], v[2]))
	}

	static func keep(_ noteId: String, _ c: Camera) {
		var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]] ?? [:]
		all[noteId] = [c.zoom, c.translate.x, c.translate.y]
		UserDefaults.standard.set(all, forKey: key)
	}
}
