// The ink note editor (docs/native_swift.md §3, §4a): our engine full screen under one top bar in
// Liquid Glass: the save status and undo/redo on the left, the tools and the active tool's options
// in the middle, Add and a "⋯" menu with the rest (pen settings, fingers draw, stats, 100 %,
// clear) on the right. The note saves itself 2 s after the last change, when it is left and when
// the app goes to the background. Results of copying, undo by gesture and zooming show briefly in
// a glass pill under the bar. Without a note (`-lab`) it is a scratch page for the demos.
import CommonplaceKit
import PhotosUI
import SwiftUI

@Observable
final class EditorModel {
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

	/// The note edited; nil = a scratch page (the lab's demos), never saved on its own.
	private(set) var noteId: String?
	/// Where the note sits in the tree: PDFs added from Files are uploaded beside it.
	private var place = Files.Place()
	/// Strokes of other kinds (PencilKit ones of older notes): not drawn, saved as they came.
	private var foreign: [InkStroke] = []

	init(noteId: String?) { self.noteId = noteId }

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

	/// A short line under the bar (zoom, undo, copy, failures); fades after a while.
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

	// MARK: opening and saving

	enum SaveState: Equatable {
		case opening, saved, edited, saving, failed(String)
	}
	private(set) var state = SaveState.saved
	/// Files being fetched or uploaded (adding, pasting).
	private(set) var busy = false
	/// Opened from the server: only then is the document the note's and may be saved over it.
	private var loaded = false
	private var dirty = false
	private var saving = false
	private var changedAt = Date.distantPast
	private var seen: Signature?
	private var watch: Task<Void, Never>?

	/// What changes with every edit: `version` with all but adding a stroke, which the count and
	/// the last id show.
	private struct Signature: Equatable {
		var version: Int
		var strokes: Int
		var last: Int?
		var items: Int
	}

	private var signature: Signature {
		let d = ink.doc
		return Signature(version: d.version, strokes: d.strokes.count, last: d.strokes.last?.id, items: d.items.count)
	}

	/// Opens the note (with its items' files; one that can't be fetched leaves its page white) and
	/// starts watching for changes.
	func load() async {
		guard let noteId, !loaded else { return }
		state = .opening
		do {
			guard let opened = try await NoteSync.open(noteId) else { throw NoteSync.Failure.gone }
			let missing = await fetch(files(of: opened.items))
			ink.open(opened.strokes, items: opened.items)
			if let c = Viewports.camera(noteId) { canvas.show(c) }  // where the note was left
			foreign = opened.foreign
			place = Files.Place(projectId: opened.note.projectId, folderId: opened.note.folderId)
			loaded = true
			seen = signature
			state = .saved
			if missing > 0 { flash("\(missing) files of this note couldn't be loaded.", seconds: 4) }
			if ProcessInfo.processInfo.arguments.contains("-demoStrokes") { ink.addDemo() }  // checks of autosave
			watch = Task { [weak self] in
				while !Task.isCancelled {
					try? await Task.sleep(for: .milliseconds(500))
					await self?.tick()
				}
			}
		} catch {
			state = .failed(error.localizedDescription)
		}
	}

	/// Remembers where the note's view is (zoom, position) for the next time it opens.
	func keepView() {
		if loaded, let noteId { Viewports.keep(noteId, ink.camera) }
	}

	/// Marks edits and saves 2 s after the last one (a failed save tries again after 30 s).
	private func tick() async {
		let s = signature
		if s != seen {
			seen = s
			dirty = true
			changedAt = Date()
			if !saving { state = .edited }
		}
		if dirty, !saving, Date().timeIntervalSince(changedAt) >= 2 { await save() }
	}

	/// Saves while there are unsaved edits (an edit during a save is saved right after it).
	func save() async {
		guard loaded, let noteId, !saving else { return }
		saving = true
		defer { saving = false }
		while dirty {
			dirty = false
			state = .saving
			do {
				try await NoteSync.save(ink.doc, id: noteId, keeping: foreign)
				state = dirty ? .edited : .saved
			} catch {
				dirty = true
				changedAt = Date().addingTimeInterval(28)
				state = .failed(error.localizedDescription)
				return
			}
		}
	}

	/// "Retry" after a failure: now, not in 30 s.
	func retry() async {
		if !loaded { return await load() }
		dirty = true
		await save()
	}

	/// The note is left or the app goes to the background: what is unsaved goes now.
	func flush(leaving: Bool) async {
		if leaving { watch?.cancel() }
		await tick()
		await save()
	}

	// MARK: the lab's demo note

	/// `-labSave`: the scratch page as the note `ink-lab` (created when missing).
	func saveLab() async -> String {
		do { return try await NoteSync.save(ink.doc, id: NoteSync.labId, create: true) } catch { return error.localizedDescription }
	}

