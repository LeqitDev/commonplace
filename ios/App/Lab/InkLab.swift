// Ink lab (docs/native_swift.md §4a), now the start of the note editor: our engine full screen,
// a floating tool palette at the bottom (tools, the pen's colours or the eraser's options, undo
// and redo), and a small top bar (Add, save, and a "⋯" menu with the rest: open, pen settings,
// fingers draw, stats, 100 %, clear). Results of saving, undo by gesture and zooming show briefly
// in a pill under the bar.
import CommonplaceKit
import PhotosUI
import SwiftUI

@Observable
final class LabModel {
	let canvas = InkCanvas()
	var ink: InkView { canvas.ink }
	var stats: InkStats?
	/// Zoom of the view in whole percent (only changes are published).
	var zoomPercent = 100
	private(set) var tool = InkTool.pen
	private var previousTool = InkTool.pen
	var eraserMode = EraserMode.stroke
	/// Eraser radius in screen points.
	var eraserSize: Float = 10
	/// The lasso's "Ink only / Ink + objects".
	var lassoObjects = false

	func setTool(_ t: InkTool) {
		guard t != tool else { return }
		previousTool = tool
		tool = t
	}

	/// Pencil double tap / squeeze, as set in the system settings.
	func pencilAction(_ action: UIPencilPreferredAction) {
		switch action {
		case .switchEraser: setTool(tool == .eraser ? previousTool : .eraser)
		case .switchPrevious: setTool(previousTool)
		default: break
		}
	}

	// MARK: the pill

	/// A short line under the bar (zoom, undo, sync results); fades after a while.
	private(set) var toast: String?
	private var toastStamp = 0

