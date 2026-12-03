// PKStroke ⇄ InkStroke (docs/native_swift.md §1). Note coordinates = canvas coordinates − origin
// (the note's (0,0) sits in the middle of the huge canvas). A stroke that is only moved gets the
// move baked into its points (no `t`); rotated/scaled or masked strokes keep their transform.
import CommonplaceKit
import PencilKit
import UIKit

enum StrokeCoding {
	static let inkPrefix = "com.apple.ink."

	/// All strokes of a drawing, with ids made unique (bitmap-eraser pieces share date and seed).
	static func encode(_ strokes: [PKStroke], origin: CGPoint, quantize: Bool = true) -> [InkStroke] {
		var seen: [String: Int] = [:]
		return strokes.map { s in
			let base = baseId(s)
			let n = seen[base, default: 0]
			seen[base] = n + 1
			let coded = encode(s, origin: origin, id: n == 0 ? base : "\(base)-\(n)")
			return quantize ? coded.quantized : coded
		}
	}

	/// Creation time in ms + random seed: both survive moves and round trips.
	static func baseId(_ s: PKStroke) -> String {
		"\(Int64((s.path.creationDate.timeIntervalSince1970 * 1000).rounded()))-\(s.randomSeed)"
	}

	/// Points are stored relative to the origin (p − o), so the stored transform only ever meets
	/// small numbers: a rounded rotation applied to points near 500 000 would move them visibly.
	/// note = lin(p − o) + (lin(o) + M.t − o), where lin is the transform without its translation.
	static func encode(_ s: PKStroke, origin o: CGPoint, id: String) -> InkStroke {
		let m = s.transform
		let tx = m.a * o.x + m.c * o.y + m.tx - o.x
		let ty = m.b * o.x + m.d * o.y + m.ty - o.y
		let bake = s.mask == nil && m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1
		var pts: [Double] = []
		pts.reserveCapacity(s.path.count * InkStroke.pointSize)
		for p in s.path {
			pts += [
				p.location.x - o.x + (bake ? tx : 0), p.location.y - o.y + (bake ? ty : 0),
				p.size.width, p.size.height, p.opacity, p.force, p.azimuth, p.altitude, p.timeOffset,
			]
		}
		return InkStroke(
			id: id,
			ink: s.ink.inkType.rawValue.replacingOccurrences(of: inkPrefix, with: ""),
			color: hex(s.ink.color),
			seed: s.randomSeed,
			t: bake ? nil : [m.a, m.b, m.c, m.d, tx, ty],
			pts: pts,
			mask: s.mask.map { svg(moved($0, by: -o.x, -o.y)) }
		)
	}

	/// Points come back in canvas coordinates, as they were drawn: PencilKit keeps them as Float32,
	/// and small points moved by a transform render a hair differently.
	static func decode(_ s: InkStroke, origin o: CGPoint) -> PKStroke {
		let n = InkStroke.pointSize
		let (dx, dy) = (o.x, o.y)
		let points = stride(from: 0, to: s.pts.count - n + 1, by: n).map { (i: Int) -> PKStrokePoint in
			let p = s.pts[i..<i + n].map { CGFloat($0) }
			return PKStrokePoint(
				location: CGPoint(x: p[0] + dx, y: p[1] + dy), timeOffset: TimeInterval(p[8]),
				size: CGSize(width: p[2], height: p[3]), opacity: p[4], force: p[5], azimuth: p[6],
				altitude: p[7])
		}
		let ms = Double(s.id.split(separator: "-").first ?? "") ?? 0
		let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: ms / 1000))
		// canvas = lin(p) + t.t + o − lin(o)
		let t = s.t.map { t in
			CGAffineTransform(
				a: t[0], b: t[1], c: t[2], d: t[3], tx: t[4] + o.x - (t[0] * o.x + t[2] * o.y),
				ty: t[5] + o.y - (t[1] * o.x + t[3] * o.y))
		}
		let type = PKInk.InkType(rawValue: inkPrefix + s.ink) ?? .pen
		return PKStroke(
			ink: PKInk(type, color: color(s.color)), path: path, transform: t ?? .identity,
			mask: s.mask.flatMap(bezier).map { UIBezierPath(cgPath: moved($0, by: o.x, o.y)) },
			randomSeed: s.seed ?? 0)
	}

	private static func moved(_ path: UIBezierPath, by dx: CGFloat, _ dy: CGFloat) -> CGPath {
		var t = CGAffineTransform(translationX: dx, y: dy)
		return path.cgPath.copy(using: &t) ?? path.cgPath
	}

	// MARK: - colours (#rrggbbaa, as drawn in light mode)

	static func hex(_ c: UIColor) -> String {
		var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
		c.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
		return "#" + [r, g, b, a].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
	}

	static func color(_ hex: String) -> UIColor {
		let v = UInt64(hex.dropFirst(), radix: 16) ?? 0xff
		let rgba = hex.count == 9 ? v : (v << 8 | 0xff)
		let c = { (shift: UInt64) in CGFloat((rgba >> shift) & 0xff) / 255 }
		return UIColor(red: c(24), green: c(16), blue: c(8), alpha: c(0))
	}

	// MARK: - masks as SVG path data

	static func svg(_ path: CGPath) -> String {
		var out: [String] = []
		// 3 decimals: the mask is the edge the eraser cut, a shift shows on it
		let f = { (p: CGPoint) in "\((p.x * 1000).rounded() / 1000) \((p.y * 1000).rounded() / 1000)" }
		path.applyWithBlock { el in
			let p = el.pointee.points
			switch el.pointee.type {
			case .moveToPoint: out.append("M\(f(p[0]))")
			case .addLineToPoint: out.append("L\(f(p[0]))")
			case .addQuadCurveToPoint: out.append("Q\(f(p[0])) \(f(p[1]))")
			case .addCurveToPoint: out.append("C\(f(p[0])) \(f(p[1])) \(f(p[2]))")
			case .closeSubpath: out.append("Z")
			@unknown default: break
			}
		}
		return out.joined()
	}

	/// The commands `svg()` writes (absolute M L Q C Z).
	static func bezier(_ d: String) -> UIBezierPath? {
		let path = UIBezierPath()
		var cmd: Character = "M"
		var nums: [CGFloat] = []
		func flush() {
			let p = stride(from: 0, to: nums.count - 1, by: 2).map { CGPoint(x: nums[$0], y: nums[$0 + 1]) }
			switch cmd {
			case "M" where p.count == 1: path.move(to: p[0])
			case "L" where p.count == 1: path.addLine(to: p[0])
			case "Q" where p.count == 2: path.addQuadCurve(to: p[1], controlPoint: p[0])
			case "C" where p.count == 3: path.addCurve(to: p[2], controlPoint1: p[0], controlPoint2: p[1])
			case "Z": path.close()
			default: break
			}
			nums = []
		}
		var token = ""
		for ch in d + " " {
			if "MLQCZ".contains(ch) || ch == " " {
				if let n = Double(token) { nums.append(n) }
				token = ""
				if ch != " " {
					flush()
					cmd = ch
				}
			} else {
				token.append(ch)
			}
		}
		flush()
		return path.isEmpty ? nil : path
	}
}
