// Ink editor: pan, zoom and the editing overlay for our engine. A transparent UIScrollView lies over
// the Metal view (as the item layer followed the PKCanvasView in the M0 spike): fingers pan and
// pinch it with the system's momentum and bounce, its offset and zoom become the ink view's
// camera, and the touches its gestures don't take (the Pencil, a finger on the selection, one
// finger with "Fingers draw") go on to the ink view. Between the two lies the overlay (lasso,
// selection frame with its handles, eraser circle); the selection's menu lies on top.
// Gestures of the canvas: a two-finger tap undoes, a three-finger tap redoes, a long press (a
// finger, or the Pencil with the select tool; never on the selection) opens a menu with Paste.
import CommonplaceKit
import UIKit

final class InkCanvas: UIView, UIScrollViewDelegate, UIPencilInteractionDelegate, UIGestureRecognizerDelegate,
	UIEditMenuInteractionDelegate
{
	let ink = InkView()
	private let overlay = OverlayView()
	private let scroll = PencilScroll()
	private let menu = SelectionMenu()
	/// Stands for the document while zooming; never drawn.
	private let zoomView = UIView()
	static let side: CGFloat = 1_000_000
	/// Where the document's (0,0) sits in the scroll view's content (at zoom 1).
	static let origin = CGPoint(x: side / 2, y: side / 2)
	private var placed = false
	var onZoom: ((Double) -> Void)?
	/// Pencil double tap or squeeze, with the system's preferred action.
	var onPencilAction: ((UIPencilPreferredAction) -> Void)?
	var onUndo: (() -> Void)?
	var onRedo: (() -> Void)?
	/// "Paste" of the long press menu, at that point (screen points).
	var onPaste: ((CGPoint) -> Void)?
	/// What a selection action did ("Copied", …), for the pill under the bar.
	var onNotice: ((String) -> Void)?
	private var editMenu: UIEditMenuInteraction!
	private let longPress = UILongPressGestureRecognizer()

	var fingers = false {
		didSet {
			ink.fingers = fingers
			scroll.panGestureRecognizer.minimumNumberOfTouches = fingers ? 2 : 1
		}
	}

	init() {
		super.init(frame: .zero)
		clipsToBounds = true
		for v in [ink, overlay] as [UIView] {
			v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			addSubview(v)
		}
		overlay.isUserInteractionEnabled = false
		zoomView.frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
		zoomView.isUserInteractionEnabled = false  // hits land on the scroll view itself
		scroll.addSubview(zoomView)
		scroll.contentSize = zoomView.frame.size
		scroll.minimumZoomScale = 0.1
		scroll.maximumZoomScale = 8
		scroll.backgroundColor = .clear
		scroll.contentInsetAdjustmentBehavior = .never
		scroll.showsHorizontalScrollIndicator = false
		scroll.showsVerticalScrollIndicator = false
		scroll.scrollsToTop = false
		scroll.delaysContentTouches = false
		scroll.delegate = self
		scroll.ink = ink
		scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		addSubview(scroll)
		let fingersOnly = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
		scroll.panGestureRecognizer.allowedTouchTypes = fingersOnly
		scroll.pinchGestureRecognizer?.allowedTouchTypes = fingersOnly
		addSubview(menu)
		menu.isHidden = true
		menu.onDelete = { [weak self, ink] in
			ink.deleteSelection()
			self?.onNotice?("Deleted")
		}
		menu.onCopy = { [weak self, ink] in
			InkPasteboard.write(ink.copySelection())
			self?.onNotice?("Copied")
		}
		menu.onCut = { [weak self, ink] in
			InkPasteboard.write(ink.copySelection())
			ink.deleteSelection()
			self?.onNotice?("Cut")
		}
		menu.onDuplicate = { [weak self, ink] in
			ink.duplicateSelection()
			self?.onNotice?("Duplicated")
		}
		menu.onColor = { [ink] c in ink.recolorSelection(c) }
		menu.onLayout = { [ink] l in ink.layoutSelection(l) }
		menu.onAlone = { [ink] in ink.toggleAloneSelection() }
		menu.onWholePdf = { [ink] in ink.selectWholePdf() }
		menu.state = { [ink] in (ink.selectedPdf, ink.selectedItems.count) }
		ink.onOverlay = { [weak self] in self?.refreshOverlay() }
		let pencil = UIPencilInteraction()
		pencil.delegate = self
		addInteraction(pencil)
		// two fingers undo, three redo (the two-finger tap waits until it can't be three); the
		// touches a tap takes are cancelled for the ink view, so its finger tap doesn't select too
		let undo = UITapGestureRecognizer(target: self, action: #selector(undoTap))
		undo.numberOfTouchesRequired = 2
		let redo = UITapGestureRecognizer(target: self, action: #selector(redoTap))
		redo.numberOfTouchesRequired = 3
		undo.require(toFail: redo)
		longPress.addTarget(self, action: #selector(pressed))
		longPress.allowableMovement = 10
		longPress.delegate = self
		for g in [undo, redo, longPress] {
			g.allowedTouchTypes = g === longPress ? fingersOnly + [NSNumber(value: UITouch.TouchType.pencil.rawValue)] : fingersOnly
			addGestureRecognizer(g)
		}
		editMenu = UIEditMenuInteraction(delegate: self)
		addInteraction(editMenu)
	}

	@objc private func undoTap() { onUndo?() }
	@objc private func redoTap() { onRedo?() }

	@objc private func pressed(_ g: UILongPressGestureRecognizer) {
		guard g.state == .began else { return }
		editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: g.location(in: self)))
	}

	/// The long press: fingers in every tool but a drawing pen, the Pencil only with the select tool;
	/// never on the selection (it would cancel a drag that starts with a pause).
	func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
		guard g === longPress else { return true }
		let pencil = touch.type == .pencil
		if pencil ? ink.tool != .lasso : (ink.fingers && ink.tool == .pen) { return false }
		return !ink.grabs(touch.location(in: ink), finger: !pencil)
	}

	func editMenuInteraction(
		_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]
	) -> UIMenu? {
		let p = configuration.sourcePoint
		return UIMenu(children: [
			UIAction(title: "Paste", image: UIImage(systemName: "doc.on.clipboard"), attributes: InkPasteboard.has ? [] : .disabled) {
				[weak self] _ in self?.onPaste?(p)
			}
		])
	}

	required init?(coder: NSCoder) { fatalError() }

	override func layoutSubviews() {
		super.layoutSubviews()
		ink.frame = bounds
		overlay.frame = bounds
		scroll.frame = bounds
		if !placed && bounds.width > 0 {
			placed = true
			reset()
		}
		refreshOverlay()
	}

	/// Zoom 1 with the document's (0,0) in the top-left corner.
	func reset() {
		scroll.setZoomScale(1, animated: false)
		scroll.contentOffset = Self.origin
		follow()
	}

	/// Sets the camera directly (stress test); the scroll view doesn't follow.
	func setCamera(_ c: Camera) {
		ink.camera = c
		onZoom?(c.zoom)
	}

	/// Moves the scroll view so that the ink view's camera becomes `c` (demos).
	func show(_ c: Camera) {
		scroll.setZoomScale(c.zoom, animated: false)
		scroll.contentOffset = CGPoint(x: Self.origin.x * c.zoom - c.translate.x, y: Self.origin.y * c.zoom - c.translate.y)
		follow()
	}

	private func follow() {
		let z = Double(scroll.zoomScale)
		let o = scroll.contentOffset
		ink.camera = Camera(zoom: z, translate: SIMD2(Double(Self.origin.x) * z - Double(o.x), Double(Self.origin.y) * z - Double(o.y)))
		onZoom?(z)
	}

	/// The overlay and the menu after a change of the camera, tool, lasso, eraser or selection.
	private func refreshOverlay() {
		let cam = ink.camera
		let eraser = ink.eraserAt.map { (cam.toScreen($0), CGFloat(ink.eraserSize)) }
		let frame = ink.selectionFrame()
		// insert space: the line across the view and the band of the room made (or taken away)
		let space = ink.spaceGuide.map { g in
			let a = cam.toScreen(g.at)
			let d = CGFloat(Double(g.d) * cam.zoom)
			return g.axis == .down
				? (line: (CGPoint(x: 0, y: a.y), CGPoint(x: bounds.width, y: a.y)),
					band: CGRect(x: 0, y: min(a.y, a.y + d), width: bounds.width, height: abs(d)), adding: d > 0)
				: (line: (CGPoint(x: a.x, y: 0), CGPoint(x: a.x, y: bounds.height)),
					band: CGRect(x: min(a.x, a.x + d), y: 0, width: abs(d), height: bounds.height), adding: d > 0)
		}
		overlay.update(lasso: ink.lasso.map(cam.toScreen), selection: frame, eraser: eraser, space: space)
		guard let frame, !frame.dragging else {
			menu.isHidden = true
			return
		}
		menu.show(items: !ink.selectedItems.isEmpty, pdf: ink.selectedPdf != nil)
		let top = frame.quad.map(\.y).min() ?? 0
		let midX = frame.quad.map(\.x).reduce(0, +) / 4
		let size = menu.intrinsicContentSize
		// above the rotate handle, or below the selection when there is no room
		var y = (frame.canRotate ? min(top, frame.rotateHandle.y) : top) - size.height - 14
		if y < 8 { y = (frame.quad.map(\.y).max() ?? 0) + 14 }
		menu.frame = CGRect(
			x: min(max(midX - size.width / 2, 8), max(bounds.width - size.width - 8, 8)), y: y, width: size.width, height: size.height)
		menu.isHidden = false
	}

	func viewForZooming(in scrollView: UIScrollView) -> UIView? { zoomView }
	func scrollViewDidScroll(_ scrollView: UIScrollView) { follow() }
	func scrollViewDidZoom(_ scrollView: UIScrollView) { follow() }

	func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
		onPencilAction?(UIPencilInteraction.preferredTapAction)
	}

	func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
		if squeeze.phase == .ended { onPencilAction?(UIPencilInteraction.preferredSqueezeAction) }
	}
}

