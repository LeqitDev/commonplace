// A tree file in a tab: QuickLook shows PDFs, images, audio/video and office files alike, from a
// local copy under the file's own name (`Files.local`). The bar has its name and Share.
import CommonplaceKit
import QuickLook
import SwiftUI

struct FileViewer: View {
	let fileId: String
	let file: FileMeta?
	@State private var url: URL?
	@State private var failure: String?

	var body: some View {
		Group {
			if let url {
				QuickLookView(url: url).ignoresSafeArea(edges: .bottom)
			} else if let failure {
				ContentUnavailableView {
					Label("Couldn't open the file", systemImage: "exclamationmark.triangle")
				} description: {
					Text(failure)
				} actions: {
					Button("Try again") { Task { await load() } }
				}
			} else if file == nil {
				ContentUnavailableView("File not found", systemImage: "questionmark.folder", description: Text("It may have been deleted."))
			} else {
				ProgressView().controlSize(.large)
			}
		}
		.navigationTitle(file?.name ?? "File")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			if let url { ShareLink(item: url) }
		}
		.task(id: file) { await load() }
	}

	private func load() async {
		guard let file, url == nil else { return }
		failure = nil
		do { url = try await Files.local(file) } catch { failure = error.localizedDescription }
	}
}

/// `QLPreviewController` for one file, embedded (no navigation bar of its own).
private struct QuickLookView: UIViewControllerRepresentable {
	let url: URL

	func makeCoordinator() -> Source { Source(url: url) }

	func makeUIViewController(context: Context) -> QLPreviewController {
		let c = QLPreviewController()
		c.dataSource = context.coordinator
		return c
	}

	func updateUIViewController(_ c: QLPreviewController, context: Context) {
		guard context.coordinator.url != url else { return }
		context.coordinator.url = url
		c.reloadData()
	}

	final class Source: NSObject, QLPreviewControllerDataSource {
		var url: URL
		init(url: URL) { self.url = url }
		func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
		func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
	}
}
