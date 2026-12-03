// M0 (docs/native_swift.md §4): the open questions, checked on the iPad. Removed once answered.
//  1. A huge PKCanvasView with an item layer under it that follows scrolling and zooming.
//  2. PKStroke → JSON → PKStroke loses nothing (all inks, lasso moves, bitmap eraser masks),
//     derived stroke ids are unique, and how big a dense page is.
//  3. Login through Authelia in a web view, then API calls with its cookie (LoginTest.swift).
//  4. The web's outline next to PencilKit: "Upload" writes the drawing as an ink note.
// "Ink lab" (or `-lab`, `-labDemo`) opens our own ink engine next to PencilKit (Lab/).
import CommonplaceKit
import PDFKit
import PencilKit
import SwiftUI

struct SpikeView: View {
	@State private var model = SpikeModel()
	@State private var report: String?
	@State private var login = false
	@State private var lab = ProcessInfo.processInfo.arguments.contains("-lab")
	@AppStorage("server") private var server = ""

	var body: some View {
		NavigationStack {
			CanvasHost(model: model)
				.ignoresSafeArea()
				.navigationTitle("M0 spike")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItemGroup(placement: .topBarLeading) {
						Menu("Canvas \(model.side.formatted()) pt") {
							ForEach([50_000.0, 1_000_000, 10_000_000], id: \.self) { s in
								Button("\(s.formatted()) pt") { model.resize(s) }
							}
						}
						Toggle(isOn: $model.fingers) { Image(systemName: "hand.draw") }
							.help("Fingers draw too")
					}
					ToolbarItemGroup(placement: .topBarTrailing) {
						Button("Round trip") { report = model.roundTrip(replace: false) }
						Button("Replace with round trip") { report = model.roundTrip(replace: true) }
						Button("Upload") { Task { report = await model.upload(server: server) } }
						Button("Login test") { login = true }
						Button("Ink lab") { lab = true }
					}
				}
				.sheet(item: Binding(get: { report.map(Report.init) }, set: { report = $0?.text })) { r in
					NavigationStack {
						ScrollView { Text(r.text).font(.body.monospaced()).textSelection(.enabled).padding() }
							.toolbar {
								Button("Copy") { UIPasteboard.general.string = r.text }
								Button("Done") { report = nil }
							}
					}
				}
				.sheet(isPresented: $login) { LoginTest(server: $server) }
				// the spike's tool picker would float over the lab
				.onChange(of: lab) { _, open in model.picker.setVisible(!open, forFirstResponder: model.canvas) }
				.fullScreenCover(isPresented: $lab) {
					InkLab(demo: ProcessInfo.processInfo.arguments.contains("-labDemo"))
				}
				.task { await demo() }
		}
	}
}

extension SpikeView {
	/// Launch arguments for the Simulator: `-demo` draws a stroke per ink and prints the round
	/// trip report, `-upload <server>` then writes it as note `m0-spike` (output on the console).
	func demo() async {
		let args = ProcessInfo.processInfo.arguments
		guard args.contains("-demo") else { return }
		model.addDemoStrokes()
		print("M0 round trip\n" + model.roundTrip(replace: false))
		if let i = args.firstIndex(of: "-upload"), i + 1 < args.count {
			print("M0 upload\n" + (await model.upload(server: args[i + 1])))
		}
	}
}

private struct Report: Identifiable {
	let text: String
	var id: String { text }
}

@Observable
final class SpikeModel {
	let canvas = PKCanvasView()
	let items = UIView()
	let picker = PKToolPicker()
	private(set) var side = 1_000_000.0
	var fingers = false { didSet { canvas.drawingPolicy = fingers ? .anyInput : .pencilOnly } }
	/// Where the note's (0,0) sits on the canvas.
	var origin: CGPoint { CGPoint(x: side / 2, y: side / 2) }

	init() {
		canvas.drawingPolicy = .pencilOnly
		canvas.backgroundColor = .clear
		canvas.isOpaque = false
		canvas.minimumZoomScale = 0.1
		canvas.maximumZoomScale = 8
		canvas.contentInsetAdjustmentBehavior = .never
		// the layer's own coordinates are note coordinates; only its transform moves
		items.layer.anchorPoint = .zero
		items.layer.position = .zero
		items.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
		addTestItems()
	}

	func resize(_ s: Double) {
		let strokes = StrokeCoding.encode(canvas.drawing.strokes, origin: origin)
		side = s
		canvas.contentSize = CGSize(width: s, height: s)
		canvas.drawing = PKDrawing(strokes: strokes.map { StrokeCoding.decode($0, origin: origin) })
		centre()
	}

