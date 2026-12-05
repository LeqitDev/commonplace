// Strokes of the app's own engine in the ink format: `InkStroke` with `ink: "cp"`, the raw
// samples (x, y, force, time since the stroke's start) and the pen that shapes them. The web
// draws them with a port of `InkShape.points` (`inkPoints()` in src/lib/ink.ts), so a note looks
// the same in both. Samples are rounded to what is stored the moment a stroke ends
// (`quantized`), so the iPad never shows anything the saved data wouldn't reproduce.
import Foundation

extension InkPen {
	public init(_ s: PenSettings) {
		self.init(
			width: Double(s.width), pressure: Double(s.pressure), curve: Double(s.curve), thinning: Double(s.thinning),
			streamline: Double(s.streamline), spline: s.spline, taperStart: Double(s.taperStart), taperEnd: Double(s.taperEnd))
	}

	/** Back to settings (what the stored stroke doesn't say keeps the defaults). */
	public var settings: PenSettings {
		var s = PenSettings()
		s.width = Float(width)
		s.pressure = Float(pressure)
		s.curve = Float(curve)
		s.thinning = Float(thinning)
		s.streamline = Float(streamline)
		s.spline = spline
		s.taperStart = Float(taperStart)
		s.taperEnd = Float(taperEnd)
		return s
	}
}

public enum InkCoding {
	/** Samples rounded as they are stored: x, y to 0.01 pt, force to 0.001, time to 0.1 ms since
	 * the first sample. */
	public static func quantized(_ samples: [InkSample]) -> [InkSample] {
		guard let t0 = samples.first?.t else { return [] }
		return samples.map { s in
			var q = s
			q.p = SIMD2(Float(rounded(s.p.x, 100)), Float(rounded(s.p.y, 100)))
			q.force = Float(rounded(s.force, 1000))
			q.t = ((s.t - t0) * 10_000).rounded() / 10_000
			return q
		}
	}

	private static func rounded(_ v: Float, _ k: Double) -> Double { (Double(v) * k).rounded() / k }

	/** "#rrggbbaa" */
	public static func hex(_ c: [Float]) -> String {
		"#" + (0..<4).map { i in
			let v = Int((min(max(i < c.count ? c[i] : 1, 0), 1) * 255).rounded())
			return String(format: "%02x", v)
		}.joined()
	}

	public static func color(_ hex: String) -> [Float] {
		let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
		var out: [Float] = []
		var i = h.startIndex
		while i < h.endIndex, let j = h.index(i, offsetBy: 2, limitedBy: h.endIndex), out.count < 4 {
			out.append(Float(Int(h[i..<j], radix: 16) ?? 255) / 255)
			i = j
		}
		while out.count < 3 { out.append(0) }
		if out.count < 4 { out.append(1) }
		return out
	}

	/** A document stroke as stored. Its id is a hash of what is stored, so an unchanged stroke
	 * keeps it (and its tile keeps its content id) across saves and reloads. */
	public static func encode(_ st: DocStroke) -> InkStroke {
		let t0 = st.samples.first?.t ?? 0
		var samples: [Double] = []
		samples.reserveCapacity(st.samples.count * InkStroke.sampleSize)
		for s in st.samples {
			samples += [
				rounded(s.p.x, 100), rounded(s.p.y, 100), rounded(s.force, 1000), ((s.t - t0) * 10_000).rounded() / 10_000,
			]
		}
		let t = st.t
		let m: [Double]? =
			t == .identity
			? nil
			: [Double(t.a), Double(t.b), Double(t.c), Double(t.d), Double(t.tx), Double(t.ty)].enumerated().map { i, n in
				let k = i < 4 ? 1e6 : 1e3
				return (n * k).rounded() / k
			}
		let color = hex(st.color)
		var h: UInt64 = 0xcbf2_9ce4_8422_2325
		func mix(_ v: UInt64) {
			h ^= v
			h = h &* 0x100_0000_01b3
		}
		for n in samples + (m ?? []) { mix(n.bitPattern) }
		for b in color.utf8 { mix(UInt64(b)) }
		mix(UInt64(bitPattern: Int64(st.z)))
		for b in (st.on ?? "").utf8 { mix(UInt64(b)) }
		return InkStroke(
			id: "cp-" + String(h, radix: 36), ink: "cp", color: color, t: m, pts: [], samples: samples, pen: st.pen,
			z: st.z, on: st.on)
	}

	/** The samples, transform and colour of a stored "cp" stroke (nil for PencilKit strokes). */
	public static func decode(_ s: InkStroke) -> (samples: [InkSample], t: Affine, color: [Float], pen: PenSettings, z: Int?, on: String?)? {
		guard s.ink == "cp", let raw = s.samples, let pen = s.pen else { return nil }
		var samples: [InkSample] = []
		var i = 0
		while i + InkStroke.sampleSize <= raw.count {
			samples.append(InkSample(p: SIMD2(Float(raw[i]), Float(raw[i + 1])), force: Float(raw[i + 2]), t: raw[i + 3]))
			i += InkStroke.sampleSize
		}
		let m = s.t ?? [1, 0, 0, 1, 0, 0]
		let t = Affine(a: Float(m[0]), b: Float(m[1]), c: Float(m[2]), d: Float(m[3]), tx: Float(m[4]), ty: Float(m[5]))
		return (samples, t, color(s.color), pen.settings, s.z, s.on)
	}

	/** The document's strokes in tiles, ready to upload (`Tiles.data`/`Tiles.id` per tile), with
	 * `keeping`: strokes the app doesn't draw (PencilKit ones of older notes), stored as they came. */
	public static func tiles(_ doc: InkDocument, keeping: [InkStroke] = []) -> [String: InkTile] {
		Tiles.bucket(doc.strokes.map { encode($0) } + keeping)
	}
}