	/// `-labOpen`: the note `ink-lab` on the scratch page.
	func openLab() async -> String {
		do {
			guard let opened = try await NoteSync.open(NoteSync.labId) else { return "No note \(NoteSync.labId)." }
			let missing = await fetch(files(of: opened.items))
			ink.open(opened.strokes, items: opened.items)
			return "Opened \(opened.strokes.count) strokes and \(opened.items.count) items" + (missing > 0 ? " (\(missing) files missing)." : ".")
		} catch {
			return error.localizedDescription
		}
	}

	// MARK: files

	/// The files the items show (file id → is a PDF).
	private func files(of items: [InkItem]) -> [String: Bool] {
		var out: [String: Bool] = [:]
		for item in items {
			switch item.content {
			case .pdf(let f, _): out[f] = true
			case .image(let f): out[f] = false
			default: break
			}
		}
		return out
	}

	/// Registers the files with the page cache; returns how many couldn't be fetched.
	private func fetch(_ files: [String: Bool]) async -> Int {
		var missing = 0
		for (f, pdf) in files {
			guard let data = try? await Files.data(f, kind: pdf ? .pdf : .image) else {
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
	func paste(at p: CGPoint) async {
		guard let clip = InkPasteboard.read() else { return }
		let need = clip.files.filter { !ink.pages.has($0.key) }
		if !need.isEmpty {
			busy = true
			let missing = await fetch(need)
			busy = false
			if missing > 0 { flash("\(missing) files of the copy couldn't be loaded.", seconds: 4) }
		}
		ink.paste(clip, at: p)
	}

	// MARK: adding

	/// Runs an add (a line for the user when it fails).
	private func adding(_ body: () async throws -> String?) async {
		busy = true
		defer { busy = false }
		do {
			if let failure = try await body() { flash(failure, seconds: 4) }
		} catch {
			flash(error.localizedDescription, seconds: 4)
		}
	}

	/// A PDF of the notes tree, by its file id.
	func addPdf(notes file: FileMeta) async {
		await adding {
			let data = try await Files.data(file.id, kind: .pdf)
			return ink.addPdf(file.id, data: data) == nil ? "“\(file.name)” isn't a PDF." : nil
		}
	}

	/// A PDF from Files: uploaded into the notes tree beside the note, then placed.
	func addPdf(url: URL) async {
		await adding {
			let scoped = url.startAccessingSecurityScopedResource()
			defer { if scoped { url.stopAccessingSecurityScopedResource() } }
			let data = try Data(contentsOf: url)
			guard PageCache.pageSizes(data) != nil else { return "“\(url.lastPathComponent)” isn't a PDF." }
			let id = try await Files.upload(data, name: url.lastPathComponent, mime: "application/pdf", tree: place)
			ink.addPdf(id, data: data)
			return nil
		}
	}

	/// An image from Photos: HEIC becomes JPEG; uploaded as a plain file, then placed.
	func addImage(_ item: PhotosPickerItem) async {
		await adding {
			guard let raw = try await item.loadTransferable(type: Data.self), let img = Files.webImage(raw) else {
				return "That picture couldn't be read."
			}
			let id = try await Files.upload(img.data, name: "Image.\(img.ext)", mime: img.mime, tree: nil)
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

struct NoteEditor: View {
	var demo = false
	@State private var model: EditorModel
	@State private var settings = NoteEditor.load()
	@State private var preset = ""
	@AppStorage("fingersDraw") private var fingers = false
	@State private var showStats = false
	@State private var editing = false
	@State private var clearing = false
	@State private var pickingNotesPdf = false
	@State private var pickingFile = false
	@State private var pickingImage = false
	@State private var photo: PhotosPickerItem?
	/// The editor's width: below 760 pt the tool options fold into one button.
	@State private var width: CGFloat = 1000
	@Environment(\.scenePhase) private var phase

	/// `noteId` nil: a scratch page (the lab's demos).
	init(noteId: String?, demo: Bool = false) {
		self.demo = demo
		_model = State(initialValue: EditorModel(noteId: noteId))
	}

	var body: some View {
		InkHost(
			model: model, settings: settings, fingers: fingers, demo: demo, tool: model.tool,
			eraserMode: model.eraserMode, eraserSize: model.eraserSize, lassoObjects: model.lassoObjects
		)
		.ignoresSafeArea(edges: .bottom)
		.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
		.overlay(alignment: .top) { pill }
		.overlay(alignment: .topLeading) { if showStats { stats } }
		.overlay {
			if model.state == .opening { ProgressView().controlSize(.large) }
		}
		.navigationBarTitleDisplayMode(.inline)
		.toolbar { toolbar }
		.task { await model.load() }
		.onDisappear {
			model.keepView()
			Task { [model] in await model.flush(leaving: true) }
		}
		.onChange(of: phase) { _, p in if p != .active { Task { await model.flush(leaving: false) } } }
		.onChange(of: settings) { _, s in NoteEditor.save(s) }
		.confirmationDialog("Clear all ink?", isPresented: $clearing, titleVisibility: .visible) {
			Button("Clear ink", role: .destructive) { model.clear() }
		} message: {
			Text("Pages and images stay. Undo brings the ink back.")
		}
		.sheet(isPresented: $pickingNotesPdf) {
			NotesPdfList { f in
				pickingNotesPdf = false
				Task { await model.addPdf(notes: f) }
			}
		}
		.fileImporter(isPresented: $pickingFile, allowedContentTypes: [.pdf]) { result in
			if case .success(let url) = result { Task { await model.addPdf(url: url) } }
		}
		.photosPicker(isPresented: $pickingImage, selection: $photo, matching: .images)
		.onChange(of: photo) { _, item in
			guard let item else { return }
			photo = nil
			Task { await model.addImage(item) }
		}
		// monochrome, after the web app: bar buttons in ink, not blue
		.tint(.primary)
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		if model.noteId != nil {
			ToolbarItem(placement: .topBarLeading) { status }
				.sharedBackgroundVisibility(.hidden)
		}
		ToolbarItemGroup(placement: .topBarLeading) {
			Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
			Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
		}
		// the tools draw their own glass (two groups that the active tool's options join)
		ToolbarItem(placement: .principal) { ToolGroups(model: model, settings: $settings, compact: width < 760) }
			.sharedBackgroundVisibility(.hidden)
		ToolbarItemGroup(placement: .topBarTrailing) {
			Menu {
				Button("PDF from notes…", systemImage: "doc.richtext") { pickingNotesPdf = true }
				Button("PDF from Files…", systemImage: "folder") { pickingFile = true }
				Button("Image…", systemImage: "photo") { pickingImage = true }
			} label: {
				if model.busy { ProgressView() } else { Image(systemName: "plus") }
			}
			Menu {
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

	/// "Saved" / "Edited" / "Saving…" quietly at the bar's start; a failure offers Retry.
	@ViewBuilder private var status: some View {
		switch model.state {
		case .failed(let why):
			Button {
				Task { await model.retry() }
			} label: {
				Label("Not saved · Retry", systemImage: "exclamationmark.triangle")
					.labelStyle(.titleAndIcon)
					.font(.footnote)
			}
			.help(why)
		default:
			Text(statusText).font(.footnote).foregroundStyle(.secondary).fixedSize()
		}
	}

	private var statusText: String {
		switch model.state {
		case .opening: "Opening…"
		case .saved: "Saved"
		case .edited: "Edited"
		case .saving: "Saving…"
		case .failed: ""
		}
	}

	private var pill: some View {
		Group {
			if let t = model.toast {
				Text(t)
					.font(.footnote.monospacedDigit())
					.padding(.horizontal, 12)
					.padding(.vertical, 6)
					.glassEffect(.regular, in: .capsule)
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
			.glassEffect(.regular, in: .capsule)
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

/// The tools in the middle of the top bar, in Liquid Glass: pen, eraser, select, insert space
/// (the active one an ink circle), then as a second group the active tool's options (the pen's
/// colours, the eraser's kind and size, what the lasso takes); the groups flow into each other as
/// the options change. The pen's width and shape are in Pen settings (they apply to new strokes).
private struct ToolGroups: View {
	@Bindable var model: EditorModel
	@Binding var settings: PenSettings
	/// Little room (a narrow window): the options fold into one button with a popover.
	var compact = false
	@Namespace private var glass
	@State private var folded = false

	private static let tools: [(InkTool, String, String)] = [
		(.pen, "pencil.tip", "Pen"), (.eraser, "eraser", "Eraser"), (.lasso, "lasso", "Select"),
		(.space, "arrow.up.and.down", "Insert space"),
	]
	private static let eraserSizes: [Float] = [5, 10, 20]

	var body: some View {
		GlassEffectContainer(spacing: 10) {
			HStack(spacing: 10) {
				HStack(spacing: 0) {
					ForEach(Self.tools, id: \.0) { tool, icon, name in
						Button { model.setTool(tool) } label: {
							Image(systemName: icon)
								.font(.system(size: 16, weight: .medium))
								.frame(width: 36, height: 36)
								.foregroundStyle(model.tool == tool ? Color(.systemBackground) : Color.primary)
								.background(Circle().fill(model.tool == tool ? Color.primary : .clear))
								.contentShape(Circle())
						}
						.accessibilityLabel(name)
					}
				}
				.padding(4)
				.glassEffect(.regular.interactive(), in: .capsule)
				.glassEffectID("tools", in: glass)
				if model.tool != .space {
					Group {
						if compact {
							Button { folded = true } label: { summary.frame(width: 36, height: 36).contentShape(Circle()) }
								.accessibilityLabel("Options")
								.popover(isPresented: $folded) {
									HStack(spacing: 0) { options }.padding(6).presentationCompactAdaptation(.popover)
								}
						} else {
							HStack(spacing: 0) { options }
						}
					}
					.padding(4)
					.glassEffect(.regular.interactive(), in: .capsule)
					.glassEffectID("options", in: glass)
				}
			}
		}
		.buttonStyle(.plain)
		.animation(.easeOut(duration: 0.2), value: model.tool)
	}

	/// The folded options' button: the pen's colour, the eraser's size, what the lasso takes.
	@ViewBuilder private var summary: some View {
		switch model.tool {
		case .pen: Circle().fill(Color(InkColors.ui(settings.color, opaque: true))).frame(width: 18, height: 18)
		case .eraser:
			Circle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.2)
				.frame(width: CGFloat(6 + model.eraserSize * 0.6), height: CGFloat(6 + model.eraserSize * 0.6))
		case .lasso: Image(systemName: model.lassoObjects ? "square.on.circle" : "scribble").font(.system(size: 15, weight: .medium))
		case .space: EmptyView()
		}
	}

	@ViewBuilder private var options: some View {
		switch model.tool {
		case .pen:
			ForEach(InkColors.all, id: \.0) { name, c in
				Button { settings.color = c } label: {
					Circle()
						.fill(Color(InkColors.ui(c, opaque: true)))
						.frame(width: 18, height: 18)
						.padding(3)
						.overlay(Circle().strokeBorder(Color.primary, lineWidth: settings.color == c ? 1.5 : 0))
						.frame(width: 32, height: 36)
						.contentShape(Rectangle())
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
						.frame(width: 30, height: 30)
						.background(Circle().fill(Color.primary.opacity(model.eraserSize == r ? 0.12 : 0)))
						.frame(width: 32, height: 36)
						.contentShape(Rectangle())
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

	private func chip(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Text(title)
				.font(.subheadline.weight(on ? .semibold : .regular))
				.foregroundStyle(on ? Color.primary : Color.secondary)
				.padding(.horizontal, 10)
				.frame(height: 30)
				.background(Capsule().fill(Color.primary.opacity(on ? 0.12 : 0)))
				.frame(height: 36)
				.contentShape(Rectangle())
		}
	}
}

/// The PDFs of the notes tree, to add one.
private struct NotesPdfList: View {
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
			do { files = try await Files.treePdfs() } catch { failure = error.localizedDescription }
		}
	}
}

/// The pen of new strokes: a preset, then every setting as a slider (drawn strokes keep theirs).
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
			} footer: {
				Text("Applies to new strokes; what is drawn keeps its pen.")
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
	let model: EditorModel
	let settings: PenSettings
	let fingers: Bool
	let demo: Bool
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
		c.onNotice = { [model] t in model.flash(t) }
		// the demos and checks run on the scratch page only
		let args = model.noteId == nil ? ProcessInfo.processInfo.arguments : []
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
			// with -labSave <server> (`Server.override`): the demo's PDF uploaded into the notes tree
			// (Unfiled) and its image as a plain file first (the items carry their ids), and the
			// result saved
			let saving = args.contains("-labSave")
			// after the first layout, which puts the view at 100 %
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
				let show = { [c] (cam: Camera) in c.show(cam) }
				guard saving else { return v.pdfDemo(show: show) }
				Task {
					var files = InkView.DemoFiles()
					do {
						files.pdf = try await Files.upload(files.pdfData, name: "Ink lab demo.pdf", mime: "application/pdf", tree: Files.Place())
						files.image = try await Files.upload(files.imageData, name: "Ink lab demo.png", mime: "image/png", tree: nil)
					} catch {
						return print("LAB save: upload failed: \(error.localizedDescription)")
					}
					print("LAB save: uploaded the PDF as \(files.pdf), the image as \(files.image)")
					v.pdfDemo(files: files, show: show) {
						Task { print("LAB save: \(await model.saveLab())") }
					}
				}
			}
		} else if args.contains("-labSave") {
			// Simulator: the edit demo, saved to the given server (output on the console)
			model.setTool(.lasso)
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
				v.editDemo()
				Task { print("LAB save: \(await model.saveLab())") }
			}
		} else if args.contains("-labOpen") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
				Task {
					print("LAB open: \(await model.openLab())")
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
		c.onPaste = { [model] p in Task { await model.paste(at: p) } }
		c.ink.settings = settings
		if c.fingers != fingers { c.fingers = fingers }
		c.ink.tool = tool
		c.ink.eraserMode = eraserMode
		c.ink.eraserSize = eraserSize
		c.ink.lassoObjects = lassoObjects
	}
}
