// Ink notes (`Note.type === 'ink'`), written by the iPad app (docs/native_swift.md): with
// PencilKit (B-spline control points, drawn here as an approximation) or with its own ink engine
// (`ink: 'cp'`: raw samples + the pen that shapes them, drawn here exactly as on the iPad by the
// same algorithm: `inkPoints()` is a port of `InkShape.points` in CommonplaceKit).
// The note doc holds placed items and the ids of its tiles; the strokes live in tile blobs
// (`/files/<id>`, JSON). The web only reads them.
import { getStroke } from 'perfect-freehand';
import type { PdfLayout } from './canvas.ts';

export interface InkDoc {
	v: 1;
	/** Placed objects, drawn below the strokes, in array order. */
	items: InkItem[];
	/** "<tx>,<ty>" → file id of that tile's strokes (`<noteId>.<content hash>`, never changes). */
	tiles: Record<string, string>;
	/** Recognised handwriting, for search. */
	text?: string;
}

/** The canvas layouts, plus the iPad's grid (`cols` or `rows`) and free placement. */
export type InkPdfLayout =
	| PdfLayout
	| {
			layout: 'grid' | 'free';
			cols?: number;
			rows?: number;
			gap: number;
			scale: number;
			coverAlone?: boolean;
			beside?: boolean;
	  };

export type InkItem = { id: string; x: number; y: number; w: number; h: number } & (
	| { kind: 'image'; fileId: string }
	| {
			kind: 'pdf';
			fileId: string;
			pdf: {
				gid: string;
				page: number;
				w: number;
				h: number;
				layout: InkPdfLayout;
				/** Position in the layout when it differs from `page`. */
				slot?: number;
				/** The page sits alone in its row. */
				alone?: boolean;
				/** Empty space after the page, pt. */
				space?: number;
			};
	  }
	/** A markdown note, shown as a card. */
	| { kind: 'note'; noteId: string }
	/** Any other media: preview, player or link. */
	| { kind: 'file'; fileId: string }
	/** A typed markdown text box. */
	| { kind: 'text'; text: string }
);

export interface InkTile {
	v: 1;
	strokes: InkStroke[];
}

export interface InkStroke {
	id: string;
	/** PencilKit's ink type without "com.apple.ink.": pen, pencil, marker, monoline, fountainpen,
	 * watercolor, crayon, …, or 'cp' for a stroke of the app's own engine (`samples` + `pen`). */
	ink: string;
	/** #rrggbbaa */
	color: string;
	/** PKStroke.randomSeed (pencil texture); the web doesn't use it. */
	seed?: number;
	/** Affine transform a b c d tx ty, if not the identity. */
	t?: [number, number, number, number, number, number];
	/** Flat B-spline control points, PT_SIZE numbers each (empty for 'cp'). */
	pts: number[];
	/** SVG path left by the bitmap eraser. */
	mask?: string;
	/** 'cp': raw samples, SAMPLE_SIZE numbers each (before `t`). */
	samples?: number[];
	/** 'cp': how the samples become the stroke. */
	pen?: InkPen;
	/** 'cp': drawing order across all tiles (higher on top); a stable number, not a position. */
	z?: number;
	/** The id of the PDF page item the stroke belongs to (moves with it); absent = free. */
	on?: string;
}

/** The shape settings of the app's own pen (`PenSettings` in CommonplaceKit's InkShape.swift). */
export interface InkPen {
	/** Line width in pt at medium force. */
	width: number;
	/** How much force changes the width (0…1). */
	pressure: number;
	/** Exponent on the force. */
	curve: number;
	/** How much speed thins the line (0…1). */
	thinning: number;
	/** Smoothing of the positions (0…0.95). */
	streamline: number;
	/** Catmull-Rom curve between samples. */
	spline: boolean;
	/** Lengths in pt over which the start/end grow from nothing. */
	taperStart: number;
	taperEnd: number;
}

/** Numbers per 'cp' sample: x, y, force (0…1), time (s since the stroke's start). */
export const SAMPLE_SIZE = 4;

/** Numbers per control point: x, y, w, h, opacity, force, azimuth, altitude, time. */
export const PT_SIZE = 9;
/** Tile size in points. */
export const TILE = 1024;

export const emptyInk = (): InkDoc => ({ v: 1, items: [], tiles: {} });