	/// The note's (0,0) near the top-left of the view.
	func centre() {
		let z = canvas.zoomScale
		canvas.contentOffset = CGPoint(x: origin.x * z - 80, y: origin.y * z - 80)
		follow()
	}

	/// The item layer takes the canvas's offset and zoom: screen = (note + origin) · zoom − offset.
	func follow() {
		let z = canvas.zoomScale
		let o = canvas.contentOffset
		items.transform = CGAffineTransform(
			a: z, b: 0, c: 0, d: z, tx: origin.x * z - o.x, ty: origin.y * z - o.y)
	}

	private func addTestItems() {
		let image = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 200)).image { ctx in
			UIColor.systemTeal.withAlphaComponent(0.25).setFill()
			ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
			("image item at (40, 320)" as NSString).draw(
				at: CGPoint(x: 16, y: 16), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
		}
		let view = UIImageView(image: image)
		view.frame = CGRect(x: 40, y: 320, width: 320, height: 200)
		items.addSubview(view)

		let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
			ctx.beginPage()
			for i in 0..<40 {
				("PDF line \(i): small text stays sharp when zoomed in" as NSString).draw(
					at: CGPoint(x: 48, y: 48 + i * 18), withAttributes: [.font: UIFont.systemFont(ofSize: 11)])
			}
		}
		if let doc = PDFDocument(data: data), let page = doc.page(at: 0) {
			let pdf = PdfPageView(page: page, document: doc)
			pdf.frame = CGRect(x: 420, y: 320, width: 297.5, height: 421)
			items.addSubview(pdf)
		}
	}

	/// One wavy stroke per ink, widths and force varying along it.
	func addDemoStrokes() {
		let inks: [(PKInk.InkType, UIColor)] = [
			(.pen, .black), (.pencil, .darkGray), (.marker, .systemYellow), (.fountainPen, .systemBlue),
			(.monoline, .systemRed), (.watercolor, .systemGreen), (.crayon, .systemPurple),
		]
		var strokes: [PKStroke] = inks.enumerated().map { row, ink in
				let points = (0..<48).map { (i: Int) -> PKStrokePoint in
					let x = CGFloat(i) * 8
					let y = CGFloat(row) * 70 + sin(x / 30) * 18
					let w: CGFloat = (ink.0 == .marker ? 16 : 2.5) + CGFloat(i % 12) * 0.35
					return PKStrokePoint(
						location: CGPoint(x: origin.x + 40 + x, y: origin.y + 40 + y), timeOffset: Double(i) * 0.012,
						size: CGSize(width: w, height: w), opacity: 1, force: 0.4 + CGFloat(i % 12) / 20,
						azimuth: .pi / 4, altitude: .pi / 3)
				}
				return PKStroke(
					ink: PKInk(ink.0, color: ink.1),
					path: PKStrokePath(controlPoints: points, creationDate: Date().addingTimeInterval(Double(row))),
					transform: .identity, mask: nil, randomSeed: UInt32(row + 1))
			}
		// the pen rotated as by the lasso, and the marker with a hole from the pixel eraser
		var rotated = strokes[0]
		let p = rotated.path[0].location
		rotated.transform = CGAffineTransform(translationX: -p.x, y: -p.y)
			.concatenating(CGAffineTransform(rotationAngle: 0.21))
			.concatenating(CGAffineTransform(translationX: p.x, y: p.y + 7 * 70))
		var erased = strokes[2]
		let r = erased.renderBounds
		let mask = UIBezierPath(rect: CGRect(x: r.minX, y: r.minY, width: r.width * 0.4, height: r.height))
		mask.append(UIBezierPath(ovalIn: CGRect(x: r.minX + r.width * 0.55, y: r.minY, width: r.width * 0.45, height: r.height)))
		erased.mask = mask
		erased.transform = CGAffineTransform(translationX: 0, y: 6 * 70)
		strokes += [rotated, erased]
		canvas.drawing = PKDrawing(strokes: strokes)
	}

	// MARK: 2. round trip

	func roundTrip(replace: Bool) -> String {
		let strokes = canvas.drawing.strokes
		guard !strokes.isEmpty else { return "Draw something first." }
		let coded = StrokeCoding.encode(strokes, origin: origin)
		var lines: [String] = []
		do {
			let json = try JSONEncoder().encode(InkTile(strokes: coded))
			let decoded = try JSONDecoder().decode(InkTile.self, from: json)
			let back = decoded.strokes.map { StrokeCoding.decode($0, origin: origin) }
			let tiles = Tiles.bucket(coded)
			let sizes = try tiles.mapValues { try Tiles.data($0).count }

			lines.append("strokes: \(strokes.count), points: \(strokes.map(\.path.count).reduce(0, +))")
			lines.append("inks: \(Set(coded.map(\.ink)).sorted().joined(separator: ", "))")
			lines.append("ids unique: \(Set(coded.map(\.id)).count == coded.count) (\(coded.filter { $0.id.contains("-") && $0.id.split(separator: "-").count > 2 }.count) split pieces)")
			lines.append("masked strokes: \(strokes.filter { $0.mask != nil }.count), with transform: \(coded.filter { $0.t != nil }.count)")
			lines.append("points with secondaryScale ≠ 1: \(strokes.flatMap { Array($0.path) }.filter { $0.secondaryScale != 1 }.count)")
			lines.append("JSON: \(json.count) bytes for all, \(json.count / max(1, strokes.count)) per stroke")
			lines.append("tiles: " + sizes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value / 1024) KB" }.joined(separator: ", "))

			var worst = 0.0
			for (a, b) in zip(strokes, back) {
				let d = max(
					abs(a.renderBounds.minX - b.renderBounds.minX), abs(a.renderBounds.minY - b.renderBounds.minY),
					abs(a.renderBounds.width - b.renderBounds.width), abs(a.renderBounds.height - b.renderBounds.height))
				worst = max(worst, d)
				if a.ink.inkType != b.ink.inkType || a.path.count != b.path.count || a.randomSeed != b.randomSeed
					|| StrokeCoding.baseId(a) != StrokeCoding.baseId(b)
				{
					lines.append("DIFF in stroke \(StrokeCoding.baseId(a)): ink/points/seed/id")
				}
			}
			lines.append("render bounds: worst difference \(String(format: "%.3f", worst)) pt")
			lines.append("pixels: \(pixelDiff(PKDrawing(strokes: strokes), PKDrawing(strokes: back)))")
			// which step costs what: no rounding (same origin), no re-basing (rounded, origin 0)
			let unrounded = StrokeCoding.encode(strokes, origin: origin, quantize: false)
				.map { StrokeCoding.decode($0, origin: origin) }
			let unmoved = StrokeCoding.encode(strokes, origin: .zero).map { StrokeCoding.decode($0, origin: .zero) }
			lines.append("  without rounding: \(pixelDiff(PKDrawing(strokes: strokes), PKDrawing(strokes: unrounded)))")
			lines.append("  without re-basing: \(pixelDiff(PKDrawing(strokes: strokes), PKDrawing(strokes: unmoved)))")
			// baseline: the same stroke rebuilt from its own points, no JSON, no rounding
			for (a, b) in zip(strokes, back) {
				let same = PKStroke(
					ink: a.ink, path: PKStrokePath(controlPoints: Array(a.path), creationDate: a.path.creationDate),
					transform: a.transform, mask: a.mask, randomSeed: a.randomSeed)
				let name = a.ink.inkType.rawValue.replacingOccurrences(of: StrokeCoding.inkPrefix, with: "")
					+ (a.mask != nil ? " (mask)" : "") + (a.transform != .identity ? " (transform)" : "")
				lines.append(
					"  \(name): \(pixelDiff(PKDrawing(strokes: [a]), PKDrawing(strokes: [b]))), rebuilt alone: \(pixelDiff(PKDrawing(strokes: [a]), PKDrawing(strokes: [same])))")
			}
			if replace { canvas.drawing = PKDrawing(strokes: back) }
		} catch {
			lines.append("error: \(error)")
		}
		return lines.joined(separator: "\n")
	}

	/// Share of pixels that differ by more than 8/255 in some channel.
	private func pixelDiff(_ a: PKDrawing, _ b: PKDrawing) -> String {
		let rect = a.bounds.union(b.bounds)
		guard rect.width * rect.height < 40_000_000,
			let x = bitmap(a.image(from: rect, scale: 1)), let y = bitmap(b.image(from: rect, scale: 1)),
			x.count == y.count
		else { return "too large to compare" }
		var differ = 0
		for i in stride(from: 0, to: x.count, by: 4)
		where (0..<4).contains(where: { abs(Int(x[i + $0]) - Int(y[i + $0])) > 8 }) {
			differ += 1
		}
		return String(format: "%.4f%% differ", Double(differ) / Double(x.count / 4) * 100)
	}

	private func bitmap(_ image: UIImage) -> [UInt8]? {
		guard let cg = image.cgImage else { return nil }
		var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
		let ok = bytes.withUnsafeMutableBytes { buf in
			CGContext(
				data: buf.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8,
				bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
				bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
				.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)) != nil
		}
		return ok ? bytes : nil
	}

	// MARK: 4. upload as an ink note ("M0 spike"), to compare with the web viewer

	func upload(server: String) async -> String {
		guard let base = URL(string: server), !server.isEmpty else { return "Set the server URL in Login test." }
		let id = "m0-spike"
		do {
			var tiles: [String: String] = [:]
			for (key, tile) in Tiles.bucket(StrokeCoding.encode(canvas.drawing.strokes, origin: origin)) {
				let data = try Tiles.data(tile)
				let fileId = Tiles.id(note: id, data: data)
				try await uploadFile(base, id: fileId, data: data)
				tiles[key] = fileId
			}
			var req = URLRequest(url: base.appending(path: "api/notes"))
			req.httpMethod = "POST"
			req.setValue("application/json", forHTTPHeaderField: "Content-Type")
			req.httpBody = try JSONEncoder().encode(
				SpikeNote(id: id, title: "M0 spike", type: "ink", ink: InkDoc(tiles: tiles)))
			let (_, res) = try await URLSession.shared.data(for: req)
			return "POST /api/notes → \((res as? HTTPURLResponse)?.statusCode ?? 0), \(tiles.count) tiles.\nOpen \(base.appending(path: "notes/\(id)")) in a browser."
		} catch {
			return "error: \(error)"
		}
	}

	private struct SpikeNote: Encodable {
		let id, title, type: String
		let ink: InkDoc
	}

	private func uploadFile(_ base: URL, id: String, data: Data) async throws {
		let boundary = UUID().uuidString
		var body = Data()
		func field(_ name: String, _ value: String) {
			body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
		}
		field("id", id)
		body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"tile.json\"\r\nContent-Type: application/json\r\n\r\n".data(using: .utf8)!)
		body.append(data)
		body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
		var req = URLRequest(url: base.appending(path: "api/upload"))
		req.httpMethod = "POST"
		req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
		let (_, res) = try await URLSession.shared.upload(for: req, from: body)
		guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
	}
}