	func flash(_ text: String, seconds: Double = 1.5) {
		toastStamp += 1
		let stamp = toastStamp
		toast = text
		DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
			guard let self, self.toastStamp == stamp else { return }
			self.toast = nil
		}
	}

	func zoomed(_ z: Double) {
		let p = Int((z * 100).rounded())
		guard zoomPercent != p else { return }
		zoomPercent = p
		flash("\(p) %")
	}

	/// Buttons undo quietly; the gestures say what they did.
	func undo(said: Bool = false) {
		ink.undo()
		if said { flash("Undo") }
	}

	func redo(said: Bool = false) {
		ink.redo()
		if said { flash("Redo") }
	}

	// MARK: saving

	/// Save / open the strokes as the server's "Ink lab" note.
	var syncing = false
	/// The last sync's result (also flashed), for the `-labSave`/`-labOpen` console lines.
	var syncMessage: String?

	private func report(_ text: String) {
		syncMessage = text
		flash(text, seconds: 4)
	}

	func save(server: String) async {
		syncing = true
		defer { syncing = false }
		do { report(try await LabSync.save(ink.doc, server: server)) } catch { report(error.localizedDescription) }
	}

	/// The note's strokes and items, with the items' files (one that can't be fetched leaves its
	/// page white); returns the strokes' pen.
	func open(server: String) async -> PenSettings? {
		syncing = true
		defer { syncing = false }
		do {
			let (strokes, items, pen) = try await LabSync.open(server: server)
			var files: [String: Bool] = [:]  // file id → is a PDF
			for item in items {
				switch item.content {
				case .pdf(let f, _): files[f] = true
				case .image(let f): files[f] = false
				default: break
				}
			}
			let missing = await fetch(files, server: server)
			ink.open(strokes, items: items)
			report("Opened \(strokes.count) strokes and \(items.count) items" + (missing > 0 ? " (\(missing) files missing)." : "."))
			return pen
		} catch {
			report(error.localizedDescription)
			return nil
		}
	}

	/// Registers the files with the page cache (file id → is a PDF); returns how many couldn't be
	/// fetched.
	private func fetch(_ files: [String: Bool], server: String) async -> Int {
		var missing = 0
		for (f, pdf) in files {
			guard let data = try? await LabFiles.data(f, kind: pdf ? .pdf : .image, server: server) else {
				missing += 1
				continue
			}
			if pdf { ink.pages.addPdf(f, data: data) } else { ink.pages.addImage(f, data: data) }
		}
		return missing
	}

	// MARK: paste

	/// The clip on the pasteboard, centred on `p` (screen points); files of a clip from another
	/// note are fetched first.
	func paste(at p: CGPoint, server: String) async {
		guard let clip = InkPasteboard.read() else { return }
		let need = clip.files.filter { !ink.pages.has($0.key) }
		if !need.isEmpty {
			syncing = true
			let missing = await fetch(need, server: server)
			syncing = false
			if missing > 0 { flash("\(missing) files of the copy couldn't be loaded.", seconds: 4) }
		}
		ink.paste(clip, at: p)
	}

	// MARK: adding

	/// Runs an add (a line for the user when it fails).
	private func adding(_ body: () async throws -> String?) async {
		syncing = true
		defer { syncing = false }
		do {
			if let failure = try await body() { report(failure) }
		} catch {
			report(error.localizedDescription)
		}
	}

	/// A PDF of the notes tree, by its file id.
	func addPdf(notes file: FileMeta, server: String) async {
		await adding {
			let data = try await LabFiles.data(file.id, kind: .pdf, server: server)
			return ink.addPdf(file.id, data: data) == nil ? "“\(file.name)” isn't a PDF." : nil
		}
	}

	/// A PDF from Files: uploaded into the notes tree (Unfiled), then placed.
	func addPdf(url: URL, server: String) async {
		await adding {
			let scoped = url.startAccessingSecurityScopedResource()
			defer { if scoped { url.stopAccessingSecurityScopedResource() } }
			let data = try Data(contentsOf: url)
			guard PageCache.pageSizes(data) != nil else { return "“\(url.lastPathComponent)” isn't a PDF." }
			let id = try await LabFiles.upload(data, name: url.lastPathComponent, mime: "application/pdf", tree: true, server: server)
			ink.addPdf(id, data: data)
			return nil
		}
	}

	/// An image from Photos: HEIC becomes JPEG; uploaded as a plain file, then placed.
	func addImage(_ item: PhotosPickerItem, server: String) async {
		await adding {
			guard let raw = try await item.loadTransferable(type: Data.self), let img = LabFiles.webImage(raw) else {
				return "That picture couldn't be read."
			}
			let id = try await LabFiles.upload(img.data, name: "Image.\(img.ext)", mime: img.mime, tree: false, server: server)
			ink.addImage(id, data: img.data)
			return nil
		}
	}

	/// Removes all ink (one undo step; pages and images stay).
	func clear() {
		ink.clear()
		stats = nil
	}

	/// Back to 100 % with the document's (0,0) in the top-left corner.
	func resetView() { canvas.reset() }
}

struct InkLab: View {
	var demo = false
	@Environment(\.dismiss) private var dismiss
	@State private var model = LabModel()
	@State private var settings = InkLab.load()
	@State private var preset = ""
	@State private var fingers = false
	@State private var showStats = false
	@State private var editing = false
	@State private var clearing = false
	@State private var pickingNotesPdf = false
	@State private var pickingFile = false
	@State private var pickingImage = false
	@State private var photo: PhotosPickerItem?
	@AppStorage("server") private var server = ""