/** Key of the tile a point lies in. */
export const tileOf = (x: number, y: number) => `${Math.floor(x / TILE)},${Math.floor(y / TILE)}`;

/** Text for search: the recognised handwriting and the text boxes. */
export const inkText = (doc: InkDoc | undefined) =>
	[doc?.text, ...(doc?.items ?? []).map((i) => (i.kind === 'text' ? i.text : ''))]
		.filter(Boolean)
		.join('\n\n');

/** Points along the uniform cubic B-spline of `pts` (each PT_SIZE numbers, all of them
 * interpolated). The ends are repeated so the curve starts and ends at the first and last point. */
export function spline(pts: number[]): number[][] {
	const cps: number[][] = [];
	for (let i = 0; i + PT_SIZE <= pts.length; i += PT_SIZE) cps.push(pts.slice(i, i + PT_SIZE));
	if (cps.length < 2) return cps;
	const p = [cps[0], cps[0], ...cps, cps.at(-1)!, cps.at(-1)!];
	const out: number[][] = [];
	for (let s = 0; s + 3 < p.length; s++) {
		const [a, b, c, d] = [p[s], p[s + 1], p[s + 2], p[s + 3]];
		const steps = Math.max(1, Math.ceil(Math.hypot(c[0] - b[0], c[1] - b[1]) / 2));
		for (let k = s === 0 ? 0 : 1; k <= steps; k++) {
			const u = k / steps;
			const w = [
				(1 - u) ** 3,
				3 * u ** 3 - 6 * u ** 2 + 4,
				-3 * u ** 3 + 3 * u ** 2 + 3 * u + 1,
				u ** 3
			];
			out.push(a.map((_, j) => (w[0] * a[j] + w[1] * b[j] + w[2] * c[j] + w[3] * d[j]) / 6));
		}
	}
	return out;
}

/** SVG path data of the stroke's filled outline (in note coordinates, transform applied). */
export function outline(s: InkStroke): string {
	const [a, b, c, d, tx, ty] = s.t ?? [1, 0, 0, 1, 0, 0];
	const k = Math.sqrt(Math.abs(a * d - b * c)) || 1;
	const pts = spline(s.pts);
	const max = Math.max(...pts.map((p) => p[2])) || 1;
	// thinning 1: radius = size · pressure, so size = max / 2 and pressure = w / max gives width w
	const poly = getStroke(
		pts.map((p) => [a * p[0] + c * p[1] + tx, b * p[0] + d * p[1] + ty, p[2] / max]),
		{
			size: (max * k) / 2,
			thinning: 1,
			smoothing: 0.5,
			streamline: 0,
			simulatePressure: false,
			last: true,
			// PencilKit's marker has a flat chisel end
			...(s.ink === 'marker' && { start: { cap: false }, end: { cap: false } })
		}
	);
	if (poly.length < 2) return '';
	const f = (n: number) => +n.toFixed(2);
	// quadratic curves through the midpoints (perfect-freehand's README)
	let path = `M${f(poly[0][0])} ${f(poly[0][1])}Q`;
	for (let i = 0; i < poly.length; i++) {
		const [x0, y0] = poly[i];
		const [x1, y1] = poly[(i + 1) % poly.length];
		path += `${f(x0)} ${f(y0)} ${f((x0 + x1) / 2)} ${f((y0 + y1) / 2)} `;
	}
	return path + 'Z';
}

// ---- the app's own engine ('cp' strokes), a port of InkShape.points (final stroke)

/** A circle of the stroke: centre and radius, in note coordinates. */
export type InkPoint = [x: number, y: number, r: number];

const clamp = (v: number, lo: number, hi: number) => Math.min(Math.max(v, lo), hi);

/** Speed (pt/s) at which `thinning` takes full effect. */
const FAST = 1000;

function penRadius(force: number, speed: number, pen: InkPen) {
	const fp = clamp(force, 0, 1) ** Math.max(pen.curve, 0.05);
	const byForce = 1 + (0.25 + 1.5 * fp - 1) * clamp(pen.pressure, 0, 1);
	const bySpeed = 1 - clamp(pen.thinning, 0, 1) * Math.min(speed / FAST, 1);
	return Math.max((pen.width / 2) * byForce * bySpeed, 0.1);
}