/// The canvas over the item layer; the canvas's scroll delegate moves the layer along.
struct CanvasHost: UIViewRepresentable {
	let model: SpikeModel

	func makeCoordinator() -> Coordinator { Coordinator(model: model) }

	func makeUIView(context: Context) -> UIView {
		let host = UIView()
		host.backgroundColor = .systemBackground
		host.clipsToBounds = true
		host.addSubview(model.items)
		model.canvas.frame = host.bounds
		model.canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		model.canvas.delegate = context.coordinator
		host.addSubview(model.canvas)
		DispatchQueue.main.async {
			model.canvas.contentSize = CGSize(width: model.side, height: model.side)
			model.centre()
			model.picker.addObserver(model.canvas)
			model.picker.setVisible(!ProcessInfo.processInfo.arguments.contains("-lab"), forFirstResponder: model.canvas)
			model.canvas.becomeFirstResponder()
		}
		return host
	}

	func updateUIView(_ view: UIView, context: Context) {}

	final class Coordinator: NSObject, PKCanvasViewDelegate {
		let model: SpikeModel
		init(model: SpikeModel) { self.model = model }
		func scrollViewDidScroll(_ scrollView: UIScrollView) { model.follow() }
		func scrollViewDidZoom(_ scrollView: UIScrollView) { model.follow() }
	}
}