	var body: some View {
		NavigationStack {
			InkHost(
				model: model, settings: settings, fingers: fingers, demo: demo, server: server, tool: model.tool,
				eraserMode: model.eraserMode, eraserSize: model.eraserSize, lassoObjects: model.lassoObjects
			)
			.ignoresSafeArea(edges: .bottom)
			.overlay(alignment: .bottom) { ToolPalette(model: model, settings: $settings).padding(.bottom, 24) }
			.overlay(alignment: .top) { pill }
			.overlay(alignment: .topLeading) { if showStats { stats } }
			.navigationTitle("Ink lab")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { toolbar }
			.onChange(of: settings) { _, s in InkLab.save(s) }
			.confirmationDialog("Clear all ink?", isPresented: $clearing, titleVisibility: .visible) {
				Button("Clear ink", role: .destructive) { model.clear() }
			} message: {
				Text("Pages and images stay. Undo brings the ink back.")
			}
			.sheet(isPresented: $pickingNotesPdf) {
				NotesPdfList(server: server) { f in
					pickingNotesPdf = false
					Task { await model.addPdf(notes: f, server: server) }
				}
			}
			.fileImporter(isPresented: $pickingFile, allowedContentTypes: [.pdf]) { result in
				if case .success(let url) = result { Task { await model.addPdf(url: url, server: server) } }
			}
			.photosPicker(isPresented: $pickingImage, selection: $photo, matching: .images)
			.onChange(of: photo) { _, item in
				guard let item else { return }
				photo = nil
				Task { await model.addImage(item, server: server) }
			}
		}
		// monochrome, after the web app: bar buttons in ink, not blue
		.tint(.primary)
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItem(placement: .topBarLeading) {
			Button("Close") { dismiss() }
		}
		ToolbarItemGroup(placement: .topBarTrailing) {
			Menu {
				Button("PDF from notes…", systemImage: "doc.richtext") { pickingNotesPdf = true }
				Button("PDF from Files…", systemImage: "folder") { pickingFile = true }
				Button("Image…", systemImage: "photo") { pickingImage = true }
			} label: {
				Image(systemName: "plus")
			}
			Button {
				Task { await model.save(server: server) }
			} label: {
				if model.syncing { ProgressView() } else { Image(systemName: "icloud.and.arrow.up") }
			}
			.disabled(model.syncing)
			Menu {
				Button("Open “Ink lab” note", systemImage: "icloud.and.arrow.down") { Task { await open() } }
				Divider()
				Button("Pen settings…", systemImage: "slider.horizontal.3") { editing = true }
				Toggle("Fingers draw", systemImage: "hand.draw", isOn: $fingers)
				Toggle("Show stats", systemImage: "gauge.with.dots.needle.33percent", isOn: $showStats)
				Button("Zoom to 100 %", systemImage: "1.magnifyingglass") { model.resetView() }
				Button("Copy pen settings", systemImage: "doc.on.doc") {
					let enc = JSONEncoder()
					enc.outputFormatting = [.prettyPrinted, .sortedKeys]
					UIPasteboard.general.string = (try? enc.encode(settings)).flatMap { String(data: $0, encoding: .utf8) }
				}
				Divider()
				Button("Clear ink…", systemImage: "trash", role: .destructive) { clearing = true }
			} label: {
				Image(systemName: "ellipsis.circle")
			}
			.popover(isPresented: $editing) { SettingsForm(settings: $settings, preset: $preset) }
		}
	}

	/// Opens the note; the lab draws with the pen it was saved with (colour kept).
	private func open() async {
		guard var pen = await model.open(server: server) else { return }
		pen.color = settings.color
		pen.prediction = settings.prediction
		settings = pen
		preset = ""
	}

	private var pill: some View {
		Group {
			if let t = model.toast {
				Text(t)
					.font(.footnote.monospacedDigit())
					.padding(.horizontal, 12)
					.padding(.vertical, 6)
					.background(.regularMaterial, in: .capsule)
					.overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
					.padding(.top, 10)
					.transition(.opacity)
			}
		}
		.animation(.easeOut(duration: 0.2), value: model.toast)
		.allowsHitTesting(false)
	}

