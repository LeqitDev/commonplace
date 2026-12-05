// The strip above a tab's content: the library button, then the open tabs (icon, title, ×) in a
// row that scrolls when they don't fit. Monochrome: the shown tab is a quiet filled capsule.
import SwiftUI

struct TabStrip: View {
	let tabs: Tabs
	let library: Library

	var body: some View {
		HStack(spacing: 6) {
			Button {
				tabs.home()
			} label: {
				Image(systemName: "square.grid.2x2").font(.system(size: 15, weight: .medium)).frame(width: 36, height: 32)
			}
			.buttonStyle(.plain)
			.accessibilityLabel("Library")
			Divider().frame(height: 18)
			ScrollViewReader { reader in
				ScrollView(.horizontal, showsIndicators: false) {
					HStack(spacing: 4) {
						ForEach(tabs.items) { t in chip(t).id(t) }
					}
				}
				.onAppear { if let s = tabs.shown { reader.scrollTo(s) } }
				.onChange(of: tabs.shown) { _, s in if let s { withAnimation { reader.scrollTo(s) } } }
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 5)
		.background(.bar)
		.overlay(alignment: .bottom) { Divider() }
	}

	private func chip(_ t: Tab) -> some View {
		let on = tabs.shown == t
		return HStack(spacing: 6) {
			Image(systemName: t.icon(library)).font(.footnote).foregroundStyle(.secondary)
			Text(t.title(library)).font(.subheadline.weight(on ? .medium : .regular)).lineLimit(1).frame(maxWidth: 180, alignment: .leading)
			Button {
				tabs.close(t)
			} label: {
				Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 20, height: 20)
			}
			.buttonStyle(.plain)
			.accessibilityLabel("Close \(t.title(library))")
		}
		.padding(.leading, 10)
		.padding(.trailing, 4)
		.frame(height: 32)
		.background(on ? Color.primary.opacity(0.09) : .clear, in: .capsule)
		.contentShape(.capsule)
		.onTapGesture { tabs.open(t) }
	}
}

extension Tab {
	/// The note's title or the file's name (as the library has it).
	func title(_ library: Library) -> String {
		switch self {
		case .ink(let id): library.note(id).map { $0.title.isEmpty ? "Untitled" : $0.title } ?? "Note"
		case .file(let id): library.file(id)?.name ?? "File"
		}
	}

	func icon(_ library: Library) -> String {
		switch self {
		case .ink: "pencil.and.scribble"
		case .file(let id): Thumbnail.symbol(library.file(id)?.mime ?? "")
		}
	}
}