/// A PDF page drawn by PDFKit in tiles, so it stays sharp at any zoom of the item layer.
final class PdfPageView: UIView {
	override class var layerClass: AnyClass { CATiledLayer.self }
	// read by draw(_:), which CATiledLayer calls on background threads
	nonisolated(unsafe) private let page: PDFPage
	/// A page holds its document weakly.
	private let document: PDFDocument?
	nonisolated(unsafe) private var size = CGSize.zero

	init(page: PDFPage, document: PDFDocument) {
		self.page = page
		self.document = document
		super.init(frame: .zero)
		backgroundColor = .white
		(layer as! CATiledLayer).levelsOfDetail = 4
		(layer as! CATiledLayer).levelsOfDetailBias = 6
	}

	required init?(coder: NSCoder) { fatalError() }

	override func layoutSubviews() {
		super.layoutSubviews()
		size = bounds.size
	}

	nonisolated override func draw(_ rect: CGRect) {
		guard let ctx = UIGraphicsGetCurrentContext(), size.width > 0 else { return }
		let box = page.bounds(for: .mediaBox)
		ctx.translateBy(x: 0, y: size.height)
		ctx.scaleBy(x: size.width / box.width, y: -size.height / box.height)
		page.draw(with: .mediaBox, to: ctx)
	}
}
