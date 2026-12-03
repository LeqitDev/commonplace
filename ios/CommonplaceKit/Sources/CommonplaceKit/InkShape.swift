// Ink lab (docs/native_swift.md, "Ink lab"): how raw Pencil samples become a stroke of our own
// engine. Positions and force are smoothed, the radius follows force and speed, a Catmull-Rom
// spline fills the gaps between samples and the ends taper. The result is a list of circles
// (centre + radius) whose consecutive pairs are drawn as capsules. Computed anew for every frame
// from the whole stroke, so predicted samples never leave anything behind.
import Foundation

public struct InkSample: Equatable, Sendable {
	public var p: SIMD2<Float>
	/// 0…1 (force / maximum possible force; 0.5 for fingers).
	public var force: Float
	public var altitude: Float
	public var azimuth: Float
	/// Seconds (UITouch.timestamp).
	public var t: Double

	public init(p: SIMD2<Float>, force: Float = 0.5, altitude: Float = .pi / 2, azimuth: Float = 0, t: Double) {
		self.p = p
		self.force = force
		self.altitude = altitude
		self.azimuth = azimuth
		self.t = t
	}
}

public struct PenSettings: Codable, Equatable, Sendable {
	// The defaults are the pen the user picked on the iPad (docs/native_swift.md §4a, 2026-12-03).
	/// Line width in pt at medium force.
	public var width: Float = 2
	/// How much force changes the width (0 = not at all).
	public var pressure: Float = 0.25
	/// Exponent on the force: > 1 needs a firmer press for a thick line.
	public var curve: Float = 1.5
	/// How much speed thins the line (0 = not at all).
	public var thinning: Float = 0.3
	/// Smoothing of the positions (0 = raw, 0.9 = heavy, lags behind the pen).
	public var streamline: Float = 0.5
	/// Catmull-Rom curve between samples instead of straight pieces.
	public var spline = false
	/// Length in pt over which the start/end grows from nothing.
	public var taperStart: Float = 0
	public var taperEnd: Float = 0
	/// Draw UIKit's predicted touches ahead of the pen.
	public var prediction = false
	/// RGBA, 0…1.
	public var color: [Float] = [0.08, 0.08, 0.1, 1]

	public init() {}

	public static let presets: [(name: String, pen: PenSettings)] = [
		("Default", PenSettings()),
		("Ballpoint", with { $0.width = 1.6; $0.curve = 1; $0.thinning = 0.1; $0.streamline = 0.25; $0.spline = true; $0.prediction = true }),
		("Fountain pen", with { $0.spline = true; $0.prediction = true; $0.width = 2.2; $0.pressure = 0.75; $0.curve = 1.3; $0.thinning = 0.3; $0.streamline = 0.4; $0.taperStart = 4; $0.taperEnd = 8 }),
		("Felt tip", with { $0.spline = true; $0.prediction = true; $0.curve = 1; $0.width = 2.8; $0.pressure = 0.15; $0.thinning = 0; $0.streamline = 0.3 }),
		("Brush", with { $0.spline = true; $0.prediction = true; $0.width = 5; $0.pressure = 1; $0.curve = 1.6; $0.thinning = 0.5; $0.streamline = 0.5; $0.taperStart = 12; $0.taperEnd = 24 }),
	]

	private static func with(_ change: (inout PenSettings) -> Void) -> PenSettings {
		var p = PenSettings()
		change(&p)
		return p
	}
}

public struct InkPoint: Equatable, Sendable {
	public var p: SIMD2<Float>
	public var r: Float

	public init(_ p: SIMD2<Float>, _ r: Float) {
		self.p = p
		self.r = r
	}
}

public enum InkShape {
	/// Speed (pt/s) at which `thinning` takes full effect.
	static let fastSpeed: Float = 1000

