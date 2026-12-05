// Ink editor: our own ink engine on Metal (the note editor's ink view).
// The strokes and their editing live in `InkDocument` (CommonplaceKit); this view draws them,
// handles the Pencil and the tools (pen, eraser, lasso) and paces frames.
// Strokes are in document points; the camera (`screen = doc · zoom + translate`, set by the scroll
// view of `InkCanvas`) is applied on the GPU, so panning and zooming re-rasterise nothing. Finished
// strokes sit in GPU buffers per 1024 pt tile, in drawing order (`DocStroke.z`). They are drawn
// in that order as runs: consecutive strokes of one opaque colour form a run, a translucent
// stroke is a run of its own (it composites alone, as each stroke is its own path on the web).
// A run is drawn as coverage (max blending, so overlapping capsules leave no seams) into a
// coverage texture and composited in its colour, both within the run's box on screen (scissor).
// Items (PDF pages, images) lie between the paper and the ink: textured quads from `PageCache`.
// The overlays (settling strokes, the selection with its own affine, the live stroke) come last.
// When the document changes, only the tiles of strokes that came or went are rebuilt, from
// segments cached by stroke id.
// At most one frame per display refresh and never more than one on the GPU: a touch draws at once
// if that frame is free, else the display link (or the end of the frame on the GPU) draws it. The
// live stroke grows in an `InkBuilder`; a finished stroke stays an overlay until the Pencil's late
// force values are in, then joins its tile.
import CommonplaceKit
import ImageIO
import Metal
import QuartzCore
import UIKit
import simd

struct InkStats: Equatable {
	var samplesPerSecond = 0.0
	var medianMs = 0.0
	var p95Ms = 0.0
	var frames = 0
}

/// `screen = doc · zoom + translate` (points).
struct Camera: Equatable {
	var zoom = 1.0
	var translate = SIMD2<Double>(0, 0)

	func toDoc(_ p: CGPoint) -> SIMD2<Float> {
		SIMD2(Float((Double(p.x) - translate.x) / zoom), Float((Double(p.y) - translate.y) / zoom))
	}

	func toScreen(_ p: SIMD2<Float>) -> CGPoint {
		CGPoint(x: Double(p.x) * zoom + translate.x, y: Double(p.y) * zoom + translate.y)
	}
}

enum InkTool: String, CaseIterable {
	case pen, eraser, lasso, space
}

enum EraserMode: String, CaseIterable {
	case stroke, precise
}

/// The selection on screen, for the canvas's overlay and the touch routing.
struct SelectionFrame {
	/// Corners (top-left, top-right, bottom-right, bottom-left), screen points.
	var quad: [CGPoint]
	var scaleHandle: CGPoint
	var rotateHandle: CGPoint
	/// A handle or the selection is being dragged.
	var dragging: Bool
	/// False while items are selected (they only move and scale): no rotate handle.
	var canRotate: Bool
	/// A dragged page of a laid-out PDF: the cell it would drop into (screen corners), when that
	/// isn't its own.
	var drop: [CGPoint]?
}

final class InkView: UIView {
	override class var layerClass: AnyClass { CAMetalLayer.self }
	private var metal: CAMetalLayer { layer as! CAMetalLayer }

	let doc = InkDocument()

	/// The pen of new strokes; drawn strokes keep their own (`DocStroke.pen`), so a change only
	/// reaches the live stroke.
	var settings = PenSettings() {
		didSet {
			guard settings != oldValue else { return }
			doc.settings = settings
			requestFrame()
		}
	}
	var camera = Camera() {
		didSet {
			guard camera != oldValue else { return }
			requestFrame()
			onOverlay?()
			cameraMoved()
		}
	}
	var tool = InkTool.pen {
		didSet {
			guard tool != oldValue else { return }
			deselect()
			lasso = []
			space = nil
			onOverlay?()
		}
	}
	var eraserMode = EraserMode.stroke
	/// Eraser radius in screen points.
	var eraserSize: Float = 10
	var fingers = false
	/// The lasso's "Ink + objects": it also selects items, and a tap selects the item under it.
	var lassoObjects = false
	/// After a stroke: its sample rate and touch → screen times.
	var onStats: ((InkStats) -> Void)?
	var onStroke: (() -> Void)?
	/// The lasso, eraser or selection changed (the canvas redraws its overlay).
	var onOverlay: (() -> Void)?

	// live stroke
	private var active: UITouch?
	private enum Mode { case draw, erase, lasso, drag, tap, space }
	private var mode = Mode.draw
	private var live: InkBuilder?
	/// Segments between `live.stable` points; `used` of those points are in it.
	private var liveSegs: [Segment] = []
	private var used = 0
	private var predicted: [InkSample] = []
	/// estimationUpdateIndex → (stroke id, sample) of samples whose force is still an estimate;
	/// the live stroke has id `liveId`.
	private var pending: [Int: (Int, Int)] = [:]
	private let liveId = -1
	/// Finished strokes (ids) still waiting for forces (drawn as overlay), with a deadline.
	private var settling: [Int: CFTimeInterval] = [:]

	// eraser, lasso and insert space
	private(set) var lasso: [SIMD2<Float>] = []
	/// The insert-space drag: where the pen went down and is now (document points), and the axis
	/// once the first 8 pt of movement decided it.
	private var space: (from: SIMD2<Float>, to: SIMD2<Float>, axis: SpaceAxis?)?
	private(set) var eraserAt: SIMD2<Float>?
	private var lastErase: SIMD2<Float>?
	/// Where a finger tap (`.tap`) went down.
	private var tapAt: CGPoint?

	// selection: strokes out of the tiles, drawn with `selT` on top of their own transforms;
	// selected items are drawn with `selT` in the item layer, their attached strokes are in
	// `selection`
	private(set) var selection: [Int] = []
	private(set) var selectedItems: [String] = []
	private var selBox = InkBox(lo: .zero, hi: .zero)
	private var selT = Affine.identity
	/// The selection as runs (in order): buffer, segment count, colour.
	private var selBuffers: [(MTLBuffer, Int, [Float])] = []
	private enum Drag {
		case move(start: SIMD2<Float>)
		case scale(anchor: SIMD2<Float>, from: Float)
		case rotate(centre: SIMD2<Float>, from: Float)
	}
	private var drag: Drag?
	private var dragStart = Affine.identity

	// tiles
	private var segs: [Int: [Segment]] = [:]
	private var tiles: [TileKey: Tile] = [:]
	private var tileOf: [Int: TileKey] = [:]
	private var stale: Set<Int> = []
	private var allStale = true
	/// Strokes settled, selected or deselected: they move into or out of the tiles.
	private var tilesDirty = true
	private var syncedVersion = -1
	/// The finished strokes in the tiles as runs, in drawing order.
	private var runs: [Run] = []

	// frames
	private var link: CADisplayLink?
	private var dirty = false
	private var inFlight = 0
	private var drewThisTick = false
	private var renderTimes: [Double] = []
	private var gpuTimes: [Double] = []
	private var strokeId = 0
	private var latencies: [Double] = []
	private var frames = 0

	private let device: MTLDevice
	private let queue: MTLCommandQueue
	private let coverage: MTLRenderPipelineState
	private let paper: MTLRenderPipelineState
	private let ink: MTLRenderPipelineState
	private let wipe: MTLRenderPipelineState
	private let itemPipeline: MTLRenderPipelineState
	private let sampler: MTLSamplerState
	/// Under a page until its texture is there.
	private let white: MTLTexture
	/// Textures of the items' content (PDF pages, images).
	let pages: PageCache
	/// Bumped on every camera change; the sharpening waits until it stays for 150 ms.
	private var cameraStamp = 0
	private var coverageTexture: MTLTexture?
	/// Apple GPUs draw a frame in one render pass, the composite reading the coverage from tile
	/// memory; the Simulator can't read render targets in a shader, so there each run is two
	/// passes through a coverage texture (same picture, slower with many runs).
	private let onePass: Bool

	static let rule: [Float] = [0.82, 0.84, 0.88, 1]
	static let ruleGap: CGFloat = 32