/** The finished stroke as circles whose neighbours are joined as capsules: smoothing of position
 * and force, radius from force and speed, Catmull-Rom between samples, tapers by arc length.
 * `t` is applied (the radius grows with its scale). Same steps as InkShape.points in Swift. */
export function inkPoints(s: InkStroke): InkPoint[] {
	const pen = s.pen;
	const raw = s.samples ?? [];
	if (!pen || raw.length < SAMPLE_SIZE) return [];
	const keep = clamp(pen.streamline, 0, 0.95);
	const smooth: InkPoint[] = [];
	let [qx, qy, f, v] = [0, 0, 0, 0];
	let [px, py, pt] = [0, 0, 0];
	for (let i = 0; i + SAMPLE_SIZE <= raw.length; i += SAMPLE_SIZE) {
		const [x, y, force, t] = [raw[i], raw[i + 1], raw[i + 2], raw[i + 3]];
		if (i === 0) {
			[qx, qy, f, v] = [x, y, force, 0];
			smooth.push([qx, qy, penRadius(f, v, pen)]);
		} else {
			const dt = t - pt;
			if (dt > 0) v += (Math.hypot(x - px, y - py) / dt - v) * 0.3;
			qx += (x - qx) * (1 - keep);
			qy += (y - qy) * (1 - keep);
			f += (force - f) * (1 - keep);
			const last = smooth[smooth.length - 1];
			if (Math.hypot(qx - last[0], qy - last[1]) < 0.05) last[2] = penRadius(f, v, pen);
			else smooth.push([qx, qy, penRadius(f, v, pen)]);
		}
		[px, py, pt] = [x, y, t];
	}
	// the stroke ends where the pen lifted
	const end = smooth[smooth.length - 1];
	if (Math.hypot(px - end[0], py - end[1]) >= 0.05) smooth.push([px, py, end[2]]);

	const step = (r: number) => Math.min(1, Math.max(0.25, r / 2));
	const out: InkPoint[] = [];
	for (let i = 0; i + 1 < smooth.length; i++) {
		if (!pen.spline) {
			out.push([...smooth[i]]);
			continue;
		}
		const p0 = smooth[Math.max(i - 1, 0)];
		const [p1, p2] = [smooth[i], smooth[i + 1]];
		const p3 = smooth[Math.min(i + 2, smooth.length - 1)];
		const n = Math.max(
			1,
			Math.ceil(Math.hypot(p2[0] - p1[0], p2[1] - p1[1]) / step(Math.min(p1[2], p2[2])))
		);
		for (let k = 0; k < n; k++) {
			const t = k / n;
			const [t2, t3] = [t * t, t * t * t];
			const cr = (j: 0 | 1) =>
				(2 * p1[j] +
					(p2[j] - p0[j]) * t +
					(2 * p0[j] - 5 * p1[j] + 4 * p2[j] - p3[j]) * t2 +
					(3 * p1[j] - p0[j] - 3 * p2[j] + p3[j]) * t3) *
				0.5;
			out.push([cr(0), cr(1), p1[2] + (p2[2] - p1[2]) * t]);
		}
	}
	out.push([...smooth[smooth.length - 1]]);

	if (pen.taperStart > 0 || pen.taperEnd > 0) {
		const smoothstep = (x: number) => {
			const t = clamp(x, 0, 1);
			return t * t * (3 - 2 * t);
		};
		const length = [0];
		for (let i = 1; i < out.length; i++)
			length.push(length[i - 1] + Math.hypot(out[i][0] - out[i - 1][0], out[i][1] - out[i - 1][1]));
		const total = length[length.length - 1];
		out.forEach((p, i) => {
			if (pen.taperStart > 0) p[2] *= smoothstep(length[i] / pen.taperStart);
			if (pen.taperEnd > 0) p[2] *= smoothstep((total - length[i]) / pen.taperEnd);
		});
	}

	const [a, b, c, d, tx, ty] = s.t ?? [1, 0, 0, 1, 0, 0];
	const k = Math.sqrt(Math.abs(a * d - b * c));
	return out.map(([x, y, r]) => [a * x + c * y + tx, b * x + d * y + ty, r * k]);
}