/// Hands the touches its gestures leave alone (the Pencil, a finger on the selection, one
/// finger with "Fingers draw") to the ink view.
private final class PencilScroll: UIScrollView {
	weak var ink: InkView?

	override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
		if g === panGestureRecognizer, let ink, ink.hitsSelection(g.location(in: ink)) { return false }
		return super.gestureRecognizerShouldBegin(g)
	}

	override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { ink?.touchesBegan(touches, with: event) }
	override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { ink?.touchesMoved(touches, with: event) }
	override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { ink?.touchesEnded(touches, with: event) }
	override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { ink?.touchesCancelled(touches, with: event) }
	override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) { ink?.touchesEstimatedPropertiesUpdated(touches) }
}

/// Lasso path, selection frame and handles, where a dragged page drops, eraser circle, the
/// insert-space line and band (screen points).
private final class OverlayView: UIView {
	private let band = CAShapeLayer()
	private let guide = CAShapeLayer()
	private let lasso = CAShapeLayer()
	private let frameLayer = CAShapeLayer()
	private let handles = CAShapeLayer()
	private let drop = CAShapeLayer()
	private let eraser = CAShapeLayer()
	private let accent = UIColor.systemBlue.cgColor

	override init(frame: CGRect) {
		super.init(frame: frame)
		for l in [band, guide, drop, lasso, frameLayer, handles, eraser] {
			l.fillColor = nil
			l.lineWidth = 1.5
			layer.addSublayer(l)
		}
		lasso.strokeColor = accent
		lasso.lineDashPattern = [6, 4]
		lasso.fillColor = UIColor.systemBlue.withAlphaComponent(0.05).cgColor
		frameLayer.strokeColor = accent
		frameLayer.lineDashPattern = [6, 4]
		handles.strokeColor = accent
		handles.fillColor = UIColor.white.cgColor
		drop.strokeColor = accent
		drop.lineWidth = 3
		drop.fillColor = UIColor.systemBlue.withAlphaComponent(0.12).cgColor
		eraser.strokeColor = UIColor.gray.cgColor
		eraser.fillColor = UIColor.gray.withAlphaComponent(0.08).cgColor
		guide.strokeColor = accent
		guide.lineDashPattern = [6, 4]
		band.lineWidth = 0
	}