	private var stats: some View {
		var text = "\(model.zoomPercent) %"
		if let s = model.stats {
			text += " · \(Int(s.samplesPerSecond.rounded())) samples/s · "
				+ (s.medianMs > 0 ? "touch → screen median \(ms(s.medianMs)), p95 \(ms(s.p95Ms))" : "no screen times")
				+ " · \(s.frames) frames"
		}
		return Text(text)
			.font(.caption.monospacedDigit())
			.foregroundStyle(.secondary)
			.padding(.horizontal, 10)
			.padding(.vertical, 6)
			.background(.regularMaterial, in: .capsule)
			.padding(12)
			.allowsHitTesting(false)
	}

	private func ms(_ v: Double) -> String { String(format: "%.1f ms", v) }

	private static let key = "inkLab.settings"

	static func load() -> PenSettings {
		UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(PenSettings.self, from: $0) }
			?? PenSettings()
	}

	static func save(_ s: PenSettings) {
		UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: key)
	}
}

/// The floating tools: pen, eraser, select, insert space; then the active tool's options (the pen's
/// colours, the eraser's kind and size, what the lasso takes); then undo and redo. Monochrome: the
/// active tool is a filled ink circle. The pen's width is in Pen settings, since it shapes all ink
/// on the page (strokes keep only their colour).
private struct ToolPalette: View {
	@Bindable var model: LabModel
	@Binding var settings: PenSettings

	private static let tools: [(InkTool, String, String)] = [
		(.pen, "pencil.tip", "Pen"), (.eraser, "eraser", "Eraser"), (.lasso, "lasso", "Select"),
		(.space, "arrow.up.and.down", "Insert space"),
	]
	private static let eraserSizes: [Float] = [5, 10, 20]

	var body: some View {
		HStack(spacing: 2) {
			ForEach(Self.tools, id: \.0) { tool, icon, name in
				Button { model.setTool(tool) } label: {
					Image(systemName: icon)
						.font(.system(size: 17, weight: .medium))
						.frame(width: 40, height: 40)
						.foregroundStyle(model.tool == tool ? Color(.systemBackground) : Color.secondary)
						.background(Circle().fill(model.tool == tool ? Color.primary : .clear))
				}
				.accessibilityLabel(name)
			}
			if model.tool != .space {
				separator
				options
			}
			separator
			plain("arrow.uturn.backward", "Undo") { model.undo() }
			plain("arrow.uturn.forward", "Redo") { model.redo() }
		}
		.buttonStyle(.plain)
		.padding(.horizontal, 6)
		.padding(.vertical, 5)
		.background(.regularMaterial, in: .capsule)
		.overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
		.shadow(color: .black.opacity(0.12), radius: 14, y: 4)
		.animation(.easeOut(duration: 0.15), value: model.tool)
	}

	@ViewBuilder private var options: some View {
		switch model.tool {
		case .pen:
			ForEach(InkColors.all, id: \.0) { name, c in
				Button { settings.color = c } label: {
					Circle()
						.fill(Color(InkColors.ui(c, opaque: true)))
						.frame(width: 20, height: 20)
						.padding(4)
						.overlay(Circle().strokeBorder(Color.primary, lineWidth: settings.color == c ? 1.5 : 0))
						.frame(width: 36, height: 40)
				}
				.accessibilityLabel(name)
			}
		case .eraser:
			chip("Strokes", model.eraserMode == .stroke) { model.eraserMode = .stroke }
			chip("Precise", model.eraserMode == .precise) { model.eraserMode = .precise }
			ForEach(Self.eraserSizes, id: \.self) { r in
				Button { model.eraserSize = r } label: {
					Circle()
						.strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.2)
						.frame(width: CGFloat(6 + r * 0.6), height: CGFloat(6 + r * 0.6))
						.frame(width: 32, height: 32)
						.background(Circle().fill(Color.primary.opacity(model.eraserSize == r ? 0.1 : 0)))
						.frame(width: 34, height: 40)
				}
				.accessibilityLabel("Eraser size \(Int(r * 2)) pt")
			}
		case .lasso:
			chip("Ink", !model.lassoObjects) { model.lassoObjects = false }
			chip("Ink + objects", model.lassoObjects) { model.lassoObjects = true }
		case .space:
			EmptyView()
		}
	}

	private var separator: some View {
		Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 22).padding(.horizontal, 6)
	}

	private func plain(_ icon: String, _ name: String, _ action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary).frame(width: 38, height: 40)
		}
		.accessibilityLabel(name)
	}

	private func chip(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Text(title)
				.font(.subheadline.weight(on ? .semibold : .regular))
				.foregroundStyle(on ? Color.primary : Color.secondary)
				.padding(.horizontal, 10)
				.frame(height: 30)
				.background(Capsule().fill(Color.primary.opacity(on ? 0.1 : 0)))
				.frame(height: 40)
		}
	}
}

