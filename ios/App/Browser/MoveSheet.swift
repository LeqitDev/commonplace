// "Move to…": every project root and folder of the notes tree (a folder can't go into itself or
// below itself, so those of the folders being moved are left out).
import CommonplaceKit
import SwiftUI

struct MoveSheet: View {
	let library: Library
	let nodes: [TreeNode]
	let pick: (_ projectId: String?, _ folderId: String?) -> Void
	@Environment(\.dismiss) private var dismiss

	private struct Target: Identifiable {
		var id: String
		var name: String
		var depth: Int
		var projectId: String?
		var folderId: String?
	}

	private var moving: [String] {
		nodes.compactMap { if case .folder(let f, _) = $0 { f.id } else { nil } }
	}

	private var targets: [Target] {
		var out: [Target] = []
		func walk(_ level: [TreeNode], _ projectId: String?, _ depth: Int) {
			for case .folder(let f, let children) in level {
				if moving.contains(where: { library.contains($0, f.id) }) { continue }
				out.append(Target(id: f.id, name: f.name, depth: depth, projectId: projectId, folderId: f.id))
				walk(children, projectId, depth + 1)
			}
		}
		for root in library.roots {
			out.append(Target(id: root.id, name: root.project?.name ?? "Unfiled", depth: 0, projectId: root.project?.id, folderId: nil))
			walk(root.children, root.project?.id, 1)
		}
		return out
	}

	private var title: String {
		nodes.count == 1 ? "Move “\(nodes[0].name)”" : "Move \(nodes.count) items"
	}

	var body: some View {
		NavigationStack {
			List(targets) { t in
				Button {
					pick(t.projectId, t.folderId)
				} label: {
					Label(t.name, systemImage: t.folderId == nil ? "tray" : "folder")
						.padding(.leading, CGFloat(t.depth) * 18)
				}
				.foregroundStyle(.primary)
			}
			.navigationTitle(title)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { Button("Cancel") { dismiss() } }
		}
	}
}