	/// The stroke as circles. `predicted` samples follow the real ones (same smoothing); `final`
	/// ends the stroke on the raw last sample and tapers the end.
	public static func points(
		_ samples: [InkSample], predicted: [InkSample] = [], settings s: PenSettings, final: Bool = false
	) -> [InkPoint] {
		let all = samples + (s.prediction && !final ? predicted : [])
		guard !all.isEmpty else { return [] }

		// 1. smoothing (position, force, speed), radius per sample
		var smoother = Smoother()
		var smooth: [InkPoint] = []
		for x in all { smoother.feed(x, &smooth, s) }
		if final, let last = samples.last, len(last.p - smooth[smooth.count - 1].p) >= 0.05 {
			smooth.append(InkPoint(last.p, smooth[smooth.count - 1].r))
		}

		// 2. spline between the smoothed points
		var out: [InkPoint] = []
		out.reserveCapacity(smooth.count * 3)
		for i in 0..<(smooth.count - 1) { emit(smooth, i, s, into: &out) }
		out.append(smooth[smooth.count - 1])

		// 3. tapers by arc length
		if s.taperStart > 0 || (final && s.taperEnd > 0) {
			var length: [Float] = [0]
			length.reserveCapacity(out.count)
			for i in 1..<out.count { length.append(length[i - 1] + len(out[i].p - out[i - 1].p)) }
			let total = length[length.count - 1]
			for i in out.indices {
				if s.taperStart > 0 { out[i].r *= smoothstep(length[i] / s.taperStart) }
				if final && s.taperEnd > 0 { out[i].r *= smoothstep((total - length[i]) / s.taperEnd) }
			}
		}
		return out
	}

	/// Smoothing state: one raw sample in, at most one smoothed point out (a sample too close to
	/// the last point only updates its radius).
	struct Smoother: Sendable {
		var q = SIMD2<Float>.zero
		var f: Float = 0
		var v: Float = 0
		var prev: InkSample?

		mutating func feed(_ x: InkSample, _ smooth: inout [InkPoint], _ s: PenSettings) {
			guard let p = prev else {
				(q, f, v, prev) = (x.p, x.force, 0, x)
				smooth.append(InkPoint(q, radius(f, v, s)))
				return
			}
			let keep = min(max(s.streamline, 0), 0.95)
			let dt = Float(x.t - p.t)
			if dt > 0 { v += (len(x.p - p.p) / dt - v) * 0.3 }
			prev = x
			q += (x.p - q) * (1 - keep)
			f += (x.force - f) * (1 - keep)
			if len(q - smooth[smooth.count - 1].p) < 0.05 {
				smooth[smooth.count - 1].r = radius(f, v, s)
			} else {
				smooth.append(InkPoint(q, radius(f, v, s)))
			}
		}
	}

	/// The points of the piece from `smooth[i]` towards `smooth[i + 1]`, without its end.
	static func emit(_ smooth: [InkPoint], _ i: Int, _ s: PenSettings, into out: inout [InkPoint]) {
		guard s.spline else {
			out.append(smooth[i])
			return
		}
		let p0 = smooth[max(i - 1, 0)].p, p1 = smooth[i].p, p2 = smooth[i + 1].p
		let p3 = smooth[min(i + 2, smooth.count - 1)].p
		let r1 = smooth[i].r, r2 = smooth[i + 1].r
		let n = max(1, Int((len(p2 - p1) / step(min(r1, r2))).rounded(.up)))
		for k in 0..<n {
			let t = Float(k) / Float(n)
			out.append(InkPoint(catmullRom(p0, p1, p2, p3, t), r1 + (r2 - r1) * t))
		}
	}

	/// The smoothing state after each sample: smoothed position, force and the radius there. A
	/// stroke cut after sample `i` continues exactly as before when its next piece starts with a
	/// sample at `p`/`force` of entry `i` (only the speed for `thinning` starts anew).
	public static func trace(_ samples: [InkSample], settings s: PenSettings) -> [(p: SIMD2<Float>, force: Float, r: Float)] {
		var smoother = Smoother()
		var scratch: [InkPoint] = []
		var out: [(p: SIMD2<Float>, force: Float, r: Float)] = []
		out.reserveCapacity(samples.count)
		for x in samples {
			smoother.feed(x, &scratch, s)
			if scratch.count > 2 { scratch.removeFirst(scratch.count - 1) }
			out.append((smoother.q, smoother.f, radius(smoother.f, smoother.v, s)))
		}
		return out
	}

	/// Largest spline step for a radius: 1 pt, finer for thin lines.
	public static func step(_ r: Float) -> Float { min(1, max(0.25, r / 2)) }

	static func radius(_ force: Float, _ speed: Float, _ s: PenSettings) -> Float {
		let fp = powf(min(max(force, 0), 1), max(s.curve, 0.05))
		let byForce = 1 + ((0.25 + 1.5 * fp) - 1) * min(max(s.pressure, 0), 1)
		let bySpeed = 1 - min(max(s.thinning, 0), 1) * min(speed / fastSpeed, 1)
		return max(s.width / 2 * byForce * bySpeed, 0.1)
	}

