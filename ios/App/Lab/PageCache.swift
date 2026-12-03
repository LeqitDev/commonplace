// Ink lab: GPU textures of the items' content (PDF pages, images) for `InkView`. Rendering never
// blocks a frame: CoreGraphics draws on a serial background queue (which owns the CGPDFDocuments
// and image sources), the texture is filled there, and the view gets a frame when it arrived.
// Until then an item shows white (a page) or nothing (an image).
// - A page's base texture: the whole page at min(2048 / long side, 2) px/pt, mipmapped (zoomed
//   far out, many texels fall on one pixel). Requested as soon as the page is drawn.
// - A sharp texture, when the zoom needs more than the base: the visible part of the page at the
//   screen's px/pt, aligned to the screen's pixels so its texels fall on pixels. `sharpen` asks for
//   it once the zoom has settled; it is drawn over the base while the px/pt is within 10 % of it.
// - An image: one texture, decoded at what the zoom needs (2 × its size on screen, at most the
//   file's own size and 4096 px); a settled zoom that needs more decodes it again.
// Textures live in an LRU by bytes; base textures (and images) drawn in the last frame are never
// evicted.
import CommonplaceKit
import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

final class PageCache {
	/// Called on the main thread when a texture arrived (the view requests a frame).
	var onReady: (() -> Void)?

	private let budget: Int
	private let worker: Worker
	private var entries: [Key: Entry] = [:]
	private var bytes = 0
	/// Requests on their way (base pages and images: one at a time per key).
	private var pending: Set<Key> = []
	/// The sharp request on its way per item: its token and what it will cover.
	private var pendingSharp: [Key: (token: Int, density: Double, frac: InkBox)] = [:]
	private var token = 0
	/// Bumped per frame; an entry drawn in the last frame carries its value.
	private var generation = 0
	/// Images: the file's own long side in px, once known.
	private var native: [String: Int] = [:]
	/// Files that couldn't be drawn (not added, or not a PDF/image): not asked again until added.
	private var missing: Set<String> = []
	/// Per file, how often it was added: a failure of a job sent before the latest add doesn't
	/// mark it missing (the add was queued behind that job).
	private var adds: [String: Int] = [:]
	/// An image texture's long side at most (a big photo zoomed in would fill the budget alone),
	/// and never over the device's largest 2D texture.
	private let maxImagePx: Int

	init(device: MTLDevice, budget: Int = 256 << 20) {
		self.budget = budget
		maxImagePx = min(4096, device.supportsFamily(.apple3) ? 16384 : 8192)
		worker = Worker(device: device)
		worker.deliver = { [weak self] job, r in
			Task { @MainActor in self?.arrived(job, r) }
		}
	}

	func addPdf(_ fileId: String, data: Data) {
		missing.remove(fileId)
		adds[fileId, default: 0] += 1
		worker.addPdf(fileId, data)
	}

	func addImage(_ fileId: String, data: Data) {
		missing.remove(fileId)
		adds[fileId, default: 0] += 1
		worker.addImage(fileId, data)
	}

