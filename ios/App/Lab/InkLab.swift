// Ink lab (docs/native_swift.md): our engine on the left, PencilKit on the right, on the same
// ruled paper; fingers pan and zoom both. Every pen setting is a slider; changing one redraws all
// strokes with it, so one can write a line and tune until it feels right. "Copy settings" puts
// them on the pasteboard as JSON.
import CommonplaceKit
import PencilKit
import SwiftUI

@Observable
final class LabModel {
	let canvas = InkCanvas()
	var ink: InkView { canvas.ink }
	let pk = PKCanvasView()
	let paper = RuledPaper()
	var stats: InkStats?
	/// Zoom of our side in whole percent (only changes are published).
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

	func redo() { ink.redo() }

	/// Save / open the strokes as the server's "Ink lab" note (the line shown after it).
	var syncMessage: String?
	var syncing = false

	func save(server: String) async {
		syncing = true
		defer { syncing = false }
		do { syncMessage = try await LabSync.save(ink.doc, server: server) } catch { syncMessage = error.localizedDescription }
	}

	/// The note's strokes; returns their pen.
	func open(server: String) async -> PenSettings? {
		syncing = true
		defer { syncing = false }
		do {
			let (strokes, pen) = try await LabSync.open(server: server)
			ink.open(strokes)
			syncMessage = "Opened \(strokes.count) strokes."
			return pen
		} catch {
			syncMessage = error.localizedDescription
			return nil
		}
	}
	/// Which side got the last stroke (Undo acts there).
	var lastPencilKit = false
	private var pkCount = 0

	func undo() {
		if lastPencilKit, !pk.drawing.strokes.isEmpty {
			pk.drawing.strokes.removeLast()
		} else {
			ink.undo()
		}
	}

	func clear() {
		ink.clear()
		pk.drawing = PKDrawing()
		stats = nil
	}

	/// Both sides back to 100 % with the document's (0,0) in the top-left corner.
	func resetView() {
		canvas.reset()
		pk.setZoomScale(1, animated: false)
		pk.contentOffset = InkCanvas.origin
	}

	/// The PencilKit side's paper follows its scrolling and zooming.
	func pkMoved() {
		let z = Double(pk.zoomScale)
		let o = pk.contentOffset
		paper.camera = Camera(
			zoom: z, translate: SIMD2(Double(InkCanvas.origin.x) * z - Double(o.x), Double(InkCanvas.origin.y) * z - Double(o.y)))
	}

	/// Called by the PencilKit delegate.
	func pkChanged() {
		let n = pk.drawing.strokes.count
		if n > pkCount { lastPencilKit = true }
		pkCount = n
	}
}

struct InkLab: View {
	var demo = false
	@Environment(\.dismiss) private var dismiss
	@State private var model = LabModel()
	@State private var settings = InkLab.load()
	@State private var preset = ""
	@State private var fingers = false
	@State private var onlyOurs = false
	@State private var pkInk: PKInk.InkType = .pen
	@State private var editing = false
	@AppStorage("server") private var server = ""

	var body: some View {
		NavigationStack {
			HStack(spacing: 0) {
				InkHost(
					model: model, settings: settings, fingers: fingers, demo: demo, tool: model.tool, eraserMode: model.eraserMode,
					eraserSize: model.eraserSize, lassoObjects: model.lassoObjects)
					.overlay(alignment: .topLeading) { label("Ours") }
				if !onlyOurs {
					Rectangle().fill(.separator).frame(width: 1)
					PencilKitHost(
						model: model, ink: pkInk, settings: settings, fingers: fingers, tool: model.tool, eraserMode: model.eraserMode,
						eraserSize: model.eraserSize)
						.overlay(alignment: .topLeading) { label("PencilKit") }
				}
			}
			.ignoresSafeArea(edges: .bottom)
			.overlay(alignment: .bottomLeading) { hud }
			.navigationTitle("Ink lab")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar { toolbar }
			.onChange(of: settings) { _, s in InkLab.save(s) }
		}
	}