	init() {
		let device = MTLCreateSystemDefaultDevice()!
		self.device = device
		queue = device.makeCommandQueue()!
		let lib = try! device.makeLibrary(source: Self.shaders, options: nil)
		// one render pass draws everything: attachment 0 is the drawable, attachment 1 the
		// coverage (memoryless: it lives in tile memory only); each pipeline writes one of them.
		// Without it (Simulator) the passes have one attachment each.
		func pipeline(_ vertex: String, _ fragment: String, writes target: Int, _ blend: String?, one: Bool) throws
			-> MTLRenderPipelineState
		{
			let d = MTLRenderPipelineDescriptor()
			d.vertexFunction = lib.makeFunction(name: vertex)
			d.fragmentFunction = lib.makeFunction(name: fragment + (one ? "1" : "0"))
			let formats: [MTLPixelFormat] = one ? [.bgra8Unorm, .r8Unorm] : [target == 0 ? .bgra8Unorm : .r8Unorm]
			for (i, f) in formats.enumerated() { d.colorAttachments[i].pixelFormat = f }
			if one { d.colorAttachments[1 - target].writeMask = [] }
			let a = d.colorAttachments[one ? target : 0]!
			if let blend {
				a.isBlendingEnabled = true
				if blend == "max" {
					a.rgbBlendOperation = .max
					a.alphaBlendOperation = .max
					a.sourceRGBBlendFactor = .one
					a.destinationRGBBlendFactor = .one
					a.sourceAlphaBlendFactor = .one
					a.destinationAlphaBlendFactor = .one
				} else {
					a.sourceRGBBlendFactor = .one
					a.destinationRGBBlendFactor = .oneMinusSourceAlpha
					a.sourceAlphaBlendFactor = .one
					a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
				}
			}
			return try device.makeRenderPipelineState(descriptor: d)
		}
		func pipelines(one: Bool) throws -> [MTLRenderPipelineState] {
			[
				try pipeline("segmentVertex", "segmentCoverage", writes: 1, "max", one: one),
				try pipeline("fullVertex", "paperFragment", writes: 0, nil, one: one),
				try pipeline("fullVertex", "inkFragment", writes: 0, "over", one: one),
				try pipeline("fullVertex", "wipeFragment", writes: 1, nil, one: one),
				try pipeline("itemVertex", "itemFragment", writes: 0, "over", one: one),
			]
		}
		let ps: [MTLRenderPipelineState]
		if let one = try? pipelines(one: true) {
			(ps, onePass) = (one, true)
		} else {
			(ps, onePass) = (try! pipelines(one: false), false)
		}
		(coverage, paper, ink, wipe, itemPipeline) = (ps[0], ps[1], ps[2], ps[3], ps[4])
		let sd = MTLSamplerDescriptor()
		(sd.minFilter, sd.magFilter, sd.mipFilter) = (.linear, .linear, .linear)
		(sd.sAddressMode, sd.tAddressMode) = (.clampToEdge, .clampToEdge)
		sampler = device.makeSamplerState(descriptor: sd)!
		let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
		wd.usage = .shaderRead
		white = device.makeTexture(descriptor: wd)!
		white.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 255, count: 4), bytesPerRow: 4)
		pages = PageCache(device: device)
		super.init(frame: .zero)
		pages.onReady = { [weak self] in self?.requestFrame() }
		metal.device = device
		metal.pixelFormat = .bgra8Unorm
		metal.framebufferOnly = true
		metal.isOpaque = true
		metal.presentsWithTransaction = false
		isMultipleTouchEnabled = false
		backgroundColor = .white
		doc.settings = settings
	}

	required init?(coder: NSCoder) { fatalError() }

	// MARK: layout

	private var scale: CGFloat { max(traitCollection.displayScale, 1) }

	override func layoutSubviews() {
		super.layoutSubviews()
		let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
		guard size.width > 0, size.height > 0 else { return }
		metal.contentsScale = scale
		if metal.drawableSize != size || coverageTexture == nil {
			metal.drawableSize = size
			let d = MTLTextureDescriptor.texture2DDescriptor(
				pixelFormat: .r8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
			d.usage = onePass ? [.renderTarget] : [.renderTarget, .shaderRead]
			d.storageMode = onePass ? .memoryless : .private
			coverageTexture = device.makeTexture(descriptor: d)
			requestFrame()
		}
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		link?.invalidate()
		link = nil
		guard window != nil else { return }
		let l = CADisplayLink(target: self, selector: #selector(tick))
		l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
		l.add(to: .main, forMode: .common)
		link = l
	}

	// MARK: camera

	/// The view in document points.
	private var shownBox: InkBox {
		InkBox(lo: camera.toDoc(.zero), hi: camera.toDoc(CGPoint(x: bounds.width, y: bounds.height)))
	}

	/// 150 ms after the camera last changed, pages get their sharp parts (`zoomSettled`). A pan
	/// counts too: pages that came into view get theirs.
	private func cameraMoved() {
		cameraStamp += 1
		let stamp = cameraStamp
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
			guard let self, stamp == self.cameraStamp else { return }
			self.zoomSettled()
		}
	}

	func zoomSettled() {
		guard !doc.items.isEmpty else { return }
		pages.sharpen(doc.items, pxPerPt: Float(camera.zoom * scale), visible: shownBox)
	}

	// MARK: document changes

	/// After a change of the document or the selection: tiles catch up at the next frame.
	/// Moved or added items get their sharp parts without a camera change.
	private func changed() {
		tilesDirty = true
		requestFrame()
		onOverlay?()
		if !doc.items.isEmpty { cameraMoved() }
	}

	func undo() {
		guard live == nil else { return }
		deselect()
		settling = [:]
		if doc.undo() { changed() }
	}

	func redo() {
		guard live == nil else { return }
		deselect()
		settling = [:]
		if doc.redo() { changed() }
	}

	/// Replaces the strokes and items with stored ones (opening a note); the items' files are
	/// registered with `pages` by the caller (a missing one leaves its page white).
	func open(_ strokes: [(samples: [InkSample], t: Affine, color: [Float], pen: InkPen?, z: Int?, on: String?)], items: [InkItem]) {
		guard live == nil else { return }
		deselect()
		settling = [:]
		pending = [:]
		doc.load(strokes, items: items)
		changed()
	}

	// MARK: adding PDFs and images

	/// The middle of the view in document points.
	private var viewCentre: SIMD2<Float> { camera.toDoc(CGPoint(x: bounds.midX, y: bounds.midY)) }

	/// Places a PDF (registered as `fileId`) as a one-column grid at `origin`, else with its first
	/// page centred in the view. Returns its group id; nil if the data isn't a PDF.
	@discardableResult
	func addPdf(_ fileId: String, data: Data, at origin: SIMD2<Float>? = nil) -> String? {
		guard let sizes = PageCache.pageSizes(data), let first = sizes.first else { return nil }
		pages.addPdf(fileId, data: data)
		let o = origin ?? viewCentre - SIMD2(Float(first.w), Float(first.h)) / 2
		let gid = doc.placePdf(fileId: fileId, pages: sizes, at: o)
		changed()
		return gid
	}

	/// Places an image (registered as `fileId`) at `origin` with `size` (pt), else centred in the
	/// view at its pixel size, shrunk to 60 % of the view. Returns its id; nil if it isn't an image.
	@discardableResult
	func addImage(_ fileId: String, data: Data, at origin: SIMD2<Float>? = nil, size: SIMD2<Float>? = nil) -> String? {
		guard let src = CGImageSourceCreateWithData(data as CFData, nil),
			let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
			let pw = props[kCGImagePropertyPixelWidth] as? Int, let ph = props[kCGImagePropertyPixelHeight] as? Int, pw > 0, ph > 0
		else { return nil }
		// orientations 5…8 turn the picture by 90°
		let turned = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
		let px = turned ? SIMD2(Float(ph), Float(pw)) : SIMD2(Float(pw), Float(ph))
		let view = shownBox.hi - shownBox.lo
		let s = size ?? px * min(1, 0.6 * min(view.x / px.x, view.y / px.y))
		pages.addImage(fileId, data: data)
		let id = doc.placeImage(fileId: fileId, w: Double(s.x), h: Double(s.y), at: origin ?? viewCentre - s / 2)
		changed()
		return id
	}

	func clear() {
		guard live == nil else { return }
		deselect()
		settling = [:]
		pending = [:]
		doc.clear()
		changed()
	}

	// MARK: copy and paste

	/// The selection as a clip (nil without one).
	func copySelection() -> InkClip? { hasSelection ? doc.clip(selection, items: selectedItems) : nil }

	/// Pastes a clip centred on a screen point (the middle of the view without one) and selects
	/// it. The files of its items must be registered with `pages` first (`EditorModel.paste`).
	func paste(_ clip: InkClip, at screen: CGPoint? = nil) {
		guard live == nil else { return }
		deselect()
		let (ids, items) = doc.paste(clip, at: screen.map(camera.toDoc) ?? viewCentre)
		select(ids, items: items)
	}

	// MARK: selection

	/// A tap with the select tool: the topmost stroke under it, else the item under it (the lasso's
	/// "Ink only" doesn't matter here), else nothing.
	func select(at p: CGPoint) {
		let q = camera.toDoc(p)
		if let id = doc.stroke(at: q, radius: Float(10 / camera.zoom)) {
			select([id])
		} else if let item = doc.item(at: q) {
			select([], items: [item])
		} else {
			deselect()
		}
	}

	private var hasSelection: Bool { !selection.isEmpty || !selectedItems.isEmpty }

	/// Selects strokes and items: the strokes leave the tiles and are drawn from their own buffers,
	/// with every stroke attached to a selected item. A page of a laid-out PDF brings the whole PDF,
	/// unless it is the only thing selected (then a drag reorders it).
	func select(_ ids: [Int], items: [String] = []) {
		var want = Set(items)
		let picked = doc.items.filter { want.contains($0.id) }
		let grids = picked.compactMap(\.pdf).filter { $0.layout.layout != .free }
		if !grids.isEmpty {
			let page = picked[0].id
			let single = picked.count == 1 && ids.allSatisfy { id in doc.index(of: id).map { doc.strokes[$0].on == page } ?? true }
			if !single {
				for p in grids { want.formUnion(doc.pages(p.gid).map(\.id)) }
			}
		}
		selectedItems = doc.items.filter { want.contains($0.id) }.map(\.id)
		let loose = Set(ids)
		selection = doc.strokes.filter { loose.contains($0.id) || ($0.on.map { want.contains($0) } ?? false) }.map(\.id)
		selT = .identity
		buildSelection()
		changed()
	}

	func deselect() {
		guard hasSelection else { return }
		selection = []
		selectedItems = []
		selBuffers = []
		drag = nil
		changed()
	}

	private func buildSelection() {
		selBuffers = []
		var b = doc.box(selection)
		for item in doc.items where selectedItems.contains(item.id) {
			let r = doc.rect(item)
			b = b.map { InkBox(lo: simd_min($0.lo, r.lo), hi: simd_max($0.hi, r.hi)) } ?? r
		}
		guard let b else {
			selection = []
			selectedItems = []
			return
		}
		selBox = b
		let ids = selection.compactMap { doc.index(of: $0) }.sorted().map { doc.strokes[$0] }
		for (segs, color) in grouped(ids) {
			if let buf = device.makeBuffer(bytes: segs, length: MemoryLayout<Segment>.stride * segs.count) {
				selBuffers.append((buf, segs.count, color))
			}
		}
	}

	/// Strokes in order as runs: consecutive ones of one opaque colour together.
	private func grouped(_ strokes: [DocStroke]) -> [([Segment], [Float])] {
		var out: [([Segment], [Float])] = []
		for st in strokes {
			let s = segments(of: st.id)
			guard !s.isEmpty else { continue }
			if let last = out.last, last.1 == st.color, st.color.count < 4 || st.color[3] >= 1 {
				out[out.count - 1].0 += s
			} else {
				out.append((s, st.color))
			}
		}
		return out
	}

	/// The selected page when it is a page of a laid-out PDF alone (with its strokes): a drag
	/// reorders it, the scale handle scales the whole PDF.
	private var reorderPage: InkItem? {
		guard selectedItems.count == 1, let item = doc.items.first(where: { $0.id == selectedItems[0] }),
			let p = item.pdf, p.layout.layout != .free,
			// loose strokes too (a one-page PDF lassoed with ink): moved as usual
			selection.allSatisfy({ id in doc.index(of: id).map { doc.strokes[$0].on == item.id } ?? true })
		else { return nil }
		return item
	}

	/// Bakes the selection's affine into it (one undo step): strokes and items move, a lone page of
	/// a laid-out PDF drops into the slot nearest to its centre (or, scaled, scales its PDF).
	private func bakeSelection() {
		guard hasSelection, selT != .identity else { return }
		if let page = reorderPage, let p = page.pdf {
			if abs(selT.scale - 1) > 1e-4 {
				var layout = p.layout
				layout.scale *= Double(selT.scale)
				doc.setLayout(p.gid, layout)
			} else {
				let r = doc.rect(page)
				doc.reorder(page.id, toSlot: doc.slot(for: page.id, at: selT.apply((r.lo + r.hi) / 2)))
			}
			select([], items: [page.id])
			return
		}
		let items = selectedItems
		select(doc.transform(selection, items: items, by: selT), items: items)
	}

	func deleteSelection() {
		doc.delete(selection, items: selectedItems)
		selection = []
		selectedItems = []
		selBuffers = []
		changed()
	}

	func duplicateSelection() {
		let copies = doc.duplicate(selection, offset: SIMD2(repeating: 24))
		select(copies)
	}

	func recolorSelection(_ color: [Float]) {
		select(doc.recolor(selection, color))
	}

	/// The selected items when they are pages of one PDF: its group, layout, and whether the page
	/// (one selected) sits in a row of its own.
	var selectedPdf: (gid: String, layout: PdfLayout, alone: Bool)? {
		let picked = doc.items.filter { selectedItems.contains($0.id) }
		guard let p = picked.first?.pdf, picked.allSatisfy({ $0.pdf?.gid == p.gid }) else { return nil }
		return (p.gid, p.layout, picked.count == 1 && (p.alone ?? false))
	}

	/// The selected PDF's layout (menu); the selection stays.
	func layoutSelection(_ layout: PdfLayout) {
		guard let pdf = selectedPdf else { return }
		reselect { doc.setLayout(pdf.gid, layout) }
	}

	/// "Own row" of the one selected page (menu).
	func toggleAloneSelection() {
		guard selectedItems.count == 1, let pdf = selectedPdf else { return }
		let page = selectedItems[0]
		reselect { doc.setAlone(page, !pdf.alone) }
	}

	/// "Select whole PDF" (menu): all its pages and their strokes.
	func selectWholePdf() {
		guard let pdf = selectedPdf else { return }
		select([], items: doc.pages(pdf.gid).map(\.id))
	}

	/// After a change of the selected items' layout: the same items, their strokes now, and the
	/// loose strokes that are still there.
	private func reselect(_ change: () -> Void) {
		let items = selectedItems
		let mine = Set(items)
		let loose = selection.filter { id in !(doc.index(of: id).flatMap { doc.strokes[$0].on }.map { mine.contains($0) } ?? false) }
		change()
		select(loose.filter { doc.index(of: $0) != nil }, items: items.filter { id in doc.items.contains { $0.id == id } })
	}

	/// The selection on screen (nil without one).
	func selectionFrame() -> SelectionFrame? {
		guard hasSelection else { return nil }
		let corners = [selBox.lo, SIMD2(selBox.hi.x, selBox.lo.y), selBox.hi, SIMD2(selBox.lo.x, selBox.hi.y)]
		let quad = corners.map { camera.toScreen(selT.apply($0)) }
		// the rotate handle sits 28 pt beyond the top edge's middle
		let top = CGPoint(x: (quad[0].x + quad[1].x) / 2, y: (quad[0].y + quad[1].y) / 2)
		var up = CGPoint(x: quad[0].x - quad[3].x, y: quad[0].y - quad[3].y)
		let len = max(hypot(up.x, up.y), 0.001)
		up = CGPoint(x: up.x / len, y: up.y / len)
		return SelectionFrame(
			quad: quad, scaleHandle: quad[2], rotateHandle: CGPoint(x: top.x + up.x * 28, y: top.y + up.y * 28),
			dragging: drag != nil, canRotate: selectedItems.isEmpty, drop: dropTarget())
	}

	/// While a lone page of a laid-out PDF is dragged: the rect of the page now in the slot it would
	/// drop into, unless that is its own.
	private func dropTarget() -> [CGPoint]? {
		guard case .move = drag, let page = reorderPage, let gid = page.pdf?.gid else { return nil }
		let r = doc.rect(page)
		let pages = doc.pages(gid)
		let slot = doc.slot(for: page.id, at: selT.apply((r.lo + r.hi) / 2))
		guard slot < pages.count, pages[slot].id != page.id else { return nil }
		let t = doc.rect(pages[slot])
		return [t.lo, SIMD2(t.hi.x, t.lo.y), t.hi, SIMD2(t.lo.x, t.hi.y)].map(camera.toScreen)
	}

	/// Whether a finger at this screen point grabs the selection (the canvas keeps it from panning
	/// there).
	func hitsSelection(_ p: CGPoint) -> Bool { grab(p, finger: true) != nil }

	/// Whether a touch (a finger or the Pencil) at this screen point grabs the selection (no long
	/// press menu there, so holding still before a drag keeps working).
	func grabs(_ p: CGPoint, finger: Bool) -> Bool { grab(p, finger: finger) != nil }

	/// What a touch at `p` grabs. With items selected (a whole PDF can fill the screen), a finger
	/// grabs only the scale handle, or the body when the whole frame lies inside the view; anywhere
	/// else it pans (a tap deselects). The Pencil grabs the frame anywhere.
	private func grab(_ p: CGPoint, finger: Bool) -> Drag? {
		guard let f = selectionFrame() else { return nil }
		let q = camera.toDoc(p)
		let body = !finger || selectedItems.isEmpty || f.quad.allSatisfy { bounds.contains($0) }
		if f.canRotate, hypot(p.x - f.rotateHandle.x, p.y - f.rotateHandle.y) < 22 {
			let c = selT.apply((selBox.lo + selBox.hi) / 2)
			return .rotate(centre: c, from: atan2(q.y - c.y, q.x - c.x))
		}
		if hypot(p.x - f.scaleHandle.x, p.y - f.scaleHandle.y) < 22 {
			let anchor = selT.apply(selBox.lo)
			return .scale(anchor: anchor, from: max(simd_length(q - anchor), 0.001))
		}
		let quad = f.quad.map { SIMD2(Float($0.x), Float($0.y)) }
		return body && InkGeometry.inside(SIMD2(Float(p.x), Float(p.y)), quad) ? .move(start: q) : nil
	}

	private func beginDrag(_ g: Drag) {
		drag = g
		dragStart = selT
		onOverlay?()
	}

	private func dragTo(_ p: CGPoint) {
		guard let drag else { return }
		let q = camera.toDoc(p)
		switch drag {
		case .move(let start):
			selT = dragStart.then(.translate(q - start))
		case .scale(let anchor, let from):
			selT = dragStart.then(.scale(max(simd_length(q - anchor) / from, 0.05), about: anchor))
		case .rotate(let centre, let from):
			selT = dragStart.then(.rotate(atan2(q.y - centre.y, q.x - centre.x) - from, about: centre))
		}
		requestFrame()
		onOverlay?()
	}

	private func endDrag() {
		drag = nil
		bakeSelection()
	}

	/// The lasso lifted: strokes (and with `lassoObjects` items) inside it; a tap selects what is
	/// under it (`select(at:)`).
	private func finishLasso() {
		defer { lasso = [] }
		guard let first = lasso.first else { return }
		let b = lasso.reduce(InkBox(lo: first, hi: first)) { InkBox(lo: simd_min($0.lo, $1), hi: simd_max($0.hi, $1)) }
		if simd_reduce_max(b.hi - b.lo) * Float(camera.zoom) < 8 { return select(at: camera.toScreen(first)) }
		select(doc.select(lasso: lasso), items: lassoObjects ? doc.selectItems(lasso: lasso) : [])
	}

	// MARK: eraser and lasso

	private func erase(to p: SIMD2<Float>) {
		let r = eraserSize / Float(camera.zoom)
		let from = lastErase ?? p
		let n = max(1, Int((simd_length(p - from) / (r / 2)).rounded(.up)))
		var hit = false
		for k in 1...n {
			let q = from + (p - from) * (Float(k) / Float(n))
			hit = (eraserMode == .stroke ? doc.eraseStrokes(at: q, radius: r) : doc.eraseCut(at: q, radius: r)) || hit
		}
		lastErase = p
		eraserAt = p
		if hit { settling = settling.filter { doc.index(of: $0.key) != nil } }
		changed()
	}

	/// The insert-space drag once its axis is decided: the line's point, the room (along the
	/// axis, negative = taking room away) and the axis, for the overlay.
	var spaceGuide: (at: SIMD2<Float>, d: Float, axis: SpaceAxis)? {
		guard let s = space, let axis = s.axis else { return nil }
		return (s.from, axis == .down ? s.to.y - s.from.y : s.to.x - s.from.x, axis)
	}

	private func moveSpace(to p: SIMD2<Float>) {
		guard var s = space else { return }
		s.to = p
		let v = (p - s.from) * Float(camera.zoom)
		if s.axis == nil, simd_length(v) >= 8 { s.axis = abs(v.y) >= abs(v.x) ? .down : .right }
		space = s
		onOverlay?()
	}

	/// The pen lifted: one `insertSpace` (nothing moved while dragging: re-tiling on every move
	/// would cost frames).
	private func finishSpace() {
		defer { space = nil }
		guard let g = spaceGuide, g.d != 0 else { return }
		doc.insertSpace(at: g.at, by: g.d, g.axis)
		changed()
	}

	// MARK: demo and tests

	/// Adds finished strokes straight into the document (demo, stress test), one undo step.
	private func add(_ new: [[InkSample]]) {
		doc.add(all: new.map { ($0, settings.color) })
		changed()
	}

	/// Synthetic strokes for Simulator screenshots: a wave with rising force, a spiral, loops.
	private func demoStrokes() -> [[InkSample]] {
		var t = 0.0
		func stroke(_ n: Int, _ f: (Float) -> (SIMD2<Float>, Float)) -> [InkSample] {
			(0..<n).map { i in
				t += 1.0 / 240
				let (p, force) = f(Float(i) / Float(n - 1))
				return InkSample(p: p, force: force, t: t)
			}
		}
		var out = [stroke(240) { u in (SIMD2(30 + u * 340, 110 + sin(u * 12) * 22), 0.1 + 0.8 * u) }]
		out.append(stroke(360) { u in
			let a = u * 5 * .pi
			return (SIMD2(120 + cos(a) * u * 80, 290 + sin(a) * u * 80), 0.3 + 0.5 * sin(u * .pi))
		})
		for k in 0..<4 {
			out.append(stroke(120) { u in
				let a = u * 2.4 * .pi
				let x = 230 + Float(k) * 36 + u * 24 + sin(a) * 10
				return (SIMD2(x, 290 - cos(a) * 18 + u * 8), 0.35 + 0.3 * sin(u * .pi))
			})
		}
		out.append(stroke(60) { u in (SIMD2(30 + u * 340, 420), 0.5) })
		return out
	}

	func addDemo() { add(demoStrokes()) }

	/// `-labEditDemo`: the demo, then a lasso around the loops, rotated 20°, duplicated, the copy
	/// recoloured, and a precise erase through the wave, through the same paths as touches.
	func editDemo() {
		addDemo()
		tool = .lasso
		lasso = [SIMD2(215, 255), SIMD2(380, 255), SIMD2(380, 330), SIMD2(215, 330)]
		select(doc.select(lasso: lasso))
		lasso = []
		let c = (selBox.lo + selBox.hi) / 2
		dragStart = selT
		selT = dragStart.then(.rotate(.pi / 9, about: c))
		bakeSelection()
		duplicateSelection()
		recolorSelection([0.1, 0.25, 0.75, 1])
		let keep = selection
		deselect()
		tool = .eraser
		eraserMode = .precise
		doc.beginGesture()
		lastErase = SIMD2(200, 70)
		erase(to: SIMD2(200, 150))
		lastErase = SIMD2(110, 70)
		erase(to: SIMD2(110, 150))
		doc.endGesture()
		eraserAt = nil
		// drawing order: red over the black spiral, black over a red line, a highlighter over ink
		func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ color: [Float]) {
			let n = 80
			doc.add(InkCoding.quantized((0..<n).map { i in
				let u = Float(i) / Float(n - 1)
				return InkSample(p: a + (b - a) * u + SIMD2(0, sin(u * 9) * 3), force: 0.5, t: Double(i) / 240)
			}), color: color)
		}
		line(SIMD2(40, 270), SIMD2(200, 310), [0.8, 0.15, 0.15, 1])
		line(SIMD2(60, 360), SIMD2(70, 470), [0.8, 0.15, 0.15, 1])
		line(SIMD2(20, 440), SIMD2(140, 440), [0.08, 0.08, 0.1, 1])
		for k in 0..<4 { line(SIMD2(180, 412 + Float(k) * 2.5), SIMD2(360, 412 + Float(k) * 2.5), [1, 0.85, 0.1, 0.4]) }
		changed()
		tool = .lasso
		select(keep)
	}

	/// `-labReplay`: writes the demo strokes through the live path at 240 samples/s, as a Pencil
	/// would, and prints the main-thread time per frame (the Simulator has no Pencil).
	func replay() {
		let queue = demoStrokes().flatMap { s in
			s.enumerated().map { (first: $0.offset == 0, last: $0.offset == s.count - 1, x: $0.element) }
		}
		renderTimes = []
		Task { @MainActor [weak self] in
			let start = CACurrentMediaTime()
			var i = 0
			while i < queue.count {
				try? await Task.sleep(for: .milliseconds(2))
				guard let self else { return }
				// the samples due by now, like coalesced touches
				let due = min(queue.count, Int((CACurrentMediaTime() - start) * 240))
				while i < due {
					var x = queue[i].x
					x.t = CACurrentMediaTime()
					if queue[i].first {
						self.live = InkBuilder(settings: self.settings)
						self.liveSegs = []
						self.used = 0
					}
					self.live?.append(x)
					self.predicted = []
					if queue[i].last { self.finish() }
					i += 1
				}
				if self.live != nil { self.requestFrame() }
			}
			guard let self else { return }
			print("LAB replay: \(Self.summary(self.renderTimes)), \(String(format: "%.1f s for %.1f s of writing", CACurrentMediaTime() - start, Double(queue.count) / 240))")
		}
	}

	/// The demo's PDF and image, under fixed ids (not on any server), or uploaded (`-labSave`).
	struct DemoFiles {
		var pdf = "demo-pdf"
		var pdfData = InkView.demoPdf(pages: 20)
		var image = "demo-image"
		var imageData = InkView.demoImage()
	}

	/// A generated PDF as a one-column grid at `origin`. Returns its group id.
	@discardableResult
	func placeDemoPdf(pages n: Int, at origin: SIMD2<Float> = SIMD2(40, 40)) -> String {
		addPdf("demo-pdf", data: Self.demoPdf(pages: n), at: origin)!
	}

	/// A 400 × 300 px PNG: a few coloured shapes and "Image", so its place and orientation show.
	static func demoImage() -> Data {
		let f = UIGraphicsImageRendererFormat()
		f.scale = 1
		return UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: f).pngData { ctx in
			UIColor(red: 0.93, green: 0.95, blue: 1, alpha: 1).setFill()
			ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
			UIColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1).setFill()
			ctx.fill(CGRect(x: 20, y: 20, width: 160, height: 110))
			UIColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1).setFill()
			UIBezierPath(ovalIn: CGRect(x: 230, y: 40, width: 140, height: 140)).fill()
			UIColor(red: 0.2, green: 0.6, blue: 0.35, alpha: 1).setFill()
			ctx.fill(CGRect(x: 20, y: 170, width: 360, height: 30))
			("Image" as NSString).draw(
				at: CGPoint(x: 24, y: 220), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor(white: 0.1, alpha: 1)])
		}
	}

	/// Numbered A4 pages with a few lines of text in three sizes, so sharpness shows.
	static func demoPdf(pages n: Int) -> Data {
		let size = CGSize(width: 595, height: 842)
		let text = "The quick brown fox jumps over the lazy dog. Pack my box with five dozen liquor jugs. "
		return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { ctx in
			for i in 1...max(n, 1) {
				ctx.beginPage()
				let dark = UIColor(white: 0.1, alpha: 1)
				("Page \(i)" as NSString).draw(at: CGPoint(x: 56, y: 56), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 28), .foregroundColor: dark])
				let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: dark]
				(String(repeating: text, count: 6) as NSString).draw(in: CGRect(x: 56, y: 110, width: 483, height: 160), withAttributes: body)
				let small: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 7), .foregroundColor: dark]
				(String(repeating: text, count: 5) as NSString).draw(in: CGRect(x: 56, y: 290, width: 483, height: 80), withAttributes: small)
				UIColor(white: 0.6, alpha: 1).setFill()
				UIRectFill(CGRect(x: 56, y: 790, width: 483, height: 0.5))
				("\(i) / \(n)" as NSString).draw(at: CGPoint(x: 280, y: 798), withAttributes: small)
			}
		}
	}

	/// `-labPdfDemo`: a 20-page PDF in a column (shown at 30 %) and a stroke on page 2; after 1 s
	/// 400 % on page 1, and how long until its sharp part is drawn; then the page steps
	/// (`pageDemo`), after which `done` runs. The PDF lies at x 300, so there is room for a note
	/// left of it.
	func pdfDemo(files: DemoFiles = DemoFiles(), show: @escaping (Camera) -> Void, done: (() -> Void)? = nil) {
		guard let gid = addPdf(files.pdf, data: files.pdfData, at: SIMD2(300, 40)) else { return }
		let all = doc.pages(gid)
		guard all.count > 1 else { return }
		let p2 = doc.rect(all[1])
		add([(0..<200).map { i in
			let u = Float(i) / 199
			return InkSample(p: SIMD2(p2.lo.x + 70 + u * 420, p2.lo.y + 420 + sin(u * 14) * 18), force: 0.3 + 0.4 * u, t: Double(i) / 240)
		}])
		print("LAB pdf demo: \(all.count) pages, the stroke is on \(doc.strokes.last?.on ?? "nothing") (page 2 = \(all[1].id))")
		show(Camera(zoom: 0.3, translate: SIMD2(20, 20)))
		DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
			guard let self else { return }
			let p1 = self.doc.rect(all[0])
			show(Camera(zoom: 4, translate: -SIMD2(Double(p1.lo.x) + 40, Double(p1.lo.y) + 40) * 4))
			let start = CACurrentMediaTime()
			print("LAB pdf demo: 400 % on page 1")
			Task { @MainActor [weak self] in
				while CACurrentMediaTime() - start < 3 {
					try? await Task.sleep(for: .milliseconds(5))
					guard let self else { return }
					let px = Float(self.camera.zoom * self.scale)
					if self.pages.layers(for: all[0], pxPerPt: px, visible: self.shownBox).count > 1 {
						print("LAB pdf demo: page 1 sharp after \(String(format: "%.0f", (CACurrentMediaTime() - start) * 1000)) ms")
						return
					}
				}
				print("LAB pdf demo: page 1 not sharp after 3 s")
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
				self?.pageDemo(all.map(\.id), files: files, show: show, done: done)
			}
		}
	}

	/// `-labPdfOverview`: 60 pages in 6 columns, zoomed out to fit (at least 10 %, the scroll view's least); then a walk over every page at
	/// 100 % (each gets the highest base level), then the overview again. Prints the cache's resident
	/// bytes after each phase and the most it held at any time (budget 256 MB).
	func pdfOverview(show: @escaping (Camera) -> Void) {
		let gid = placeDemoPdf(pages: 60)
		var grid = PdfLayout.grid(cols: 6)
		grid.gap = 24
		doc.setLayout(gid, grid)
		changed()
		let all = doc.pages(gid)
		let boxes = all.map { doc.rect($0) }
		let lo = boxes.map(\.lo).reduce(SIMD2(repeating: .infinity), simd_min)
		let hi = boxes.map(\.hi).reduce(SIMD2(repeating: -.infinity), simd_max)
		let size = SIMD2(Float(bounds.width), Float(bounds.height))
		let zoom = max(Double(simd_reduce_min(size / (hi - lo))) * 0.96, 0.1)
		let fit = Camera(zoom: zoom, translate: SIMD2(Double(size.x), Double(size.y)) / 2 - SIMD2((lo + hi) / 2) * zoom)
		var peak = 0
		Task { @MainActor [weak self] in
			guard let self else { return }
			func mb(_ b: Int) -> String { String(format: "%.1f MB", Double(b) / 1_048_576) }
			@MainActor func wait(_ s: Double) async {
				let end = CACurrentMediaTime() + s
				while CACurrentMediaTime() < end {
					peak = max(peak, self.pages.residentBytes)
					try? await Task.sleep(for: .milliseconds(20))
				}
			}
			@MainActor func report(_ phase: String) {
				let seen = boxes.filter { $0.intersects(self.shownBox) }.count
				print("LAB pdf overview \(phase): \(seen) pages in view, \(self.pages.residentCount) textures, \(mb(self.pages.residentBytes)) resident, peak so far \(mb(peak)) (\(peak) of \(256 << 20) bytes)")
			}
			show(fit)
			print("LAB pdf overview: \(all.count) pages at \(String(format: "%.0f", self.camera.zoom * 100)) %")
			await wait(3)
			report("1 (zoomed out)")
			for (i, b) in boxes.enumerated() {
				show(Camera(zoom: 1, translate: SIMD2(20, 20) - SIMD2(b.lo)))
				await wait(i == 0 ? 0.4 : 0.15)
			}
			report("2 (every page at 100 %)")
			show(fit)
			await wait(4)
			report("3 (zoomed out again)")
		}
	}

	/// The page steps of `-labPdfDemo`, through the same paths as touches, 2.5 s apart (for
	/// screenshots; each prints a "LAB pdf step" line): a blue note beside page 3, left of it; page 3
	/// tapped with the lasso and dragged onto page 1 (a pause a third of the way); two columns and "Own row" on
	/// page 2; "Notes beside" off, and page 3 dragged down onto page 4 (a pause over page 4);
	/// whether a finger grabs a lone page and the whole PDF; then an image right of the grid, a red
	/// line left of it (both below page 1), and 120 pt of room made in the gutter below page 1 with
	/// the insert-space tool.
	private func pageDemo(_ ids: [String], files: DemoFiles, show: @escaping (Camera) -> Void, done: (() -> Void)?) {
		let blue: [Float] = [0.1, 0.25, 0.75, 1]
		func rect(_ id: String) -> InkBox { doc.rect(doc.items.first { $0.id == id }!) }
		func centre(_ id: String) -> SIMD2<Float> { (rect(id).lo + rect(id).hi) / 2 }
		func name(_ id: String?) -> String { id.map { "p\((Int($0.split(separator: ".").last ?? "") ?? 0) + 1)" } ?? "nothing" }
		func tap(_ id: String) {
			lasso = [centre(id)]
			finishLasso()
		}
		func describe(_ step: String) {
			let note = doc.strokes.filter { $0.color == blue }
			let box = doc.box(note.map(\.id)).map { "(\(Int($0.lo.x)), \(Int($0.lo.y)))" } ?? "-"
			let slots = doc.pages(doc.items[0].pdf!.gid).prefix(5).map { name($0.id) + ($0.pdf?.alone == true ? " (own row)" : "") }
			let r3 = rect(ids[2])
			print(
				"LAB pdf step \(step): slots \(slots.joined(separator: ", ")); note on \(Set(note.map { name($0.on) }).sorted()) at \(box), "
					+ "page 3 at (\(Int(r3.lo.x)), \(Int(r3.lo.y))); selected \(selectedItems.map(name)) + \(selection.count) strokes")
		}
		func drag(_ from: SIMD2<Float>, _ to: SIMD2<Float>, _ u: Float) {
			dragTo(camera.toScreen(from + (to - from) * u))
		}
		Task { @MainActor [weak self] in
			guard let self else { return }
			func pause() async { try? await Task.sleep(for: .milliseconds(2500)) }
			show(Camera(zoom: 0.22, translate: SIMD2(10, 10)))
			// 1: three lines of writing left of page 3
			let r3 = rect(ids[2])
			for k in 0..<3 {
				let y = r3.lo.y + 120 + Float(k) * 60
				self.doc.add(InkCoding.quantized((0..<120).map { i in
					let u = Float(i) / 119
					return InkSample(p: SIMD2(r3.lo.x - 250 + u * 210, y + sin(u * 18) * 12), force: 0.5, t: Double(i) / 240)
				}), color: blue)
			}
			self.changed()
			describe("1 (note beside page 3)")
			await pause()
			// 2: page 3 alone, dragged onto page 1
			tap(ids[2])
			let (from, to) = (centre(ids[2]), centre(ids[0]))
			guard let g = self.grab(self.camera.toScreen(from), finger: false) else { return print("LAB pdf step 2: page 3 not grabbed") }
			self.beginDrag(g)
			for k in 1...7 { drag(from, to, Float(k) / 20) }
			describe("2a (page 3 dragged a third of the way)")
			await pause()
			for k in 8...20 { drag(from, to, Float(k) / 20) }
			self.endDrag()
			describe("2 (page 3 reordered to slot 0)")
			await pause()
			// 3: two columns, then "Own row" on page 2
			guard var l = self.selectedPdf?.layout else { return print("LAB pdf step 3: no PDF selected") }
			(l.cols, l.rows) = (2, nil)
			self.layoutSelection(l)
			tap(ids[1])
			self.toggleAloneSelection()
			describe("3 (2 columns, page 2 in its own row)")
			await pause()
			// 4: "Notes beside" off, page 3 dragged onto page 4
			guard var m = self.selectedPdf?.layout else { return print("LAB pdf step 4: no PDF selected") }
			m.beside = false
			self.layoutSelection(m)
			tap(ids[2])
			let (a, b) = (centre(ids[2]), centre(ids[3]))
			guard let h = self.grab(self.camera.toScreen(a), finger: false) else { return print("LAB pdf step 4: page 3 not grabbed") }
			self.beginDrag(h)
			for k in 1...8 { drag(a, b, Float(k) / 10) }
			describe("4a (page 3 dragged down over page 4)")
			await pause()
			for k in 9...10 { drag(a, b, Float(k) / 10) }
			self.endDrag()
			describe("4 (beside off, page 3 reordered onto page 4)")
			// 5: a finger on a lone page in view grabs it; on the whole PDF (beyond the view) it pans
			let mid = self.camera.toScreen(centre(ids[2]))
			let lone = self.hitsSelection(mid)
			self.selectWholePdf()
			print("LAB pdf step 5 (finger): grabs the lone page \(lone), grabs the whole PDF \(self.hitsSelection(mid)), the Pencil grabs it \(self.grab(mid, finger: false) != nil)")
			await pause()
			// 6: an image right of the grid and a red line left of it, below page 1; then the
			// insert-space tool from the gutter below page 1, 120 pt down
			self.deselect()
			let r1 = rect(ids[0])
			let right = self.doc.pages(self.doc.items[0].pdf!.gid).map { rect($0.id).hi.x }.max()!
			guard let image = self.addImage(files.image, data: files.imageData, at: SIMD2(right + 40, r1.hi.y + 200), size: SIMD2(200, 150))
			else { return print("LAB pdf step 6: the image wasn't placed") }
			let redColor: [Float] = [0.8, 0.15, 0.15, 1]
			self.doc.add(InkCoding.quantized((0..<120).map { i in
				let u = Float(i) / 119
				return InkSample(p: SIMD2(50 + u * 210, r1.hi.y + 300 + sin(u * 12) * 14), force: 0.5, t: Double(i) / 240)
			}), color: redColor)
			self.changed()
			func where6() -> String {
				let below = ids.map { "\(name($0)) \(Int(rect($0).lo.y))" }.prefix(6).joined(separator: ", ")
				// by colour: a moved stroke gets a new id
				let red = self.doc.strokes.first { $0.color == redColor }
				let line = red.map { Int(self.doc.box($0.id).lo.y) } ?? -1
				let on = red?.on
				return "page tops \(below); image at \(Int(rect(image).lo.y)), red line at \(line) on \(name(on))"
			}
			let before = where6()
			let at = SIMD2((r1.lo.x + r1.hi.x) / 2, r1.hi.y + 12)
			self.tool = .space
			self.space = (at, at + SIMD2(0, 120), .down)
			self.finishSpace()
			self.tool = .lasso
			describe("6 (image right of the grid, 120 pt inserted below page 1)")
			print("LAB pdf step 6 positions: before \(before); after \(where6())")
			done?()
		}
	}

	/// `-labStress`: ~1,200 handwriting-like strokes over several tiles in three colours (a new
	/// run every 10 strokes), then 4 s of zooming 0.2× → 4× and panning; prints main-thread and
	/// GPU time per frame.
	/// `pdf` (`-labPdfStress`): the 20 demo pages under the strokes.
	func stress(pdf: Bool = false, setCamera: @escaping (Camera) -> Void) {
		var seed: UInt32 = 1
		func rnd() -> Float {
			seed = seed &* 1_664_525 &+ 1_013_904_223
			return Float(seed >> 8) / Float(1 << 24)
		}
		var new: [[InkSample]] = []
		var t = 0.0
		for row in 0..<60 {
			var x: Float = 20
			while x < 1500 {
				let n = 60 + Int(rnd() * 120)
				let w = 30 + rnd() * 60
				let y0 = 64 + Float(row) * 32 - 6
				let loops = 2 + rnd() * 4
				new.append((0..<n).map { i in
					let u = Float(i) / Float(n - 1)
					let a = u * loops * 2 * .pi
					t += 1.0 / 240
					return InkSample(
						p: SIMD2(x + u * w + sin(a) * 5, y0 - cos(a) * 9 + rnd() * 0.6), force: 0.3 + 0.3 * sin(u * .pi), t: t)
				})
				x += w + 12 + rnd() * 10
			}
		}
		let placing = CACurrentMediaTime()
		if pdf { placeDemoPdf(pages: 20) }
		// the colour changes every 10 strokes: ~117 runs, the expensive case for drawing in order
		let colors: [[Float]] = [settings.color, [0.1, 0.25, 0.75, 1], [0.8, 0.15, 0.15, 1]]
		doc.add(all: new.enumerated().map { ($1, colors[($0 / 10) % 3]) })
		changed()
		syncTiles()
		let placed = CACurrentMediaTime() - placing
		let segments = tiles.values.reduce(0) { $0 + $1.count }
		renderTimes = []
		gpuTimes = []
		Task { @MainActor [weak self] in
			let start = CACurrentMediaTime()
			let size = self?.bounds.size ?? .zero
			while CACurrentMediaTime() - start < 4 {
				try? await Task.sleep(for: .milliseconds(4))
				let u = (CACurrentMediaTime() - start) / 4
				let zoom = 0.2 * pow(20, u)  // 0.2 → 4
				// keep a point that wanders across the page under the view's centre
				let focus = SIMD2<Double>(200 + 900 * u, 300 + 1200 * u)
				setCamera(Camera(zoom: zoom, translate: SIMD2(Double(size.width) / 2, Double(size.height) / 2) - focus * zoom))
			}
			try? await Task.sleep(for: .milliseconds(200))
			guard let self else { return }
			print("LAB \(pdf ? "pdf stress" : "stress"): \(self.doc.items.count) items, \(new.count) strokes, \(self.runs.count) runs, \(segments) segments in \(self.tiles.count) tiles (placed in \(String(format: "%.0f", placed * 1000)) ms); main thread \(Self.summary(self.renderTimes)); GPU \(Self.summary(self.gpuTimes))")
			// one erase through a full page: how long until the tiles are back
			self.renderTimes = []
			self.doc.beginGesture()
			self.lastErase = SIMD2(100, 100)
			let e = CACurrentMediaTime()
			self.erase(to: SIMD2(1400, 1900))
			self.syncTiles()
			self.doc.endGesture()
			print("LAB stress erase: \(self.doc.strokes.count) strokes left, erase + tile update \(String(format: "%.1f", (CACurrentMediaTime() - e) * 1000)) ms")
		}
	}

	private static func summary(_ times: [Double]) -> String {
		let t = times.sorted()
		guard !t.isEmpty else { return "no frames" }
		return String(
			format: "%d frames, median %.2f ms, p95 %.2f ms, max %.2f ms (%d over 8 ms)", t.count, t[t.count / 2] * 1000,
			t[t.count * 95 / 100] * 1000, t.last! * 1000, t.filter { $0 > 0.008 }.count)
	}

	// MARK: touches (forwarded by InkCanvas's scroll view)

	private func accepts(_ touch: UITouch) -> Bool { touch.type == .pencil || fingers }

	private func force(_ touch: UITouch) -> Float {
		Float(touch.type == .pencil && touch.maximumPossibleForce > 0 ? touch.force / touch.maximumPossibleForce : 0.5)
	}

	/// A touch in document points, with the camera of the moment it arrives.
	private func sample(_ touch: UITouch) -> InkSample {
		InkSample(
			p: camera.toDoc(touch.preciseLocation(in: self)), force: force(touch), altitude: Float(touch.altitudeAngle),
			azimuth: touch.type == .pencil ? Float(touch.azimuthAngle(in: self)) : 0, t: touch.timestamp)
	}

	private func take(_ touch: UITouch, _ event: UIEvent?) {
		guard live != nil else { return }
		for c in event?.coalescedTouches(for: touch) ?? [touch] {
			live!.append(sample(c))
			if c.estimatedPropertiesExpectingUpdates.contains(.force), let idx = c.estimationUpdateIndex {
				pending[idx.intValue] = (liveId, live!.samples.count - 1)
			}
		}
		predicted = (event?.predictedTouches(for: touch) ?? []).map(sample)
	}

	override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
		// a finger waiting to be a tap (or a resting hand) doesn't keep the Pencil out
		if let a = active, mode == .tap, a.type != .pencil, touches.contains(where: { $0.type == .pencil }) { active = nil }
		guard active == nil, let touch = touches.first(where: { $0.type == .pencil }) ?? touches.first else { return }
		let at = touch.preciseLocation(in: self)
		// the selection takes any touch on it
		if let g = grab(at, finger: touch.type != .pencil) {
			active = touch
			mode = .drag
			beginDrag(g)
			return
		}
		guard accepts(touch) else {
			// a finger tap (not a pan) selects with the select tool, else ends the selection
			if hasSelection || tool == .lasso {
				active = touch
				mode = .tap
				tapAt = at
			}
			return
		}
		deselect()
		active = touch
		switch tool {
		case .pen:
			mode = .draw
			live = InkBuilder(settings: settings)
			liveSegs = []
			used = 0
			strokeId += 1
			latencies = []
			frames = 0
			take(touch, event)
			requestFrame()
		case .eraser:
			mode = .erase
			doc.beginGesture()
			lastErase = nil
			erase(to: camera.toDoc(at))
		case .lasso:
			mode = .lasso
			lasso = [camera.toDoc(at)]
			onOverlay?()
		case .space:
			mode = .space
			let p = camera.toDoc(at)
			space = (p, p, nil)
			onOverlay?()
		}
	}

	override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
		guard let touch = active, touches.contains(touch) else { return }
		switch mode {
		case .draw:
			take(touch, event)
			requestFrame()
		case .erase:
			for c in event?.coalescedTouches(for: touch) ?? [touch] { erase(to: camera.toDoc(c.preciseLocation(in: self))) }
		case .lasso:
			for c in event?.coalescedTouches(for: touch) ?? [touch] {
				let p = camera.toDoc(c.preciseLocation(in: self))
				if let last = lasso.last, simd_length(p - last) * Float(camera.zoom) < 2 { continue }
				lasso.append(p)
			}
			onOverlay?()
		case .drag:
			dragTo(touch.preciseLocation(in: self))
		case .space:
			moveSpace(to: camera.toDoc(touch.preciseLocation(in: self)))
		case .tap:
			break
		}
	}

	override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
		guard let touch = active, touches.contains(touch) else { return }
		switch mode {
		case .draw:
			take(touch, event)
			finish()
		case .space:
			moveSpace(to: camera.toDoc(touch.preciseLocation(in: self)))
			end(cancelled: false)
		case .erase, .lasso, .drag, .tap:
			end(cancelled: false)
		}
	}

	/// A finger stroke that turned into a pan or pinch: dropped (a drag keeps where it got to).
	override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
		guard let touch = active, touches.contains(touch) else { return }
		if mode == .draw {
			active = nil
			live = nil
			liveSegs = []
			predicted = []
			pending = pending.filter { $0.value.0 != liveId }
			requestFrame()
		} else {
			end(cancelled: true)
		}
	}

	private func end(cancelled: Bool) {
		active = nil
		switch mode {
		case .erase:
			doc.endGesture()
			eraserAt = nil
			lastErase = nil
		case .lasso:
			if cancelled { lasso = [] } else { finishLasso() }
		case .drag:
			endDrag()
		case .tap:
			if !cancelled {
				if tool == .lasso, let p = tapAt { select(at: p) } else { deselect() }
			}
			tapAt = nil
		case .space:
			if cancelled { space = nil } else { finishSpace() }
		case .draw:
			break
		}
		onOverlay?()
		requestFrame()
	}

	override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
		for touch in touches {
			guard let idx = touch.estimationUpdateIndex?.intValue, let hit = pending[idx] else { continue }
			let (id, i) = hit
			if !touch.estimatedPropertiesExpectingUpdates.contains(.force) { pending[idx] = nil }
			if id == liveId, live != nil {
				let kept = live!.setForce(force(touch), at: i)
				if kept < used {
					used = kept
					liveSegs.removeSubrange(max(kept - 1, 0)...)
				}
			} else if doc.setForce(id, i, Float((Double(force(touch)) * 1000).rounded() / 1000)) {
				segs[id] = nil
				if tileOf[id] != nil { stale.insert(id) }  // came after its deadline
			}
		}
		settle()
		requestFrame()
	}

	private func finish() {
		active = nil
		predicted = []
		guard let samples = live?.samples else { return }
		live = nil
		liveSegs = []
		guard !samples.isEmpty else { return }
		// rounded as stored, so the iPad shows what the saved note reproduces (also on the web)
		let id = doc.add(InkCoding.quantized(samples), color: settings.color)
		pending = pending.mapValues { $0.0 == liveId ? (id, $0.1) : $0 }
		settling[id] = CACurrentMediaTime() + 0.3
		settle()
		onStroke?()
		requestFrame()
		let sid = strokeId
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
			guard let self, sid == self.strokeId else { return }
			self.onStats?(self.stats(samples))
		}
	}

	/// Finished strokes whose forces are all in (or that waited long enough) join their tile.
	private func settle() {
		guard !settling.isEmpty else { return }
		let now = CACurrentMediaTime()
		let waiting = Set(pending.values.map(\.0))
		for (id, deadline) in settling where !waiting.contains(id) || now > deadline {
			settling[id] = nil
			pending = pending.filter { $0.value.0 != id }
			dirty = true
			tilesDirty = true
		}
	}

	private func stats(_ stroke: [InkSample]) -> InkStats {
		let sorted = latencies.sorted()
		let span = (stroke.last?.t ?? 0) - (stroke.first?.t ?? 0)
		return InkStats(
			samplesPerSecond: span > 0 ? Double(stroke.count - 1) / span : 0,
			medianMs: sorted.isEmpty ? 0 : sorted[sorted.count / 2] * 1000,
			p95Ms: sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))] * 1000,
			frames: frames)
	}

	// MARK: tiles

	private struct TileKey: Hashable {
		var x: Int
		var y: Int
	}

	/// The segments of a tile's strokes in one growing GPU buffer, in drawing order.
	private final class Tile {
		let device: MTLDevice
		var buffer: MTLBuffer?
		var count = 0
		/// Per stroke: its `z` and where its segments are, ascending.
		var ranges: [(z: Int, start: Int, count: Int)] = []
		var lo = SIMD2<Float>(repeating: .infinity)
		var hi = SIMD2<Float>(repeating: -.infinity)

		init(device: MTLDevice) { self.device = device }

		func append(_ segs: [Segment], _ box: InkBox, z: Int) {
			let stride = MemoryLayout<Segment>.stride
			if (buffer?.length ?? 0) < (count + segs.count) * stride {
				let size = max(4096, (count + segs.count) * stride * 2)
				let bigger = device.makeBuffer(length: size, options: .storageModeShared)!
				if let buffer, count > 0 { bigger.contents().copyMemory(from: buffer.contents(), byteCount: count * stride) }
				buffer = bigger
			}
			segs.withUnsafeBytes { buffer!.contents().advanced(by: count * stride).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
			ranges.append((z, count, segs.count))
			count += segs.count
			lo = simd_min(lo, box.lo)
			hi = simd_max(hi, box.hi)
		}

		/// The segments of the strokes with `z` in `from...to` (contiguous: sorted by `z`).
		func span(_ from: Int, _ to: Int) -> (start: Int, count: Int)? {
			var (l, h) = (0, ranges.count)
			while l < h {
				let m = (l + h) / 2
				if ranges[m].z < from { l = m + 1 } else { h = m }
			}
			var end = l
			while end < ranges.count && ranges[end].z <= to { end += 1 }
			guard end > l else { return nil }
			let start = ranges[l].start
			return (start, ranges[end - 1].start + ranges[end - 1].count - start)
		}
	}

	/// Consecutive strokes drawn in one coverage pass and composited in one colour.
	private struct Run {
		var from: Int
		var to: Int
		var color: [Float]
		var lo: SIMD2<Float>
		var hi: SIMD2<Float>
	}

	private func segments(of id: Int) -> [Segment] {
		if let s = segs[id] { return s }
		let s = segments(doc.shape(id))
		segs[id] = s
		return s
	}

	private func key(_ st: DocStroke) -> TileKey {
		let b = doc.box(st.id)
		let size = Float(Tiles.size)
		return TileKey(x: Int((b.lo.x / size).rounded(.down)), y: Int((b.lo.y / size).rounded(.down)))
	}

	/// Brings the tiles in line with the document: the strokes that came or went (or changed
	/// shape) decide which tiles are rebuilt; selected and settling strokes stay out. Then the runs.
	private func syncTiles() {
		let selected = Set(selection)
		let wanted = doc.strokes.filter { settling[$0.id] == nil && !selected.contains($0.id) }
		if allStale {
			allStale = false
			tiles = [:]
			tileOf = [:]
			stale = []
		}
		let wantedIds = Set(wanted.map(\.id))
		var affected = Set<TileKey>()
		for (id, key) in tileOf where !wantedIds.contains(id) || stale.contains(id) {
			affected.insert(key)
			tileOf[id] = nil
		}
		stale = []
		var keys: [Int: TileKey] = [:]
		for st in wanted where tileOf[st.id] == nil {
			let k = key(st)
			keys[st.id] = k
			affected.insert(k)
		}
		syncedVersion = doc.version
		guard !affected.isEmpty else { return }
		for k in affected { tiles[k] = nil }
		for st in wanted {
			let k = keys[st.id] ?? tileOf[st.id] ?? key(st)
			guard affected.contains(k) else { continue }
			let s = segments(of: st.id)
			guard !s.isEmpty else { continue }
			let tile = tiles[k] ?? Tile(device: device)
			tiles[k] = tile
			tile.append(s, doc.box(st.id), z: st.z)
			tileOf[st.id] = k
		}
		// runs: consecutive strokes of one opaque colour; a translucent one alone
		runs = []
		for st in wanted where tileOf[st.id] != nil {
			let b = doc.box(st.id)
			let opaque = st.color.count < 4 || st.color[3] >= 1
			if opaque, let last = runs.last, last.color == st.color {
				runs[runs.count - 1].to = st.z
				runs[runs.count - 1].lo = simd_min(last.lo, b.lo)
				runs[runs.count - 1].hi = simd_max(last.hi, b.hi)
			} else {
				runs.append(Run(from: st.z, to: st.z, color: st.color, lo: b.lo, hi: b.hi))
			}
		}
	}

	// MARK: frame pacing

	/// Draws now if this refresh has no frame yet and the GPU is free, else on the next chance.
	private func requestFrame() {
		dirty = true
		link?.isPaused = false
		if inFlight == 0 && !drewThisTick { render() }
	}

	@objc private func tick(_ link: CADisplayLink) {
		drewThisTick = false
		settle()
		if dirty && inFlight == 0 {
			render()
		} else if !dirty && live == nil && settling.isEmpty {
			link.isPaused = true
		}
	}

	// MARK: rendering

	private struct Uniforms {
		var size: SIMD2<Float>
		var scale: Float
		var zoom: Float
		var translate: SIMD2<Float>
		var mt = SIMD2<Float>(0, 0)
		/// Extra affine (the selection's) applied before the camera: a b c d, then `mt`.
		var m = SIMD4<Float>(1, 0, 0, 1)
		var color = SIMD4<Float>(0, 0, 0, 1)
		var rule: SIMD4<Float>
	}

	/// One capsule in document points: a.xy, b.xy, then ra, rb.
	private struct Segment {
		var ab: SIMD4<Float>
		var r: SIMD4<Float>
	}

	private func uniforms() -> Uniforms {
		let r = Self.rule
		return Uniforms(
			size: SIMD2(Float(bounds.width), Float(bounds.height)), scale: Float(scale), zoom: Float(camera.zoom),
			translate: SIMD2(Float(camera.translate.x), Float(camera.translate.y)), rule: SIMD4(r[0], r[1], r[2], 1))
	}

	private func seg(_ a: InkPoint, _ b: InkPoint) -> Segment {
		Segment(ab: SIMD4(lowHalf: a.p, highHalf: b.p), r: SIMD4(a.r, b.r, 0, 0))
	}

	private func segments(_ pts: [InkPoint]) -> [Segment] {
		guard let first = pts.first else { return [] }
		if pts.count == 1 { return [seg(first, first)] }
		var out: [Segment] = []
		out.reserveCapacity(pts.count - 1)
		for j in 1..<pts.count { out.append(seg(pts[j - 1], pts[j])) }
		return out
	}

	/// The live stroke: cached segments of its stable part, then the tail with predicted samples.
	private func liveSegments() -> [Segment] {
		guard let live else { return [] }
		let stable = live.stable
		if used < stable.count {
			for j in max(used, 1)..<stable.count { liveSegs.append(seg(stable[j - 1], stable[j])) }
			used = stable.count
		}
		let tail = live.tail(predicted)
		guard let first = tail.first else { return liveSegs }
		var out = liveSegs
		out.reserveCapacity(liveSegs.count + tail.count)
		out.append(seg(stable.last ?? first, first))
		for j in 1..<tail.count { out.append(seg(tail[j - 1], tail[j])) }
		return out
	}

	/// Pixels on screen of a box in document points (a few pixels more for the edge and the
	/// half-pixel minimum width), nil when off screen.
	private func scissor(_ lo: SIMD2<Float>, _ hi: SIMD2<Float>) -> MTLScissorRect? {
		let a = camera.toScreen(lo), b = camera.toScreen(hi)
		let k = scale, pad = 3.0
		let x0 = max(0, Int((a.x * k - pad).rounded(.down))), y0 = max(0, Int((a.y * k - pad).rounded(.down)))
		let w = Int(metal.drawableSize.width), h = Int(metal.drawableSize.height)
		let x1 = min(w, Int((b.x * k + pad).rounded(.up))), y1 = min(h, Int((b.y * k + pad).rounded(.up)))
		guard x1 > x0, y1 > y0 else { return nil }
		return MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
	}

	/// Where the runs go: one encoder for the whole frame, or (Simulator) two passes per run.
	private enum Target {
		case pass(MTLRenderCommandEncoder)
		case passes(MTLCommandBuffer, coverage: MTLTexture, drawable: MTLTexture)
	}

	/// One run, within `rect`: its coverage wiped, drawn (max blending), then composited in
	/// `color` onto the drawable (reading the coverage from tile memory, or from the texture).
	private func drawRun(
		_ target: Target, _ base: Uniforms, color: [Float], affine: Affine? = nil, rect: MTLScissorRect,
		_ draw: (MTLRenderCommandEncoder) -> Void
	) {
		var u = base
		u.color = SIMD4(color[0] * color[3], color[1] * color[3], color[2] * color[3], color[3])
		if let m = affine {
			u.m = SIMD4(m.a, m.b, m.c, m.d)
			u.mt = SIMD2(m.tx, m.ty)
		}
		func coverage(_ e: MTLRenderCommandEncoder) {
			e.setScissorRect(rect)
			e.setRenderPipelineState(wipe)
			e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
			e.setRenderPipelineState(self.coverage)
			e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
			e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
			draw(e)
		}
		func composite(_ e: MTLRenderCommandEncoder) {
			e.setScissorRect(rect)
			e.setRenderPipelineState(ink)
			e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
			e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
		}
		switch target {
		case .pass(let e):
			coverage(e)
			composite(e)
		case .passes(let cb, let cov, let out):
			let p1 = MTLRenderPassDescriptor()
			p1.colorAttachments[0].texture = cov
			p1.colorAttachments[0].loadAction = .load
			p1.colorAttachments[0].storeAction = .store
			if let e = cb.makeRenderCommandEncoder(descriptor: p1) {
				coverage(e)
				e.endEncoding()
			}
			let p2 = MTLRenderPassDescriptor()
			p2.colorAttachments[0].texture = out
			p2.colorAttachments[0].loadAction = .load
			p2.colorAttachments[0].storeAction = .store
			if let e = cb.makeRenderCommandEncoder(descriptor: p2) {
				e.setFragmentTexture(cov, index: 0)
				composite(e)
				e.endEncoding()
			}
		}
	}

	/// The items on screen in array order: a page white, then what the cache has of it (its base
	/// texture, maybe a sharper part on top). Drawn right after the paper, in the frame's first pass.
	/// Selected items come after the others (a dragged page lies on top of the pages it passes,
	/// still under all ink), in array order among themselves, with `selT` (no rotation: items only
	/// move and scale).
	private func drawItems(_ e: MTLRenderCommandEncoder, _ base: Uniforms, _ view: InkBox) {
		guard !doc.items.isEmpty else { return }
		pages.beginFrame()
		var plain = base
		var moved = base
		moved.m = SIMD4(selT.a, selT.b, selT.c, selT.d)
		moved.mt = SIMD2(selT.tx, selT.ty)
		let selected = Set(selectedItems)
		var current: Bool?
		let ordered = doc.items.filter { !selected.contains($0.id) } + doc.items.filter { selected.contains($0.id) }
		e.setRenderPipelineState(itemPipeline)
		e.setFragmentSamplerState(sampler, index: 0)
		let pxPerPt = Float(camera.zoom * scale)
		func quad(_ t: MTLTexture, _ r: InkBox) {
			var q = SIMD4(r.lo.x, r.lo.y, r.hi.x, r.hi.y)
			e.setVertexBytes(&q, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
			e.setFragmentTexture(t, index: 0)
			e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
		}
		for item in ordered {
			let r = doc.rect(item)
			let sel = selected.contains(item.id)
			let shown = sel ? InkBox(lo: simd_min(selT.apply(r.lo), selT.apply(r.hi)), hi: simd_max(selT.apply(r.lo), selT.apply(r.hi))) : r
			guard shown.intersects(view) else { continue }
			if current != sel {
				current = sel
				if sel {
					e.setVertexBytes(&moved, length: MemoryLayout<Uniforms>.stride, index: 1)
				} else {
					e.setVertexBytes(&plain, length: MemoryLayout<Uniforms>.stride, index: 1)
				}
			}
			if case .pdf = item.content { quad(white, r) }
			let px = sel ? pxPerPt * selT.scale : pxPerPt
			for (t, rect) in pages.layers(for: item, pxPerPt: px, visible: view) { quad(t, rect) }
		}
		pages.endFrame()
	}

	/// One frame: the paper, the items, the runs of the tiles in drawing order, then the overlays.
	private func render() {
		let began = CACurrentMediaTime()
		defer { renderTimes.append(CACurrentMediaTime() - began) }
		if allStale || tilesDirty || !stale.isEmpty || syncedVersion != doc.version {
			tilesDirty = false
			syncTiles()
		}
		guard let cov = coverageTexture, let cb = queue.makeCommandBuffer(), let drawable = metal.nextDrawable() else { return }
		dirty = false
		drewThisTick = true
		var u = uniforms()
		let stride = MemoryLayout<Segment>.stride
		let full = MTLScissorRect(x: 0, y: 0, width: Int(metal.drawableSize.width), height: Int(metal.drawableSize.height))

		let pass = MTLRenderPassDescriptor()
		pass.colorAttachments[0].texture = drawable.texture
		pass.colorAttachments[0].loadAction = .dontCare  // the paper covers it
		pass.colorAttachments[0].storeAction = .store
		if onePass {
			pass.colorAttachments[1].texture = cov
			pass.colorAttachments[1].loadAction = .clear
			pass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
			pass.colorAttachments[1].storeAction = .dontCare
		}
		guard let first = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
		first.setRenderPipelineState(paper)
		first.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
		first.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
		let lo = camera.toDoc(.zero), hi = camera.toDoc(CGPoint(x: bounds.width, y: bounds.height))
		drawItems(first, u, InkBox(lo: lo, hi: hi))
		let target: Target
		if onePass {
			target = .pass(first)
		} else {
			first.endEncoding()
			target = .passes(cb, coverage: cov, drawable: drawable.texture)
		}

		// the finished strokes, run by run
		let shown = tiles.values.filter { $0.count > 0 && all($0.lo .<= hi) && all($0.hi .>= lo) }
		for run in runs where all(run.lo .<= hi) && all(run.hi .>= lo) {
			guard let rect = scissor(run.lo, run.hi) else { continue }
			drawRun(target, u, color: run.color, rect: rect) { e in
				for tile in shown {
					guard let (start, n) = tile.span(run.from, run.to) else { continue }
					e.setVertexBuffer(tile.buffer, offset: start * stride, index: 0)
					e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
				}
			}
		}

		// overlays on top: the selection, settling strokes, the live stroke
		for (buf, n, color) in selBuffers {
			drawRun(target, u, color: color, affine: selT, rect: full) { e in
				e.setVertexBuffer(buf, offset: 0, index: 0)
				e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
			}
		}
		var overlay = grouped(settling.keys.compactMap { doc.index(of: $0) }.sorted().map { doc.strokes[$0] })
		if live != nil { overlay.append((liveSegments(), settings.color)) }
		for (segs, color) in overlay where !segs.isEmpty {
			guard let buf = device.makeBuffer(bytes: segs, length: stride * segs.count) else { continue }
			drawRun(target, u, color: color, rect: full) { e in
				e.setVertexBuffer(buf, offset: 0, index: 0)
				e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: segs.count)
			}
		}
		if onePass { first.endEncoding() }

		if let live, let touched = live.samples.last?.t {
			frames += 1
			#if !targetEnvironment(simulator)  // the Simulator SDK has no presented handler
			let id = strokeId
			drawable.addPresentedHandler { @Sendable d in
				let shown = d.presentedTime
				guard shown > 0 else { return }
				Task { @MainActor [weak self] in
					guard let self, id == self.strokeId else { return }
					self.latencies.append(shown - touched)
				}
			}
			#endif
		}
		inFlight += 1
		cb.addCompletedHandler { @Sendable cb in
			let gpu = cb.gpuEndTime - cb.gpuStartTime
			Task { @MainActor [weak self] in
				guard let self else { return }
				self.inFlight -= 1
				if gpu > 0 { self.gpuTimes.append(gpu) }
				if self.dirty && !self.drewThisTick { self.render() }
			}
		}
		cb.present(drawable)
		cb.commit()
	}

	// Segments are mapped by the extra affine `m` (the selection's), then the camera; capsule
	// distance in screen points, coverage = 1 px wide anti-aliased edge, at least half a pixel
	// wide when zoomed out. The paper is drawn per pixel: rules every 32 document pt, faded out
	// when zoomed far out.
	private static let shaders = """
		#include <metal_stdlib>
		using namespace metal;

		struct Uniforms { float2 size; float scale; float zoom; float2 translate; float2 mt; float4 m; float4 color; float4 rule; };
		struct Segment { float4 ab; float4 r; };
		struct SegOut { float4 pos [[position]]; float2 p; float2 a; float2 b; float2 r; };

		float2 place(float2 p, constant Uniforms &u) {
			float2 q = float2(u.m.x * p.x + u.m.z * p.y, u.m.y * p.x + u.m.w * p.y) + u.mt;
			return q * u.zoom + u.translate;
		}

		vertex SegOut segmentVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
				const device Segment *segs [[buffer(0)]], constant Uniforms &u [[buffer(1)]]) {
			Segment s = segs[iid];
			float2 a = place(s.ab.xy, u), b = place(s.ab.zw, u);
			float k = sqrt(abs(u.m.x * u.m.w - u.m.y * u.m.z)) * u.zoom;
			float2 r = max(s.r.xy * k, float2(0.5 / u.scale));
			float pad = max(r.x, r.y) + 1.5 / u.scale;
			float2 lo = min(a, b) - pad, hi = max(a, b) + pad;
			float2 p = float2((vid & 1) ? hi.x : lo.x, (vid & 2) ? hi.y : lo.y);
			SegOut o;
			o.pos = float4(p.x / u.size.x * 2 - 1, 1 - p.y / u.size.y * 2, 0, 1);
			o.p = p; o.a = a; o.b = b; o.r = r;
			return o;
		}

		// "…1": one pass, coverage in attachment 1; "…0": its own pass (Simulator)
		struct Cov { float4 c [[color(1)]]; };

		float capsule(SegOut in, constant Uniforms &u) {
			float2 pa = in.p - in.a, ba = in.b - in.a;
			float bb = dot(ba, ba);
			float h = bb > 0 ? clamp(dot(pa, ba) / bb, 0.0, 1.0) : 0.0;
			float d = length(pa - ba * h) - mix(in.r.x, in.r.y, h);
			return clamp(0.5 - d * u.scale, 0.0, 1.0);
		}

		fragment Cov segmentCoverage1(SegOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
			float c = capsule(in, u);
			return { float4(c, 0, 0, c) };
		}

		fragment float4 segmentCoverage0(SegOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
			float c = capsule(in, u);
			return float4(c, 0, 0, c);
		}

		struct FullOut { float4 pos [[position]]; };

		vertex FullOut fullVertex(uint vid [[vertex_id]]) {
			float2 p = float2((vid << 1) & 2, vid & 2);
			FullOut o;
			o.pos = float4(p * 2 - 1, 0, 1);
			return o;
		}

		float4 paper(FullOut in, constant Uniforms &u);
		fragment float4 paperFragment1(FullOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) { return paper(in, u); }
		fragment float4 paperFragment0(FullOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) { return paper(in, u); }

		float4 paper(FullOut in, constant Uniforms &u) {
			float y = (in.pos.y / u.scale - u.translate.y) / u.zoom;
			float d = abs(y - round(y / 32.0) * 32.0) * u.zoom;
			float half_ = max(0.4 * u.zoom, 0.25 / u.scale);
			float c = clamp(0.5 - (d - half_) * u.scale, 0.0, 1.0) * smoothstep(0.25, 0.4, u.zoom);
			return float4(mix(float3(1.0), u.rule.rgb, c), 1.0);
		}

		// an item: a textured quad, `r` = its rect in document points (lo, hi); premultiplied texels
		struct ItemOut { float4 pos [[position]]; float2 uv; };

		vertex ItemOut itemVertex(uint vid [[vertex_id]], constant float4 &r [[buffer(0)]], constant Uniforms &u [[buffer(1)]]) {
			float2 uv = float2(float(vid & 1), float((vid >> 1) & 1));
			float2 p = place(mix(r.xy, r.zw, uv), u);
			ItemOut o;
			o.pos = float4(p.x / u.size.x * 2 - 1, 1 - p.y / u.size.y * 2, 0, 1);
			o.uv = uv;
			return o;
		}

		fragment float4 itemFragment1(ItemOut in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {
			return t.sample(s, in.uv);
		}
		fragment float4 itemFragment0(ItemOut in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {
			return t.sample(s, in.uv);
		}

		fragment Cov wipeFragment1(FullOut in [[stage_in]]) { return { float4(0) }; }
		fragment float4 wipeFragment0(FullOut in [[stage_in]]) { return float4(0); }

		// reads the coverage of this pixel from tile memory (programmable blending)
		fragment float4 inkFragment1(FullOut in [[stage_in]], float4 cov [[color(1)]], constant Uniforms &u [[buffer(0)]]) {
			return u.color * cov.r;
		}

		fragment float4 inkFragment0(FullOut in [[stage_in]], texture2d<float> cov [[texture(0)]],
				constant Uniforms &u [[buffer(0)]]) {
			return u.color * cov.read(uint2(in.pos.xy)).r;
		}
		"""
}