/// The PDFs of the notes tree, to add one.
private struct NotesPdfList: View {
	let server: String
	let pick: (FileMeta) -> Void
	@Environment(\.dismiss) private var dismiss
	@State private var files: [FileMeta]?
	@State private var failure: String?

	var body: some View {
		NavigationStack {
			Group {
				if let failure {
					Text(failure).foregroundStyle(.secondary)
				} else if let files {
					if files.isEmpty {
						Text("No PDFs in the notes.").foregroundStyle(.secondary)
					} else {
						List(files) { f in
							Button { pick(f) } label: {
								LabeledContent(f.name, value: ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file))
							}
						}
					}
				} else {
					ProgressView()
				}
			}
			.navigationTitle("PDF from notes")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { Button("Cancel") { dismiss() } }
		}
		.task {
			do { files = try await LabFiles.treePdfs(server: server) } catch { failure = error.localizedDescription }
		}
	}
}

/// The pen's shape, for all ink on the page: a preset, then every setting as a slider (changing
/// one redraws all strokes with it).
private struct SettingsForm: View {
	@Binding var settings: PenSettings
	/// The preset the settings came from ("" once a setting changed).
	@Binding var preset: String

	var body: some View {
		Form {
			Section {
				Picker("Preset", selection: Binding(get: { preset }, set: apply)) {
					if preset.isEmpty { Text("Custom").tag("") }
					ForEach(PenSettings.presets, id: \.name) { Text($0.name).tag($0.name) }
				}
			}
			Section {
				slider("Width", \.width, 0.5...12, "%.1f pt")
				slider("Pressure", \.pressure, 0...1, "%.2f")
				slider("Pressure curve", \.curve, 0.3...3, "%.2f")
				slider("Thinning by speed", \.thinning, 0...0.9, "%.2f")
			}
			Section {
				slider("Smoothing", \.streamline, 0...0.9, "%.2f")
				Toggle("Spline between samples", isOn: bind(\.spline))
				Toggle("Prediction", isOn: bind(\.prediction))
			}
			Section {
				slider("Taper start", \.taperStart, 0...60, "%.0f pt")
				slider("Taper end", \.taperEnd, 0...60, "%.0f pt")
			}
		}
		.frame(minWidth: 380, minHeight: 560)
	}

	/// A preset's shape with the current colour.
	private func apply(_ name: String) {
		guard var pen = PenSettings.presets.first(where: { $0.name == name })?.pen else { return }
		pen.color = settings.color
		settings = pen
		preset = name
	}

	private func bind<V>(_ path: WritableKeyPath<PenSettings, V>) -> Binding<V> {
		Binding(get: { settings[keyPath: path] }, set: { settings[keyPath: path] = $0; preset = "" })
	}

	private func slider(_ title: String, _ path: WritableKeyPath<PenSettings, Float>, _ range: ClosedRange<Float>, _ format: String) -> some View {
		VStack(alignment: .leading, spacing: 2) {
			HStack {
				Text(title)
				Spacer()
				Text(String(format: format, settings[keyPath: path])).monospacedDigit().foregroundStyle(.secondary)
			}
			Slider(value: bind(path), in: range)
		}
	}
}