	@ToolbarContentBuilder
	private var toolbar: some ToolbarContent {
		ToolbarItemGroup(placement: .topBarLeading) {
			Button("Close") { dismiss() }
			Menu(preset.isEmpty ? "Preset" : preset) {
				ForEach(PenSettings.presets, id: \.name) { p in
					Button(p.name) {
						var pen = p.pen
						pen.color = settings.color
						settings = pen
						preset = p.name
					}
				}
			}
			Button { editing = true } label: { Image(systemName: "slider.horizontal.3") }
				.popover(isPresented: $editing) { SettingsForm(settings: $settings, model: model, onChange: { preset = "" }) }
			Picker("Tool", selection: Binding(get: { model.tool }, set: { model.setTool($0) })) {
				Image(systemName: "pencil.tip").tag(InkTool.pen)
				Image(systemName: "eraser").tag(InkTool.eraser)
				Image(systemName: "lasso").tag(InkTool.lasso)
			}
			.pickerStyle(.segmented)
			.frame(width: 150)
			Toggle(isOn: Binding(get: { model.lassoObjects }, set: { model.lassoObjects = $0 })) {
				Text(model.lassoObjects ? "Ink + objects" : "Ink only")
			}
			.help("What the lasso selects")
		}
		ToolbarItemGroup(placement: .topBarTrailing) {
			Picker("PencilKit ink", selection: $pkInk) {
				Text("Pen").tag(PKInk.InkType.pen)
				Text("Monoline").tag(PKInk.InkType.monoline)
				Text("Fountain").tag(PKInk.InkType.fountainPen)
				Text("Pencil").tag(PKInk.InkType.pencil)
			}
			.pickerStyle(.menu)
			.disabled(onlyOurs)
			Toggle(isOn: $onlyOurs) { Image(systemName: "rectangle.lefthalf.filled") }
				.help("Only ours")
			Toggle(isOn: $fingers) { Image(systemName: "hand.draw") }
				.help("Fingers draw too")
			Button("100 %") { model.resetView() }
			Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
			Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
			Button("Clear") { model.clear() }
			Menu {
				Button("Save to “Ink lab” note") { Task { await model.save(server: server) } }
				Button("Open “Ink lab” note") { Task { await open() } }
			} label: {
				if model.syncing { ProgressView() } else { Image(systemName: "icloud.and.arrow.up") }
			}
			Button("Copy settings") {
				let enc = JSONEncoder()
				enc.outputFormatting = [.prettyPrinted, .sortedKeys]
				UIPasteboard.general.string = (try? enc.encode(settings)).flatMap { String(data: $0, encoding: .utf8) }
			}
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

	private func label(_ text: String) -> some View {
		Text(text).font(.caption).foregroundStyle(.secondary).padding(8)
	}

	private var hud: some View {
		var text = "\(model.zoomPercent) %"
		if let m = model.syncMessage { text += " · " + m }
		if let s = model.stats {
			text += " · \(Int(s.samplesPerSecond.rounded())) samples/s · "
				+ (s.medianMs > 0 ? "touch → screen median \(ms(s.medianMs)), p95 \(ms(s.p95Ms))" : "no screen times")
				+ " · \(s.frames) frames"
		}
		return Text(text)
			.font(.caption.monospacedDigit())
			.padding(.horizontal, 10)
			.padding(.vertical, 6)
			.background(.regularMaterial, in: .capsule)
			.padding(12)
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

private struct SettingsForm: View {
	@Binding var settings: PenSettings
	@Bindable var model: LabModel
	var onChange: () -> Void

	private static let colors: [(String, [Float])] = [
		("Black", [0.08, 0.08, 0.1, 1]), ("Blue", [0.1, 0.25, 0.75, 1]), ("Red", [0.8, 0.15, 0.15, 1]),
		("Green", [0.1, 0.5, 0.3, 1]), ("Highlighter", [1, 0.85, 0.1, 0.4]),
	]

	var body: some View {
		Form {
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
			Section {
				Picker("Colour", selection: bind(\.color)) {
					ForEach(Self.colors, id: \.0) { Text($0.0).tag($0.1) }
				}
			}
			Section("Eraser") {
				Picker("Erases", selection: $model.eraserMode) {
					Text("Whole strokes").tag(EraserMode.stroke)
					Text("Precisely").tag(EraserMode.precise)
				}
				.pickerStyle(.segmented)
				VStack(alignment: .leading, spacing: 2) {
					HStack {
						Text("Size")
						Spacer()
						Text(String(format: "%.0f pt", model.eraserSize * 2)).monospacedDigit().foregroundStyle(.secondary)
					}
					Slider(value: $model.eraserSize, in: 3...40)
				}
			}
		}
		.frame(minWidth: 380, minHeight: 560)
	}

	private func bind<V>(_ path: WritableKeyPath<PenSettings, V>) -> Binding<V> {
		Binding(get: { settings[keyPath: path] }, set: { settings[keyPath: path] = $0; onChange() })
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
	let tool: InkTool
	let eraserMode: EraserMode
	let eraserSize: Float
	let lassoObjects: Bool

	func makeUIView(context: Context) -> InkCanvas {
		let c = model.canvas
		let v = c.ink
		v.settings = settings
		v.onStats = { [model] s in model.stats = s }
		v.onStroke = { [model] in model.lastPencilKit = false }
		c.onPencilAction = { [model] a in model.pencilAction(a) }
		c.onZoom = { [model] z in
			let p = Int((z * 100).rounded())
			if model.zoomPercent != p { model.zoomPercent = p }
		}
		let args = ProcessInfo.processInfo.arguments
		if args.contains("-labReplay") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) { v.replay() }
		} else if args.contains("-labStress") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) { v.stress(setCamera: { [c] cam in c.setCamera(cam) }) }
		} else if args.contains("-labPdfStress") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) { v.stress(pdf: true, setCamera: { [c] cam in c.setCamera(cam) }) }
		} else if args.contains("-labPdfDemo") {
			// the lasso with objects, for the selection steps
			model.setTool(.lasso)
			model.lassoObjects = true
			// after the first layout, which puts the view at 100 %
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { v.pdfDemo(show: { [c] cam in c.show(cam) }) }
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
		c.ink.settings = settings
		if c.fingers != fingers { c.fingers = fingers }
		c.ink.tool = tool
		c.ink.eraserMode = eraserMode
		c.ink.eraserSize = eraserSize
		c.ink.lassoObjects = lassoObjects
	}
}

