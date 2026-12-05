// A tile's picture in the library: a folder, an ink note (a page with the pen), or a tree file's
// QuickLook thumbnail (PDFs and images up to 30 MB are fetched for it; other files only when they
// are in the cache already), else the file type's symbol.
import CommonplaceKit
import QuickLookThumbnailing
import SwiftUI

struct Thumbnail: View {
	let node: TreeNode
	@State private var image: UIImage?
	@Environment(\.displayScale) private var scale

	/// Generated thumbnails of this launch, by file id.
	private static let made = NSCache<NSString, UIImage>()

	var body: some View {
		ZStack {
			switch node {
			case .folder:
				Image(systemName: "folder.fill").font(.system(size: 64, weight: .light)).foregroundStyle(.secondary)
			case .note:
				page { Image(systemName: "pencil.and.scribble").font(.system(size: 30, weight: .light)).foregroundStyle(.secondary) }
			case .file(let x):
				if let image {
					Image(uiImage: image).resizable().scaledToFit()
						.clipShape(.rect(cornerRadius: 4))
						.overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator, lineWidth: 0.5))
						.shadow(color: .black.opacity(0.06), radius: 3, y: 1)
				} else {
					page { Image(systemName: Self.symbol(x.mime)).font(.system(size: 30, weight: .light)).foregroundStyle(.secondary) }
				}
			}
		}
		.frame(width: 120, height: 120)
		.task(id: node.id) { await load() }
	}

	/// A blank page (ink notes, files without a picture).
	private func page(_ mark: () -> some View) -> some View {
		RoundedRectangle(cornerRadius: 6)
			.fill(Color(.secondarySystemGroupedBackground))
			.overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator, lineWidth: 0.5))
			.frame(width: 92, height: 116)
			.overlay { mark() }
	}

	private func load() async {
		guard case .file(let x) = node else { return }
		if let i = Self.made.object(forKey: x.id as NSString) { return image = i }
		let fetchable = (x.mime == "application/pdf" || x.mime.hasPrefix("image/")) && x.size <= 30 << 20
		guard fetchable || Files.isCached(x.id), let url = try? await Files.local(x) else { return }
		let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 120, height: 120), scale: scale, representationTypes: .thumbnail)
		guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) else { return }
		Self.made.setObject(rep.uiImage, forKey: x.id as NSString)
		image = rep.uiImage
	}

	/// SF Symbols for a file type.
	static func symbol(_ mime: String) -> String {
		if mime == "application/pdf" { return "doc.richtext" }
		if mime.hasPrefix("image/") { return "photo" }
		if mime.hasPrefix("video/") { return "film" }
		if mime.hasPrefix("audio/") { return "waveform" }
		return "doc"
	}
}

extension TreeNode {
	var name: String {
		switch self {
		case .folder(let f, _): f.name
		case .note(let n): n.title.isEmpty ? "Untitled" : n.title
		case .file(let x): x.name
		}
	}
}

extension Color {
	/// "#rrggbb" (the web's project colours); grey when it doesn't read.
	init(hex: String) {
		let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
		guard h.count >= 6, let v = UInt32(h.prefix(6), radix: 16) else {
			self = .gray
			return
		}
		self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
	}
}