	required init?(coder: NSCoder) { fatalError() }

	func update(
		lasso pts: [CGPoint], selection: SelectionFrame?, eraser at: (CGPoint, CGFloat)?,
		space: (line: (CGPoint, CGPoint), band: CGRect, adding: Bool)?
	) {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		if let s = space {
			guide.path = polygon([s.line.0, s.line.1], close: false)
			band.path = UIBezierPath(rect: s.band).cgPath
			// blue while adding room, grey while taking it away
			band.fillColor = (s.adding ? UIColor.systemBlue.withAlphaComponent(0.12) : UIColor.gray.withAlphaComponent(0.2)).cgColor
		} else {
			guide.path = nil
			band.path = nil
		}
		lasso.path = pts.count > 1 ? polygon(pts, close: false) : nil
		if let s = selection {
			frameLayer.path = polygon(s.quad, close: true)
			let h = UIBezierPath()
			if s.canRotate {
				let top = CGPoint(x: (s.quad[0].x + s.quad[1].x) / 2, y: (s.quad[0].y + s.quad[1].y) / 2)
				h.move(to: top)
				h.addLine(to: s.rotateHandle)
				h.append(UIBezierPath(ovalIn: CGRect(x: s.rotateHandle.x - 7, y: s.rotateHandle.y - 7, width: 14, height: 14)))
			}
			h.append(UIBezierPath(ovalIn: CGRect(x: s.scaleHandle.x - 7, y: s.scaleHandle.y - 7, width: 14, height: 14)))
			handles.path = h.cgPath
			drop.path = s.drop.map { polygon($0, close: true) }
		} else {
			frameLayer.path = nil
			handles.path = nil
			drop.path = nil
		}
		if let (c, r) = at {
			eraser.path = UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).cgPath
		} else {
			eraser.path = nil
		}
		CATransaction.commit()
	}

	private func polygon(_ pts: [CGPoint], close: Bool) -> CGPath {
		let p = UIBezierPath()
		p.move(to: pts[0])
		for q in pts.dropFirst() { p.addLine(to: q) }
		if close { p.close() }
		return p.cgPath
	}
}