private struct PencilKitHost: UIViewRepresentable {
	let model: LabModel
	let ink: PKInk.InkType
	let settings: PenSettings
	let fingers: Bool
	let tool: InkTool
	let eraserMode: EraserMode
	let eraserSize: Float

	func makeCoordinator() -> Coordinator { Coordinator(model: model) }

	func makeUIView(context: Context) -> UIView {
		let host = UIView()
		host.clipsToBounds = true
		model.paper.frame = host.bounds
		model.paper.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		host.addSubview(model.paper)
		let pk = model.pk
		pk.backgroundColor = .clear
		pk.isOpaque = false
		pk.overrideUserInterfaceStyle = .light
		pk.isScrollEnabled = true
		pk.contentSize = CGSize(width: InkCanvas.side, height: InkCanvas.side)
		pk.minimumZoomScale = 0.1
		pk.maximumZoomScale = 8
		pk.contentInsetAdjustmentBehavior = .never
		pk.showsHorizontalScrollIndicator = false
		pk.showsVerticalScrollIndicator = false
		pk.frame = host.bounds
		pk.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		pk.delegate = context.coordinator
		host.addSubview(pk)
		DispatchQueue.main.async { [model] in
			model.pk.contentOffset = InkCanvas.origin
			model.pkMoved()
		}
		return host
	}

	func updateUIView(_ host: UIView, context: Context) {
		let c = settings.color
		let color = UIColor(red: CGFloat(c[0]), green: CGFloat(c[1]), blue: CGFloat(c[2]), alpha: CGFloat(c[3]))
		let range = ink.validWidthRange
		let width = min(max(CGFloat(settings.width), range.lowerBound), range.upperBound)
		switch tool {
		case .pen: model.pk.tool = PKInkingTool(ink, color: color, width: width)
		case .eraser: model.pk.tool = PKEraserTool(eraserMode == .stroke ? .vector : .bitmap, width: CGFloat(eraserSize * 2))
		case .lasso: model.pk.tool = PKLassoTool()
		}
		model.pk.drawingPolicy = fingers ? .anyInput : .pencilOnly
	}

	final class Coordinator: NSObject, PKCanvasViewDelegate {
		let model: LabModel
		init(model: LabModel) { self.model = model }
		func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { model.pkChanged() }
		func scrollViewDidScroll(_ scrollView: UIScrollView) { model.pkMoved() }
		func scrollViewDidZoom(_ scrollView: UIScrollView) { model.pkMoved() }
	}
}

/// White paper with the same rules as the Metal side's, following the PencilKit canvas's camera.
final class RuledPaper: UIView {
	var camera = Camera() { didSet { if camera != oldValue { setNeedsDisplay() } } }

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .white
		contentMode = .redraw
	}

	required init?(coder: NSCoder) { fatalError() }

	override func draw(_ rect: CGRect) {
		guard let ctx = UIGraphicsGetCurrentContext() else { return }
		// rules every 32 document pt, faded out when zoomed far out (as the Metal paper)
		let z = camera.zoom
		let fade = min(max((z - 0.25) / 0.15, 0), 1)
		guard fade > 0 else { return }
		let c = InkView.rule
		let mix = { (v: Float) in CGFloat(1 - (1 - Double(v)) * fade * fade * (3 - 2 * fade)) }
		ctx.setStrokeColor(red: mix(c[0]), green: mix(c[1]), blue: mix(c[2]), alpha: 1)
		ctx.setLineWidth(max(0.8 * z, 0.5 / max(traitCollection.displayScale, 1)))
		let gap = Double(InkView.ruleGap)
		var k = ((-camera.translate.y / z) / gap).rounded(.down)
		while true {
			let y = k * gap * z + camera.translate.y
			if y > Double(bounds.height) { break }
			ctx.move(to: CGPoint(x: 0, y: y))
			ctx.addLine(to: CGPoint(x: bounds.width, y: y))
			k += 1
		}
		ctx.strokePath()
	}
}