private struct InkHost: UIViewRepresentable {
	let model: LabModel
	let settings: PenSettings
	let fingers: Bool
	let demo: Bool
	let server: String
	let tool: InkTool
	let eraserMode: EraserMode
	let eraserSize: Float
	let lassoObjects: Bool

	func makeUIView(context: Context) -> InkCanvas {
		let c = model.canvas
		let v = c.ink
		v.settings = settings
		v.onStats = { [model] s in model.stats = s }
		c.onPencilAction = { [model] a in model.pencilAction(a) }
		c.onZoom = { [model] z in model.zoomed(z) }
		c.onUndo = { [model] in model.undo(said: true) }
		c.onRedo = { [model] in model.redo(said: true) }
		let args = ProcessInfo.processInfo.arguments
		if args.contains("-labReplay") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) { v.replay() }
		} else if args.contains("-labStress") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) { v.stress(setCamera: { [c] cam in c.setCamera(cam) }) }
		} else if args.contains("-labPdfStress") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) { v.stress(pdf: true, setCamera: { [c] cam in c.setCamera(cam) }) }
		} else if args.contains("-labPdfOverview") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { v.pdfOverview(show: { [c] cam in c.show(cam) }) }
		} else if args.contains("-labPdfDemo") {
			// the lasso with objects, for the selection steps
			model.setTool(.lasso)
			model.lassoObjects = true
			// with -labSave <server>: the demo's PDF uploaded into the notes tree and its image as a
			// plain file first (the items carry their ids), and the result saved
			let server = args.firstIndex(of: "-labSave").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
			// after the first layout, which puts the view at 100 %
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
				let show = { [c] (cam: Camera) in c.show(cam) }
				guard let server else { return v.pdfDemo(show: show) }
				Task {
					var files = InkView.DemoFiles()
					do {
						files.pdf = try await LabFiles.upload(files.pdfData, name: "Ink lab demo.pdf", mime: "application/pdf", tree: true, server: server)
						files.image = try await LabFiles.upload(files.imageData, name: "Ink lab demo.png", mime: "image/png", tree: false, server: server)
					} catch {
						return print("LAB save: upload failed: \(error.localizedDescription)")
					}
					print("LAB save: uploaded the PDF as \(files.pdf), the image as \(files.image)")
					v.pdfDemo(files: files, show: show) {
						Task {
							await model.save(server: server)
							print("LAB save: \(model.syncMessage ?? "")")
						}
					}
				}
			}
		} else if let i = args.firstIndex(of: "-labSave"), i + 1 < args.count {
			// Simulator: the edit demo, saved to the given server (output on the console)
			model.setTool(.lasso)
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
				v.editDemo()
				Task {
					await model.save(server: args[i + 1])
					print("LAB save: \(model.syncMessage ?? "")")
				}
			}
		} else if let i = args.firstIndex(of: "-labOpen"), i + 1 < args.count {
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
				Task {
					_ = await model.open(server: args[i + 1])
					print("LAB open: \(model.syncMessage ?? "")")
					// the view the PDF demo ends with, to compare screenshots
					if args.contains("-labPdfView") { c.show(Camera(zoom: 0.22, translate: SIMD2(10, 10))) }
				}
			}
		} else if args.contains("-labEditDemo") {
			model.setTool(.lasso)
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { v.editDemo() }
		} else if demo {
			v.addDemo()
		}
		return c
	}

	func updateUIView(_ c: InkCanvas, context: Context) {
		c.onPaste = { [model, server] p in Task { await model.paste(at: p, server: server) } }
		c.ink.settings = settings
		if c.fingers != fingers { c.fingers = fingers }
		c.ink.tool = tool
		c.ink.eraserMode = eraserMode
		c.ink.eraserSize = eraserSize
		c.ink.lassoObjects = lassoObjects
	}
}