/// Cut · Copy · Duplicate · Colour · Delete, above the selection, on interactive Liquid Glass (it
/// answers a press); with items no Duplicate and Colour, and for a PDF's pages a Layout menu.
private final class SelectionMenu: UIView {
	var onDelete: (() -> Void)?
	var onCopy: (() -> Void)?
	var onCut: (() -> Void)?
	var onDuplicate: (() -> Void)?
	var onColor: (([Float]) -> Void)?
	var onLayout: ((PdfLayout) -> Void)?
	var onAlone: (() -> Void)?
	var onWholePdf: (() -> Void)?
	/// The selected PDF and how many items are selected, read when the Layout menu opens.
	var state: (() -> (pdf: (gid: String, layout: PdfLayout, alone: Bool)?, items: Int))?
	private let stack = UIStackView()
	private let glass: UIVisualEffectView = {
		let g = UIGlassEffect(style: .regular)
		g.isInteractive = true
		return UIVisualEffectView(effect: g)
	}()
	private var duplicate: UIButton!
	private var colour: UIButton!
	private var layout: UIButton!

	override init(frame: CGRect) {
		super.init(frame: frame)
		tintColor = .label  // monochrome, as the bar
		glass.cornerConfiguration = .capsule()
		glass.frame = bounds
		glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		addSubview(glass)
		stack.axis = .horizontal
		stack.spacing = 4
		stack.translatesAutoresizingMaskIntoConstraints = false
		glass.contentView.addSubview(stack)
		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 8),
			stack.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -8),
			stack.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
			stack.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
		])
		stack.addArrangedSubview(button("Cut", "scissors") { [weak self] in self?.onCut?() })
		stack.addArrangedSubview(button("Copy", "doc.on.doc") { [weak self] in self?.onCopy?() })
		duplicate = button("Duplicate", "plus.square.on.square") { [weak self] in self?.onDuplicate?() }
		stack.addArrangedSubview(duplicate)
		colour = button("Colour", "paintpalette") {}
		colour.menu = UIMenu(children: InkColors.all.map { name, c in
			UIAction(title: name, image: UIImage(systemName: "circle.fill")?.withTintColor(
				InkColors.ui(c, opaque: true), renderingMode: .alwaysOriginal)
			) { [weak self] _ in self?.onColor?(c) }
		})
		colour.showsMenuAsPrimaryAction = true
		stack.addArrangedSubview(colour)
		layout = button("Layout", "square.grid.2x2") {}
		// built when it opens, from the layout of that moment
		layout.menu = UIMenu(children: [
			UIDeferredMenuElement.uncached { [weak self] done in done(self?.layoutMenu() ?? []) }
		])
		layout.showsMenuAsPrimaryAction = true
		stack.addArrangedSubview(layout)
		stack.addArrangedSubview(button("Delete", "trash") { [weak self] in self?.onDelete?() })
	}

	required init?(coder: NSCoder) { fatalError() }

	/// Duplicate and Colour only for ink alone; Layout for a PDF's pages.
	func show(items: Bool, pdf: Bool) {
		if duplicate.isHidden != items { duplicate.isHidden = items }
		if colour.isHidden != items { colour.isHidden = items }
		if layout.isHidden == pdf { layout.isHidden = !pdf }
	}

	/// Grid / Free; for a grid Columns, Rows, Gutter, Scale, "Own row" (one page selected, more
	/// than one in a row), "Notes beside pages move along"; "Select whole PDF".
	private func layoutMenu() -> [UIMenuElement] {
		guard let (pdf, count) = state?(), let pdf else { return [] }
		let l = pdf.layout
		let free = l.layout == .free
		// the layout as a grid (old column, row and spread layouts become the same grid).
		var grid = l
		switch l.layout {
		case .column: (grid.cols, grid.rows) = (1, nil)
		case .row: (grid.cols, grid.rows) = (nil, 1)
		case .spread: (grid.cols, grid.rows) = (2, nil)
		case .grid, .free: if grid.cols == nil && grid.rows == nil { grid.cols = 1 }
		}
		grid.layout = .grid
		grid.coverAlone = false
		func pick(_ title: String, _ on: Bool, _ edit: (inout PdfLayout) -> Void) -> UIAction {
			var new = grid
			edit(&new)
			return UIAction(title: title, state: on ? .on : .off) { [weak self] _ in self?.onLayout?(new) }
		}
		var loose = l
		loose.layout = .free
		var out: [UIMenuElement] = [
			UIMenu(options: .displayInline, children: [
				pick("Grid", !free) { _ in },
				UIAction(title: "Free", state: free ? .on : .off) { [weak self] _ in self?.onLayout?(loose) },
			])
		]
		if !free {
			let isGrid = l.layout == .grid || l.layout == .column || l.layout == .row
			out.append(UIMenu(title: "Columns", children: (1...4).map { (n: Int) in
				pick("\(n)", isGrid && grid.cols == n) { ($0.cols, $0.rows) = (n, nil) }
			}))
			out.append(UIMenu(title: "Rows", children: (1...2).map { (n: Int) in
				pick("\(n)", isGrid && grid.rows == n) { ($0.cols, $0.rows) = (nil, n) }
			}))
			out.append(UIMenu(title: "Gutter", children: [0.0, 12, 24, 48].map { g in
				pick("\(Int(g)) pt", l.gap == g) { $0.gap = g }
			}))
			out.append(UIMenu(title: "Scale", children: [0.5, 0.75, 1, 1.5].map { s in
				pick("\(Int(s * 100)) %", abs(l.scale - s) < 1e-6) { $0.scale = s }
			}))
			var toggles: [UIMenuElement] = []
			if count == 1, l.layout == .grid, (l.cols ?? l.rows ?? 1) > 1 {
				// a rows grid fills column by column: a page alone gets a column
				toggles.append(UIAction(title: l.rows != nil ? "Own column" : "Own row", state: pdf.alone ? .on : .off) { [weak self] _ in self?.onAlone?() })
			}
			var beside = l
			beside.beside = l.besideOn ? false : nil
			toggles.append(
				UIAction(title: "Notes beside pages move along", state: l.besideOn ? .on : .off) { [weak self] _ in
					self?.onLayout?(beside)
				})
			out.append(UIMenu(options: .displayInline, children: toggles))
		}
		out.append(UIAction(title: "Select whole PDF", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.onWholePdf?() })
		return out
	}

	override var intrinsicContentSize: CGSize {
		let s = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
		return CGSize(width: s.width + 16, height: 44)
	}

	private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> UIButton {
		var c = UIButton.Configuration.plain()
		c.title = title
		c.image = UIImage(systemName: icon)
		c.imagePadding = 4
		c.buttonSize = .small
		return UIButton(configuration: c, primaryAction: UIAction { _ in action() })
	}
}