	static func catmullRom(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>, _ p2: SIMD2<Float>, _ p3: SIMD2<Float>, _ t: Float) -> SIMD2<Float> {
		let t2 = t * t, t3 = t2 * t
		let a = 2 * p1
		let b = (p2 - p0) * t
		let c = (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
		let d = (3 * p1 - p0 - 3 * p2 + p3) * t3
		return (a + b + c + d) * 0.5
	}

	static func smoothstep(_ x: Float) -> Float {
		let t = min(max(x, 0), 1)
		return t * t * (3 - 2 * t)
	}

	static func len(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }
}

/// The live stroke, built as samples arrive: `stable` holds the points no later sample changes,
/// `tail(predicted)` the rest, so a frame costs only the newest samples (the whole stroke anew
/// takes ~9 ms per frame for a long stroke in a Debug build). `stable + tail(p)` equals
/// `InkShape.points(samples, predicted: p)`. A late force goes back to its sample and replays
/// from there.
public struct InkBuilder: Sendable {
	public let settings: PenSettings
	public private(set) var samples: [InkSample] = []
	/// Final points of the stroke so far (the start taper applied).
	public private(set) var stable: [InkPoint] = []
	private var smoother = InkShape.Smoother()
	private var smooth: [InkPoint] = []
	/// Pieces of `smooth` already in `stable`.
	private var done = 0
	/// Arc length up to the last stable point.
	private var total: Float = 0

	/// The state before each sample, to replay from it.
	private struct Mark: Sendable {
		var smoother: InkShape.Smoother
		var smoothCount: Int
		var last: InkPoint?
		var stableCount: Int
		var done: Int
		var total: Float
	}
	private var marks: [Mark] = []

	public init(settings: PenSettings) { self.settings = settings }

	public mutating func append(_ x: InkSample) {
		marks.append(Mark(smoother: smoother, smoothCount: smooth.count, last: smooth.last, stableCount: stable.count, done: done, total: total))
		samples.append(x)
		smoother.feed(x, &smooth, settings)
		// a piece is final once the radius at its end and the point after it are
		let ready = settings.spline ? smooth.count - 2 : smooth.count - 1
		while done < ready {
			let from = stable.count
			InkShape.emit(smooth, done, settings, into: &stable)
			for j in from..<stable.count {
				if j > 0 { total += InkShape.len(stable[j].p - stable[j - 1].p) }
				if settings.taperStart > 0 { stable[j].r *= InkShape.smoothstep(total / settings.taperStart) }
			}
			done += 1
		}
	}

	/// The Pencil's final force for sample `i` (it often arrives a few ms late). Returns how many
	/// points of `stable` stayed as they were.
	@discardableResult
	public mutating func setForce(_ force: Float, at i: Int) -> Int {
		guard i < samples.count, samples[i].force != force else { return stable.count }
		let m = marks[i]
		smoother = m.smoother
		smooth.removeSubrange(m.smoothCount...)
		if let last = m.last { smooth[m.smoothCount - 1] = last }
		stable.removeSubrange(m.stableCount...)
		(done, total) = (m.done, m.total)
		var redo = Array(samples[i...])
		redo[0].force = force
		samples.removeSubrange(i...)
		marks.removeSubrange(i...)
		for x in redo { append(x) }
		return m.stableCount
	}

	/// The points after `stable`, with the predicted samples.
	public func tail(_ predicted: [InkSample] = []) -> [InkPoint] {
		guard !smooth.isEmpty else { return [] }
		let offset = max(done - 1, 0)
		var w = Array(smooth[offset...])
		var sm = smoother
		if settings.prediction { for x in predicted { sm.feed(x, &w, settings) } }
		var out: [InkPoint] = []
		for g in done..<(offset + w.count - 1) { InkShape.emit(w, g - offset, settings, into: &out) }
		out.append(w[w.count - 1])
		if settings.taperStart > 0 {
			var t = total
			var prev = stable.last?.p
			for j in out.indices {
				if let p = prev { t += InkShape.len(out[j].p - p) }
				prev = out[j].p
				out[j].r *= InkShape.smoothstep(t / settings.taperStart)
			}
		}
		return out
	}
}