	/// Natural page sizes in pt (mediaBox, rotation applied), nil if the data isn't a PDF.
	nonisolated static func pageSizes(_ data: Data) -> [(w: Double, h: Double)]? {
		guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider), doc.numberOfPages > 0
		else { return nil }
		return (1...doc.numberOfPages).map { n in
			guard let page = doc.page(at: n) else { return (0, 0) }
			let s = natural(page)
			return (Double(s.width), Double(s.height))
		}
	}

	/// Starts a frame: what `layers` hands out from now on counts as visible.
	func beginFrame() { generation += 1 }

	/// What to draw for `item` now, back to front: the base texture over its whole rect, maybe a
	/// sharper one over part of it. Empty while nothing is ready (the view draws white).
	func layers(for item: InkItem, pxPerPt: Float, visible: InkBox) -> [(texture: MTLTexture, rect: InkBox)] {
		let rect = Self.rect(item)
		switch item.content {
		case .pdf(let file, let p):
			var out: [(texture: MTLTexture, rect: InkBox)] = []
			let base = Key(file: file, page: p.page, kind: .base)
			if let e = entries[base] {
				e.used = generation
				out.append((e.texture, rect))
			} else if !pending.contains(base) && !missing.contains(file) {
				pending.insert(base)
				let s = Self.baseScale(p)
				submit(
					Job(key: base, token: 0, file: file, page: p.page, density: s, frac: InkBox(lo: .zero, hi: .one),
						width: Int((p.w * s).rounded(.up)), height: Int((p.h * s).rounded(.up)), maxPx: 0))
			}
			let sharp = Key(file: file, page: p.page, kind: .sharp, item: item.id)
			if let e = entries[sharp], abs(Self.density(item, p, pxPerPt) / e.density - 1) <= 0.1 {
				e.used = generation
				out.append((e.texture, Self.part(rect, e.frac)))
			}
			return out
		case .image(let file):
			let key = Key(file: file, page: 0, kind: .image)
			if let e = entries[key] {
				e.used = generation
				return [(e.texture, rect)]
			}
			if !pending.contains(key) && !missing.contains(file) {
				pending.insert(key)
				request(image: file, key, maxPx: imagePx(item, pxPerPt))
			}
			return []
		default:
			return []
		}
	}

	/// Called ~150 ms after the zoom stopped: renders sharp parts for what is visible.
	func sharpen(_ items: [InkItem], pxPerPt: Float, visible: InkBox) {
		for item in items {
			let rect = Self.rect(item)
			guard rect.intersects(visible) else { continue }
			switch item.content {
			case .pdf(let file, let p):
				let key = Key(file: file, page: p.page, kind: .sharp, item: item.id)
				let density = Self.density(item, p, pxPerPt)
				guard density > Self.baseScale(p) * 1.05, let frac = sharpPart(rect, pxPerPt: pxPerPt, visible: visible) else {
					continue
				}
				// what is on screen of the page, as a fraction of it
				let seen = Self.fraction(rect, InkBox(lo: simd_max(rect.lo, visible.lo), hi: simd_min(rect.hi, visible.hi)))
				func covers(_ d: Double, _ f: InkBox) -> Bool {
					abs(density / d - 1) <= 0.1 && f.lo.x <= seen.lo.x + 1e-4 && f.lo.y <= seen.lo.y + 1e-4
						&& f.hi.x >= seen.hi.x - 1e-4 && f.hi.y >= seen.hi.y - 1e-4
				}
				if let e = entries[key], covers(e.density, e.frac) { continue }
				if let q = pendingSharp[key], covers(q.density, q.frac) { continue }
				token += 1
				pendingSharp[key] = (token, density, frac)
				let px = Self.part(rect, frac)
				submit(
					Job(key: key, token: token, file: file, page: p.page, density: density, frac: frac,
						width: Int(((px.hi.x - px.lo.x) * pxPerPt).rounded()), height: Int(((px.hi.y - px.lo.y) * pxPerPt).rounded()),
						maxPx: 0))
			case .image(let file):
				let key = Key(file: file, page: 0, kind: .image)
				guard let e = entries[key], !pending.contains(key) else { continue }
				let want = imagePx(item, pxPerPt)
				if Double(want) > e.density * 1.1 && Double(native[file] ?? .max) > e.density {
					pending.insert(key)
					request(image: file, key, maxPx: want)
				}
			default:
				continue
			}
		}
	}

	// MARK: inside

	private nonisolated enum Kind: Sendable { case base, sharp, image }

	private nonisolated struct Key: Hashable, Sendable {
		var file: String
		var page: Int
		var kind: Kind
		/// Sharp textures belong to an item (its visible part); the others to the file's page.
		var item = ""
	}

	private final class Entry {
		let texture: MTLTexture
		let bytes: Int
		let kind: Kind
		/// px per page pt (pages), the long side in px (images).
		let density: Double
		/// The part of the item it covers, as fractions of its rect.
		let frac: InkBox
		var used: Int

		init(_ r: Result, used: Int) {
			texture = r.texture.t
			bytes = r.bytes
			kind = r.job.key.kind
			density = r.job.kind == .image ? Double(max(r.texture.t.width, r.texture.t.height)) : r.job.density
			frac = r.job.frac
			self.used = used
		}
	}

	/// What the worker draws: a page (or part of it) at `density` px per page pt into a
	/// `width × height` texture, or an image at most `maxPx` on its long side.
	private nonisolated struct Job: Sendable {
		var key: Key
		var token: Int
		var file: String
		var page: Int
		var density: Double
		var frac: InkBox
		var width: Int
		var height: Int
		var maxPx: Int
		/// The file's add count when the job was sent (`adds`).
		var added = 0
		var kind: Kind { key.kind }
	}

	private nonisolated struct Texture: @unchecked Sendable { let t: MTLTexture }

	private nonisolated struct Result: Sendable {
		var job: Job
		var texture: Texture
		var bytes: Int
		/// Images: the file's own long side in px.
		var native: Int
	}

	private func submit(_ job: Job) {
		var job = job
		job.added = adds[job.file] ?? 0
		worker.render(job)
	}

	private func request(image file: String, _ key: Key, maxPx: Int) {
		submit(Job(key: key, token: 0, file: file, page: 0, density: 0, frac: InkBox(lo: .zero, hi: .one), width: 0, height: 0, maxPx: maxPx))
	}

	/// A texture arrived. Nil: the file isn't there or can't be drawn; a base page or image job
	/// sent after the file's latest add marks it missing (asked again once it's added). A failed
	/// sharp job only drops that sharp part.
	private func arrived(_ job: Job, _ r: Result?) {
		let key = job.key
		if key.kind == .sharp {
			// an older request (the zoom moved on): dropped
			guard pendingSharp[key]?.token == job.token else { return }
			pendingSharp[key] = nil
		} else {
			pending.remove(key)
		}
		guard let r else {
			if key.kind != .sharp && job.added == (adds[key.file] ?? 0) { missing.insert(key.file) }
			return
		}
		if key.kind == .image { native[key.file] = r.native }
		if let old = entries[key] { bytes -= old.bytes }
		entries[key] = Entry(r, used: generation)
		bytes += r.bytes
		evict(keep: key)
		onReady?()
	}

	/// Least recently drawn first, until the budget holds; base textures and images drawn in the
	/// last frame (an item's only texture) and the one just arrived stay, even over the budget.
	private func evict(keep: Key) {
		guard bytes > budget else { return }
		let order = entries.filter { $0.key != keep && ($0.value.kind == .sharp || $0.value.used < generation) }
			.sorted { $0.value.used < $1.value.used }
		for (k, e) in order {
			guard bytes > budget else { break }
			entries[k] = nil
			bytes -= e.bytes
		}
	}

	/// The part of the page to sharpen, as fractions of it: what is visible plus an eighth of the
	/// view on each side (short pans stay sharp), its edges on the screen's pixel grid (`visible.lo`
	/// is the screen's top-left pixel corner), at most 8192 px a side. Nil if nothing is visible.
	private func sharpPart(_ rect: InkBox, pxPerPt: Float, visible: InkBox) -> InkBox? {
		let step = 1 / pxPerPt
		func part(_ margin: Float) -> InkBox {
			let m = (visible.hi - visible.lo) * margin
			let lo = simd_max(rect.lo, visible.lo - m), hi = simd_min(rect.hi, visible.hi + m)
			// inwards onto the grid, so the part stays inside the page
			let a = visible.lo + ((lo - visible.lo) / step).rounded(.up) * step
			let b = visible.lo + ((hi - visible.lo) / step).rounded(.down) * step
			return InkBox(lo: a, hi: b)
		}
		var p = part(1.0 / 8)
		if simd_reduce_max((p.hi - p.lo) * pxPerPt) > 8192 { p = part(0) }
		let size = (p.hi - p.lo) * pxPerPt
		guard size.x >= 1, size.y >= 1, simd_reduce_max(size) <= 8192 else { return nil }
		return Self.fraction(rect, p)
	}

	private func imagePx(_ item: InkItem, _ pxPerPt: Float) -> Int {
		let want = min(Int((2 * Double(pxPerPt) * max(item.w, item.h)).rounded(.up)), maxImagePx)
		return max(16, min(want, native[Self.fileId(item)] ?? want))
	}

	private static func fileId(_ item: InkItem) -> String {
		if case .image(let f) = item.content { return f }
		return ""
	}

	private static func rect(_ item: InkItem) -> InkBox {
		InkBox(lo: SIMD2(Float(item.x), Float(item.y)), hi: SIMD2(Float(item.x + item.w), Float(item.y + item.h)))
	}

	/// px per page pt of the base texture.
	private static func baseScale(_ p: PdfPlacement) -> Double { min(2048 / max(p.w, p.h, 1), 2) }

	/// px per page pt the screen needs for this item (its scale on the canvas included).
	private static func density(_ item: InkItem, _ p: PdfPlacement, _ pxPerPt: Float) -> Double {
		Double(pxPerPt) * item.w / max(p.w, 1)
	}

	/// `b` as fractions of `rect`.
	private static func fraction(_ rect: InkBox, _ b: InkBox) -> InkBox {
		let size = simd_max(rect.hi - rect.lo, SIMD2(repeating: 1e-6))
		return InkBox(lo: (b.lo - rect.lo) / size, hi: (b.hi - rect.lo) / size)
	}

	/// The part of `rect` given as fractions.
	private static func part(_ rect: InkBox, _ f: InkBox) -> InkBox {
		let size = rect.hi - rect.lo
		return InkBox(lo: rect.lo + f.lo * size, hi: rect.lo + f.hi * size)
	}

	/// A page's size in pt as shown: its mediaBox, turned by its rotation.
	private nonisolated static func natural(_ page: CGPDFPage) -> CGSize {
		let box = page.getBoxRect(.mediaBox)
		let turned = ((Int(page.rotationAngle) % 360) + 360) % 360 % 180 != 0
		return turned ? CGSize(width: box.height, height: box.width) : box.size
	}

	// MARK: the background queue

	/// Owns the documents and image sources; everything in it runs on `queue`.
	private nonisolated final class Worker: @unchecked Sendable {
		let device: MTLDevice
		let commands: MTLCommandQueue
		let queue = DispatchQueue(label: "ink.pages", qos: .userInitiated)
		var deliver: (@Sendable (Job, Result?) -> Void)?
		private var pdfs: [String: CGPDFDocument] = [:]
		private var images: [String: CGImageSource] = [:]

		init(device: MTLDevice) {
			self.device = device
			commands = device.makeCommandQueue()!
		}

		func addPdf(_ file: String, _ data: Data) {
			queue.async { [self] in
				if let p = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(p) { pdfs[file] = doc }
			}
		}

		func addImage(_ file: String, _ data: Data) {
			queue.async { [self] in
				if let src = CGImageSourceCreateWithData(data as CFData, nil) { images[file] = src }
			}
		}

		func render(_ job: Job) {
			queue.async { [self] in
				deliver?(job, job.kind == .image ? image(job) : page(job))
			}
		}

		private func page(_ job: Job) -> Result? {
			guard let doc = pdfs[job.file], let page = doc.page(at: job.page + 1), job.width > 0, job.height > 0,
				let ctx = context(job.width, job.height)
			else { return nil }
			ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
			ctx.fill(CGRect(x: 0, y: 0, width: job.width, height: job.height))
			// the whole page would be natural × density px; this bitmap is the part `frac` of it
			// (CoreGraphics counts y from the bottom)
			let size = PageCache.natural(page)
			let (pw, ph) = (Double(size.width) * job.density, Double(size.height) * job.density)
			ctx.translateBy(x: -Double(job.frac.lo.x) * pw, y: -(1 - Double(job.frac.hi.y)) * ph)
			ctx.scaleBy(x: job.density, y: job.density)
			// at scale 1 the drawing transform only turns and moves (it never scales up)
			ctx.concatenate(page.getDrawingTransform(.mediaBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
			ctx.clip(to: page.getBoxRect(.mediaBox))
			ctx.interpolationQuality = .high
			ctx.drawPDFPage(page)
			return upload(job, ctx, mipmapped: job.kind == .base, native: 0)
		}

		private func image(_ job: Job) -> Result? {
			guard let src = images[job.file],
				let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
				let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
			else { return nil }
			let native = max(w, h)
			let opts: [CFString: Any] = [
				kCGImageSourceCreateThumbnailFromImageAlways: true,
				kCGImageSourceCreateThumbnailWithTransform: true,
				kCGImageSourceThumbnailMaxPixelSize: min(native, max(job.maxPx, 1)),
				kCGImageSourceShouldCacheImmediately: true,
			]
			guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), let ctx = context(img.width, img.height)
			else { return nil }
			ctx.clear(CGRect(x: 0, y: 0, width: img.width, height: img.height))
			ctx.interpolationQuality = .high
			ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
			return upload(job, ctx, mipmapped: true, native: native)
		}

		/// BGRA, premultiplied, as the drawable (rows top first, as Metal's).
		private func context(_ w: Int, _ h: Int) -> CGContext? {
			CGContext(
				data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
				space: CGColorSpace(name: CGColorSpace.sRGB)!,
				bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
		}

		private func upload(_ job: Job, _ ctx: CGContext, mipmapped: Bool, native: Int) -> Result? {
			guard let data = ctx.data else { return nil }
			let (w, h) = (ctx.width, ctx.height)
			let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: mipmapped)
			d.usage = .shaderRead
			d.storageMode = .shared
			guard let t = device.makeTexture(descriptor: d) else { return nil }
			t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
			if mipmapped, t.mipmapLevelCount > 1, let cb = commands.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
				blit.generateMipmaps(for: t)
				blit.endEncoding()
				cb.commit()
				cb.waitUntilCompleted()  // this queue only
			}
			return Result(job: job, texture: Texture(t: t), bytes: w * h * 4 * (mipmapped ? 4 : 3) / 3, native: native)
		}
	}
}