/// The pen colours (palette, selection menu, settings).
enum InkColors {
	static let all: [(String, [Float])] = [
		("Black", [0.08, 0.08, 0.1, 1]), ("Blue", [0.1, 0.25, 0.75, 1]), ("Red", [0.8, 0.15, 0.15, 1]),
		("Green", [0.1, 0.5, 0.3, 1]), ("Highlighter", [1, 0.85, 0.1, 0.4]),
	]

	static func ui(_ c: [Float], opaque: Bool = false) -> UIColor {
		UIColor(red: CGFloat(c[0]), green: CGFloat(c[1]), blue: CGFloat(c[2]), alpha: opaque || c.count < 4 ? 1 : CGFloat(c[3]))
	}
}

/// Clips on the system pasteboard as JSON under our own type, so a copy survives switching notes.
enum InkPasteboard {
	static var has: Bool { UIPasteboard.general.contains(pasteboardTypes: [InkClip.pasteboardType]) }

	static func write(_ clip: InkClip?) {
		guard let clip, let data = try? JSONEncoder().encode(clip) else { return }
		UIPasteboard.general.setData(data, forPasteboardType: InkClip.pasteboardType)
	}

	static func read() -> InkClip? {
		UIPasteboard.general.data(forPasteboardType: InkClip.pasteboardType).flatMap { try? JSONDecoder().decode(InkClip.self, from: $0) }
	}
}