/** SVG path data of a 'cp' stroke: the union of its capsules (a quad along the outer tangents
 * between neighbouring circles, and the circles where the line bends), all wound the same way, so
 * `fill-rule: nonzero` fills each spot once, as the iPad's coverage pass does. Radii below `minR`
 * are raised to it (the iPad keeps lines at least half a device pixel wide when zoomed out). */
export function capsulePath(circles: InkPoint[], minR = 0): string {
	const pts: InkPoint[] =
		minR > 0 ? circles.map(([x, y, r]) => [x, y, Math.max(r, minR)]) : circles;
	const f = (n: number) => +n.toFixed(2);
	const circle = ([x, y, r]: InkPoint) =>
		`M${f(x + r)} ${f(y)}A${f(r)} ${f(r)} 0 1 1 ${f(x - r)} ${f(y)}A${f(r)} ${f(r)} 0 1 1 ${f(x + r)} ${f(y)}Z`;
	if (!pts.length) return '';
	// per capsule, its quad along the outer tangents (null when one circle holds the other):
	// [start side 1, end side 1, end side 2, start side 2]
	const quads = pts.slice(1).map((b, i) => {
		const [ax, ay, ra] = pts[i];
		const [bx, by, rb] = b;
		const len = Math.hypot(bx - ax, by - ay);
		if (len <= Math.abs(ra - rb)) return null;
		const [ux, uy] = [(bx - ax) / len, (by - ay) / len];
		const k = (ra - rb) / len;
		const s = Math.sqrt(1 - k * k);
		// outer tangent directions: k·u ± s·n, n = u turned by 90°
		const [p1x, p1y] = [k * ux - s * uy, k * uy + s * ux];
		const [p2x, p2y] = [k * ux + s * uy, k * uy - s * ux];
		return [
			[ax + ra * p1x, ay + ra * p1y],
			[bx + rb * p1x, by + rb * p1y],
			[bx + rb * p2x, by + rb * p2y],
			[ax + ra * p2x, ay + ra * p2y]
		];
	});
	const near = (p: number[], q: number[]) => Math.hypot(p[0] - q[0], p[1] - q[1]) < 0.01;
	let d = circle(pts[0]);
	quads.forEach((q, i) => {
		if (q) {
			// clockwise on screen, as the circles' arcs (sweep 1)
			const area = q.reduce((sum, [x0, y0], j) => {
				const [x1, y1] = q[(j + 1) % 4];
				return sum + x0 * y1 - x1 * y0;
			}, 0);
			const w = area < 0 ? [...q].reverse() : q;
			d += `M${w.map(([x, y]) => `${f(x)} ${f(y)}`).join('L')}Z`;
		}
		// the circle at the joint, unless both edges of this quad and the next meet there exactly
		const next = quads[i + 1];
		if (!(q && next && near(q[1], next[0]) && near(q[2], next[3]))) d += circle(pts[i + 1]);
	});
	return d;
}

/** Bounding box of circles. */
export function pointsBox(pts: InkPoint[]) {
	let [x0, y0, x1, y1] = [Infinity, Infinity, -Infinity, -Infinity];
	for (const [x, y, r] of pts)
		[x0, y0, x1, y1] = [
			Math.min(x0, x - r),
			Math.min(y0, y - r),
			Math.max(x1, x + r),
			Math.max(y1, y + r)
		];
	return { x: x0, y: y0, w: x1 - x0, h: y1 - y0 };
}

/** Bounding box of a stroke's control points (transform applied): what places it in a tile.
 * For 'cp' strokes, the box of the drawn circles. */
export function strokeBox(s: InkStroke) {
	if (s.ink === 'cp') return pointsBox(inkPoints(s));
	const [a, b, c, d, tx, ty] = s.t ?? [1, 0, 0, 1, 0, 0];
	let [x0, y0, x1, y1] = [Infinity, Infinity, -Infinity, -Infinity];
	for (let i = 0; i + 1 < s.pts.length; i += PT_SIZE) {
		const [px, py, w] = [s.pts[i], s.pts[i + 1], s.pts[i + 2] / 2];
		const [x, y] = [a * px + c * py + tx, b * px + d * py + ty];
		[x0, y0, x1, y1] = [
			Math.min(x0, x - w),
			Math.min(y0, y - w),
			Math.max(x1, x + w),
			Math.max(y1, y + w)
		];
	}
	return { x: x0, y: y0, w: x1 - x0, h: y1 - y0 };
}
