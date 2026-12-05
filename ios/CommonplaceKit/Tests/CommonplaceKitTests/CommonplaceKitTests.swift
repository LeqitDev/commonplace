import Foundation
import Testing

@testable import CommonplaceKit

/// tests/fixtures/ink in the repo (shared with tests/logic.test.ts).
private func fixture(_ name: String) throws -> Data {
	let repo = URL(fileURLWithPath: #filePath)
		.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
		.deletingLastPathComponent().deletingLastPathComponent()
	return try Data(contentsOf: repo.appending(path: "tests/fixtures/ink/\(name)"))
}

@Test func noteFixtureDecodesAndRoundTrips() throws {
	let note = try JSONDecoder().decode(Note.self, from: fixture("note.json"))
	let ink = try #require(note.ink)
	#expect(note.type == "ink")
	#expect(ink.items.count == 5)
	#expect(ink.tiles["0,0"] == "ink-fixture.tile00")
	guard case .pdf(_, let pdf) = ink.items[2].content else { Issue.record("no pdf"); return }
	#expect(pdf.page == 0 && pdf.layout.scale == 0.5)
	let again = try JSONDecoder().decode(InkDoc.self, from: JSONEncoder().encode(ink))
	#expect(again == ink)
}

@Test func tileFixtureBucketsIntoItsCell() throws {
	let tile = try JSONDecoder().decode(InkTile.self, from: fixture("tile-0,0.json"))
	#expect(tile.strokes.count == 5)
	let buckets = Tiles.bucket(tile.strokes)
	#expect(Array(buckets.keys) == ["0,0"])
	#expect(buckets["0,0"]?.strokes.map(\.id) == tile.strokes.map(\.id))
	let moved = tile.strokes.first { $0.t != nil }!
	#expect(Tiles.box(moved).x > 170)
}

@Test func cellKeys() {
	#expect(Tiles.key(0, 0) == "0,0")
	#expect(Tiles.key(1023.9, 1024) == "0,1")
	#expect(Tiles.key(-0.5, -1025) == "-1,-2")
}

@Test func tileIdsFollowTheContent() throws {
	let tile = try JSONDecoder().decode(InkTile.self, from: fixture("tile-0,0.json"))
	let a = Tiles.id(note: "n", data: try Tiles.data(tile))
	#expect(a == Tiles.id(note: "n", data: try Tiles.data(tile)))
	#expect(a.hasPrefix("n.") && a.count == 18)
	var changed = tile
	changed.strokes[0].color = "#000000ff"
	#expect(a != Tiles.id(note: "n", data: try Tiles.data(changed)))
}

@Test func quantizing() {
	let s = InkStroke(
		id: "s", ink: "pen", color: "#000000ff",
		pts: [1.23456, 2.0049, 3.333, 4.5, 0.12345, 1.0001, 0.785398, 1.047197, 0.01666])
	#expect(s.quantized.pts == [1.23, 2, 3.33, 4.5, 0.123, 1, 0.7854, 1.0472, 0.017])
	var r = s
	r.t = [0.978030764, 0.208443766, -0.208443766, 0.978030764, 500123.45678, -0.0004]
	#expect(r.quantized.t == [0.978031, 0.208444, -0.208444, 0.978031, 500123.457, -0.0])
}

private struct PdfCase: Decodable {
	struct Page: Decodable { var w: Double; var h: Double }
	var pages: [Page]
	var layout: PdfLayout
	var rects: [PageRect]
}

@Test func pdfLayoutMatchesTheWeb() throws {
	for c in try JSONDecoder().decode([PdfCase].self, from: fixture("pdf-layout.json")) {
		#expect(c.layout.rects(c.pages.map { ($0.w, $0.h) }) == c.rects, "\(c.layout)")
	}
}

// MARK: ink lab stroke shape

private func line(_ n: Int, force: Float = 0.5) -> [InkSample] {
	(0..<n).map { i in
		InkSample(p: SIMD2(Float(i) * 3, sin(Float(i) / 4) * 20), force: force, t: Double(i) / 240)
	}
}

@Test func finishedStrokeEndsAtTheRawLastSample() {
	var pen = PenSettings()
	pen.streamline = 0.8
	let samples = line(40)
	let open = InkShape.points(samples, settings: pen)
	let done = InkShape.points(samples, settings: pen, final: true)
	#expect(done.last?.p == samples.last?.p)
	#expect(open.last?.p != samples.last?.p)  // smoothing lags behind while writing
}

@Test func tapersGoToNothingAndTheTipStaysRoundWhileWriting() {
	var pen = PenSettings()
	pen.spline = true
	pen.taperStart = 10
	pen.taperEnd = 10
	let samples = line(60)
	let done = InkShape.points(samples, settings: pen, final: true)
	#expect(done.first!.r < 0.01 && done.last!.r < 0.01)
	#expect(done[done.count / 2].r > 0.5)
	let open = InkShape.points(samples, settings: pen)
	#expect(open.first!.r < 0.01 && open.last!.r > 0.5)
}

@Test func predictedSamplesAreTreatedLikeRealOnes() {
	var pen = PenSettings()
	pen.prediction = true
	let samples = line(50)
	let whole = InkShape.points(samples, settings: pen)
	let split = InkShape.points(Array(samples[..<40]), predicted: Array(samples[40...]), settings: pen)
	#expect(whole == split)
	var off = pen
	off.prediction = false
	#expect(InkShape.points(Array(samples[..<40]), predicted: Array(samples[40...]), settings: off)
		== InkShape.points(Array(samples[..<40]), settings: off))
}

@Test func splineStepsStayShort() {
	var pen = PenSettings()
	pen.spline = true
	pen.streamline = 0
	let pts = InkShape.points(line(30), settings: pen, final: true)
	for (a, b) in zip(pts, pts.dropFirst()) {
		let d = ((a.p - b.p) * (a.p - b.p)).sum().squareRoot()
		#expect(d <= InkShape.step(min(a.r, b.r)) * 1.6)
	}
}

@Test func noStreamlineNoSplineGivesTheRawPoints() {
	var pen = PenSettings()
	pen.streamline = 0
	pen.spline = false
	let samples = line(20)
	#expect(InkShape.points(samples, settings: pen, final: true).map(\.p) == samples.map(\.p))
}

@Test func pressureWidensFirmStrokes() {
	var pen = PenSettings()
	pen.pressure = 1
	pen.thinning = 0
	let soft = InkShape.points(line(10, force: 0.1), settings: pen)
	let firm = InkShape.points(line(10, force: 0.9), settings: pen)
	#expect(firm[5].r > soft[5].r * 2)
}

@Test func builderMatchesTheWholeComputation() {
	for spline in [true, false] {
		for taper: Float in [0, 15] {
			var pen = PenSettings.presets[2].pen
			pen.spline = spline
			pen.taperStart = taper
			let samples = line(80)
			var b = InkBuilder(settings: pen)
			for (i, x) in samples.enumerated() {
				b.append(x)
				if i % 7 == 0 {
					let k = i + 1
					let predicted = Array(samples[k..<min(k + 3, samples.count)])
					#expect(b.stable + b.tail(predicted) == InkShape.points(Array(samples[..<k]), predicted: predicted, settings: pen))
				}
			}
			// late forces, replayed
			var changed = samples
			for i in stride(from: 60, to: 80, by: 3) {
				changed[i].force = 0.9
				b.setForce(0.9, at: i)
			}
			#expect(b.samples == changed)
			#expect(b.stable + b.tail() == InkShape.points(changed, settings: pen))
		}
	}
}

// MARK: ink document (lab eraser and lasso)

private func plainPen() -> PenSettings {
	var pen = PenSettings()
	pen.thinning = 0
	pen.spline = false
	pen.streamline = 0.5
	return pen
}

/// A horizontal line of samples 3 pt apart starting at `at`.
private func row(_ n: Int, at: SIMD2<Float>) -> [InkSample] {
	(0..<n).map { i in InkSample(p: at + SIMD2(Float(i) * 3, sin(Float(i) / 3)), force: 0.3 + Float(i % 5) / 10, t: Double(i) / 240) }
}

@Test func affineComposesAndInverts() {
	let p = SIMD2<Float>(3, -2)
	let m = Affine.rotate(0.7, about: SIMD2(10, 5)).then(.scale(2, about: SIMD2(1, 1))).then(.translate(SIMD2(4, 9)))
	let back = m.then(m.inverse).apply(p)
	#expect(abs(back.x - p.x) < 1e-4 && abs(back.y - p.y) < 1e-4)
	#expect(abs(m.scale - 2) < 1e-5)
	let r = Affine.rotate(.pi / 2, about: .zero).apply(SIMD2(1, 0))
	#expect(abs(r.x) < 1e-6 && abs(r.y - 1) < 1e-6)
	#expect(Affine.scale(3, about: SIMD2(1, 1)).apply(SIMD2(2, 1)) == SIMD2(4, 1))
}

@Test func pointInPolygon() {
	let square: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10)]
	#expect(InkGeometry.inside(SIMD2(5, 5), square))
	#expect(!InkGeometry.inside(SIMD2(15, 5), square))
	#expect(!InkGeometry.inside(SIMD2(-1, -1), square))
}

@Test func strokeEraserRemovesOnlyTouchedStrokes() {
	let doc = InkDocument(settings: plainPen())
	let a = doc.add(row(20, at: SIMD2(0, 0)), color: [0, 0, 0, 1])
	let b = doc.add(row(20, at: SIMD2(0, 100)), color: [0, 0, 0, 1])
	doc.beginGesture()
	#expect(doc.eraseStrokes(at: SIMD2(30, 1), radius: 5))
	#expect(!doc.eraseStrokes(at: SIMD2(30, 50), radius: 5))
	doc.endGesture()
	#expect(doc.strokes.map(\.id) == [b])
	#expect(doc.undo())
	#expect(doc.strokes.map(\.id) == [a, b])
}

@Test func preciseEraserCutsAndKeepsTheRestInPlace() {
	let pen = plainPen()
	let doc = InkDocument(settings: pen)
	let samples = row(40, at: SIMD2(0, 0))
	let id = doc.add(samples, color: [0, 0, 0, 1])
	let before = doc.shape(id)
	#expect(doc.eraseCut(at: SIMD2(60, 0), radius: 4))
	#expect(doc.strokes.count == 2)
	// the pieces keep the original's points (but next to the cut, where a piece's end is placed
	// on the smoothed line) and nothing of them is left under the eraser
	let first = doc.shape(doc.strokes[0].id), second = doc.shape(doc.strokes[1].id)
	for p in first.dropLast(2) { #expect(before.contains(p)) }
	for p in second.dropLast() { #expect(before.contains(p)) }  // its own end is the stroke's raw end
	#expect(second.last == before.last)
	#expect(!(first + second).contains { abs($0.p.x - 60) < 4 })
	// a cut at the very end only shortens
	let doc2 = InkDocument(settings: pen)
	doc2.add(samples, color: [0, 0, 0, 1])
	doc2.eraseCut(at: samples.last!.p, radius: 2)
	#expect(doc2.strokes.count == 1 && doc2.strokes[0].samples.count < samples.count)
}

@Test func lassoSelectsByMajorityOfPoints() {
	let doc = InkDocument(settings: plainPen())
	let inside = doc.add(row(10, at: SIMD2(10, 10)), color: [0, 0, 0, 1])
	let half = doc.add(row(40, at: SIMD2(10, 30)), color: [0, 0, 0, 1])  // 10…127: mostly outside a 0…40 lasso
	_ = doc.add(row(10, at: SIMD2(200, 200)), color: [0, 0, 0, 1])
	let lasso: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(40, 0), SIMD2(40, 50), SIMD2(0, 50)]
	let sel = doc.select(lasso: lasso)
	#expect(sel.contains(inside) && !sel.contains(half) && sel.count == 1)
}

@Test func transformDuplicateRecolourMakeNewStrokes() {
	let doc = InkDocument(settings: plainPen())
	let id = doc.add(row(10, at: SIMD2(0, 0)), color: [0, 0, 0, 1])
	let base = doc.shape(id)
	let moved = doc.transform([id], by: .scale(2, about: .zero))
	#expect(moved.count == 1 && moved[0] != id)
	let pts = doc.shape(moved[0])
	#expect(pts.count == base.count)
	#expect(abs(pts[3].p.x - base[3].p.x * 2) < 1e-4 && abs(pts[3].r - base[3].r * 2) < 1e-4)
	let copies = doc.duplicate(moved, offset: SIMD2(5, 5))
	#expect(doc.strokes.count == 2 && doc.strokes.last?.id == copies[0])
	let blue = doc.recolor(copies, [0, 0, 1, 1])
	#expect(doc.strokes.last?.color == [0, 0, 1, 1] && doc.strokes.last?.id == blue[0])
	// recomputed from samples matches the mapped cache
	let fresh = InkDocument(settings: plainPen())
	let f = fresh.add(doc.strokes[1].samples, color: [0, 0, 1, 1], t: doc.strokes[1].t)
	let a = fresh.shape(f), b = doc.shape(blue[0])
	#expect(a.count == b.count && zip(a, b).allSatisfy { abs($0.p.x - $1.p.x) < 1e-3 && abs($0.r - $1.r) < 1e-4 })
}

@Test func gesturesAreOneUndoStepAndRedoRestores() {
	let doc = InkDocument(settings: plainPen())
	doc.add(row(10, at: SIMD2(0, 0)), color: [0, 0, 0, 1])
	doc.add(row(10, at: SIMD2(0, 20)), color: [0, 0, 0, 1])
	let after2 = doc.strokes
	doc.beginGesture()
	doc.endGesture()
	doc.beginGesture()
	doc.eraseStrokes(at: SIMD2(10, 0), radius: 3)
	doc.eraseStrokes(at: SIMD2(10, 20), radius: 3)
	doc.endGesture()
	#expect(doc.strokes.isEmpty)
	#expect(doc.undo())
	#expect(doc.strokes == after2)
	#expect(doc.redo())
	#expect(doc.strokes.isEmpty)
	#expect(doc.undo() && doc.undo() && doc.strokes.count == 1)
}

// MARK: own-engine strokes in the format (shared with tests/logic.test.ts)

/// Strokes with different pens, one transformed and coloured, as the fixture tile holds them.
private func fixtureDoc() -> (InkDocument, [PenSettings]) {
	var pens: [PenSettings] = [PenSettings()]
	var b = PenSettings.presets[2].pen  // fountain: spline, tapers, pressure
	b.prediction = false
	pens.append(b)
	var c = PenSettings.presets[4].pen  // brush: strong thinning and curve
	c.prediction = false
	pens.append(c)
	let doc = InkDocument()
	var list: [(samples: [InkSample], t: Affine, color: [Float], pen: InkPen?, z: Int?, on: String?)] = []
	for k in 0..<3 {
		let n = 90 + k * 30
		let samples = (0..<n).map { i -> InkSample in
			let u = Float(i) / Float(n - 1)
			let a = u * Float(3 + k) * .pi
			// uneven pace, as a hand: slow at the ends
			let t = Double(i) / 240 + Double(sin(u * .pi)) * 0.05
			return InkSample(
				p: SIMD2(20 + u * 300 + sin(a) * 14, 40 + Float(k) * 90 + cos(a * 1.3) * 18), force: 0.15 + 0.7 * sin(u * .pi) * u,
				t: t)
		}
		let t: Affine = k == 2 ? Affine.rotate(0.3, about: SIMD2(150, 220)).then(.scale(1.5, about: .zero)) : .identity
		list.append((InkCoding.quantized(samples), t, k == 1 ? [0.1, 0.25, 0.75, 1] : [0.08, 0.08, 0.1, 1], InkPen(pens[k]), nil, nil))
	}
	doc.load(list)
	return (doc, pens)
}

private func fixtureURL(_ name: String) -> URL {
	URL(fileURLWithPath: #filePath)
		.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
		.deletingLastPathComponent().deletingLastPathComponent()
		.appending(path: "tests/fixtures/ink/\(name)")
}

/// The stored tile and the circles each stroke must give (Swift's `InkShape.points` with `t`).
/// `UPDATE_INK_FIXTURES=1 ./test.sh` writes them; otherwise they are checked.
@Test func ownStrokesMatchTheSharedFixture() throws {
	let (doc, pens) = fixtureDoc()
	let stored = doc.strokes.map { InkCoding.encode($0) }
	let tile = InkTile(strokes: stored)
	let expected: [[[Double]]] = stored.map { s in
		let d = InkCoding.decode(s)!
		let k = d.t.scale
		return InkShape.points(d.samples, settings: d.pen, final: true).map { p in
			let q = d.t.apply(p.p)
			return [Double(q.x), Double(q.y), Double(p.r * k)].map { ($0 * 1e4).rounded() / 1e4 }
		}
	}
	if ProcessInfo.processInfo.environment["UPDATE_INK_FIXTURES"] != nil {
		try Tiles.data(tile).write(to: fixtureURL("cp-tile.json"))
		let e = JSONEncoder()
		e.outputFormatting = [.sortedKeys]
		try e.encode(expected).write(to: fixtureURL("cp-points.json"))
	}
	let saved = try JSONDecoder().decode(InkTile.self, from: Data(contentsOf: fixtureURL("cp-tile.json")))
	#expect(saved == tile)
	let points = try JSONDecoder().decode([[[Double]]].self, from: Data(contentsOf: fixtureURL("cp-points.json")))
	#expect(points == expected)
}

@Test func ownStrokesRoundTrip() {
	let (doc, pens) = fixtureDoc()
	for (st, pen) in zip(doc.strokes, pens) {
		let s = InkCoding.encode(st)
		let d = InkCoding.decode(s)!
		#expect(d.samples == st.samples)  // quantized samples survive exactly
		#expect(d.color.enumerated().allSatisfy { abs($1 - st.color[$0]) < 0.003 })
		#expect(d.pen.width == pen.width && d.pen.spline == pen.spline && d.pen.taperEnd == pen.taperEnd)
		#expect(abs(d.t.a - st.t.a) < 1e-5 && abs(d.t.tx - st.t.tx) < 1e-3)
		// same stroke, same id; another colour, another id
		#expect(InkCoding.encode(st).id == s.id)
		var other = st
		other.color = [1, 0, 0, 1]
		#expect(InkCoding.encode(other).id != s.id)
		// the tile box covers the drawn shape
		let b = Tiles.box(s)
		for p in doc.shape(st.id) {
			#expect(Double(p.p.x) >= b.x && Double(p.p.x) <= b.x + b.w)
		}
	}
	#expect(InkCoding.hex([1, 0.5, 0, 1]) == "#ff8000ff")
	#expect(InkCoding.color("#ff8000ff") == [1, Float(128) / 255, 0, 1])
}

@Test func partialInkDocDecodes() throws {
	let doc = try JSONDecoder().decode(InkDoc.self, from: Data(#"{"tiles":{"0,0":"a.b"}}"#.utf8))
	#expect(doc.v == 1 && doc.items.isEmpty && doc.tiles == ["0,0": "a.b"])
}

@Test func drawingOrderSurvivesEditsAndSaving() {
	let doc = InkDocument(settings: plainPen())
	let a = doc.add(row(10, at: SIMD2(0, 0)), color: [0, 0, 0, 1])
	let b = doc.add(row(10, at: SIMD2(0, 20)), color: [1, 0, 0, 1])
	let za = doc.strokes[0].z, zb = doc.strokes[1].z
	#expect(za < zb)
	let moved = doc.transform([a], by: .translate(SIMD2(5, 5)))
	#expect(doc.strokes[0].id == moved[0] && doc.strokes[0].z == za)  // keeps its place
	let copy = doc.duplicate([b], offset: SIMD2(1, 1))
	#expect(doc.strokes.last?.id == copy[0] && doc.strokes.last!.z > zb)
	doc.eraseCut(at: SIMD2(13.5, 5), radius: 2)  // cuts the moved one in two
	#expect(doc.strokes.filter { $0.z == za }.count == 2)
	// saved and opened shuffled: the order comes back
	let stored = doc.strokes.map { InkCoding.encode($0) }
	#expect(stored.map(\.z) == doc.strokes.map(\.z))
	let back = InkDocument(settings: plainPen())
	back.load(stored.reversed().map { s in
		let d = InkCoding.decode(s)!
		return (d.samples, d.t, d.color, InkPen(d.pen), d.z, d.on)
	})
	#expect(back.strokes.map(\.z) == doc.strokes.map(\.z))
	#expect(back.strokes.map(\.color) == doc.strokes.map(\.color))
	// new strokes go on top of what was loaded
	back.add(row(3, at: .zero), color: [0, 0, 0, 1])
	#expect(back.strokes.last!.z > doc.strokes.map(\.z).max()!)
}

@Test func gridLayoutAndPageExtrasRoundTrip() throws {
	var layout = PdfLayout.grid(cols: 2)
	layout.beside = false
	let item = InkItem(id: "p1", x: 0, y: 0, w: 100, h: 140, content: .pdf(fileId: "f", pdf: PdfPlacement(
		gid: "g", page: 3, w: 100, h: 140, layout: layout, slot: 0, alone: true, space: 80)))
	let back = try JSONDecoder().decode(InkItem.self, from: JSONEncoder().encode(item))
	#expect(back == item)
	guard case .pdf(_, let p) = back.content else { Issue.record("no pdf"); return }
	#expect(p.order == 0 && p.layout.besideOn == false && p.layout.cols == 2)
}

@Test func oldColumnLayoutStillReads() throws {
	let json = #"{"id":"a","x":5,"y":6,"w":50,"h":70,"kind":"pdf","fileId":"f","pdf":{"gid":"g","page":2,"w":100,"h":140,"layout":{"layout":"column","coverAlone":true,"gap":24,"scale":0.5}}}"#
	let item = try JSONDecoder().decode(InkItem.self, from: Data(json.utf8))
	guard case .pdf(_, let p) = item.content else { Issue.record("no pdf"); return }
	#expect(p.layout.layout == .column && p.slot == nil && p.order == 2 && p.layout.besideOn)
	#expect(item.x == 5 && item.y == 6)
	// optional fields that are nil are not written
	let out = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
	#expect(!out.contains("slot") && !out.contains("beside") && !out.contains("cols"))
}

@Test func gridLayoutWithoutCoverAloneReads() throws {
	// src/lib/ink.ts declares `coverAlone` optional for grid and free layouts
	let json = #"{"layout":"grid","cols":3,"gap":12,"scale":1}"#
	let layout = try JSONDecoder().decode(PdfLayout.self, from: Data(json.utf8))
	#expect(layout.layout == .grid && layout.cols == 3 && layout.coverAlone == false && layout.gap == 12)
	#expect(try JSONDecoder().decode(PdfLayout.self, from: JSONEncoder().encode(layout)) == layout)
}

@Test func strokeOwnerRoundTripsAndChangesTheId() {
	let st = DocStroke(id: 1, samples: row(5, at: .zero), t: .identity, color: [0, 0, 0, 1], pen: InkPen(plainPen()), z: 3, on: "p1")
	let a = InkCoding.encode(st)
	var free = st
	free.on = nil
	#expect(a.on == "p1" && InkCoding.decode(a)?.on == "p1")
	#expect(InkCoding.encode(free).id != a.id)
}

private func pages(_ n: Int, w: Double = 100, h: Double = 140) -> [GridPage] {
	(0..<n).map { _ in GridPage(w: w, h: h, alone: false, space: 0) }
}

@Test func oneColumnGridStacksPagesWithGutterAndSpace() {
	var ps = pages(3)
	ps[0].space = 50
	let r = PdfLayout.grid().gridRects(ps)
	let want: [Double] = [0, 214, 378]
	#expect(r.map(\.y) == want)
	#expect(r.allSatisfy { $0.x == 0 && $0.width == 100 })
}

@Test func ownRowBreaksTheFillAndNeighboursMoveOn() {
	var ps = pages(5)
	ps[2].alone = true  // the user's "C": page 3 alone, the rest one place on
	let r = PdfLayout.grid(cols: 2).gridRects(ps)
	#expect(r.map(\.x) == [0, 124, 0, 0, 124])
	#expect(r.map(\.y) == [0, 0, 164, 328, 328])
}

@Test func columnsCentreNarrowPagesAndScaleApplies() {
	var l = PdfLayout.grid(cols: 2)
	l.scale = 0.5
	let r = l.gridRects([GridPage(w: 200, h: 100, alone: false, space: 0), GridPage(w: 100, h: 100, alone: false, space: 20)])
	#expect(r[0] == PageRect(x: 0, y: 0, width: 100, height: 50))
	#expect(r[1] == PageRect(x: 137, y: 0, width: 50, height: 50))
	let c = l.gridCells([GridPage(w: 200, h: 100, alone: false, space: 0), GridPage(w: 100, h: 100, alone: false, space: 20)])
	#expect(c[1].cell.height == 72)  // page + gutter + space, all scaled
}

@Test func rowsGridIsTheTranspose() {
	var l = PdfLayout.grid()
	l.cols = nil
	l.rows = 1
	let r = l.gridRects(pages(3))
	#expect(r.map(\.x) == [0, 124, 248] && r.allSatisfy { $0.y == 0 })
}

@Test func aloneCellSpansTheGridAndLastRowKeepsItsSpace() {
	var ps = pages(3)
	ps[0].alone = true
	ps[2].space = 30
	let c = PdfLayout.grid(cols: 2).gridCells(ps)
	#expect(c.map(\.line) == [0, 1, 1])
	#expect(c[0].cell == PageRect(x: 0, y: 0, width: 224, height: 164))
	// the last row keeps its gutter and its own extra space (the larger one of the row)
	#expect(c[2].cell == PageRect(x: 124, y: 164, width: 100, height: 194))
	#expect(c[1].band == PageRect(x: 0, y: 164, width: 224, height: 194))
}

@Test func cellsOfOldLayoutsContainTheirRects() {
	let ps = pages(5)
	for kind in [PdfLayout.Kind.column, .row, .spread] {
		var l = PdfLayout.default
		l.layout = kind
		let r = l.gridRects(ps)
		let c = l.gridCells(ps)
		for i in ps.indices {
			let (a, b) = (c[i].cell, r[i])
			#expect(a.x <= b.x && a.y <= b.y && a.x + a.width >= b.x + b.width && a.y + a.height >= b.y + b.height)
		}
	}
}

/// Three 100×140 pages of a PDF as a grid at (0, 0), placed by hand from `gridRects`.
private func gridItems(cols: Int = 1, count: Int = 3, space0: Double = 0, beside: Bool = true) -> [InkItem] {
	var layout = PdfLayout.grid(cols: cols)
	layout.beside = beside
	var ps = pages(count)
	ps[0].space = space0
	return layout.gridRects(ps).enumerated().map { i, r in
		let pdf = PdfPlacement(gid: "g", page: i, w: 100, h: 140, layout: layout, slot: i, space: i == 0 && space0 > 0 ? space0 : nil)
		return InkItem(id: "p\(i)", x: r.x, y: r.y, w: r.width, h: r.height, content: .pdf(fileId: "f", pdf: pdf))
	}
}

private func gridDoc(space0: Double = 0) -> InkDocument {
	let doc = InkDocument(settings: plainPen())
	doc.load([], items: gridItems(space0: space0))
	return doc
}

extension InkDocument {
	/// Stand-in for `setLayout`: the same pages with `beside` switched, the strokes kept.
	fileprivate func setBeside(_ on: Bool) {
		let list = strokes.map { (samples: $0.samples, t: $0.t, color: $0.color, pen: Optional($0.pen), z: Optional($0.z), on: $0.on) }
		load(
			list,
			items: items.map { item in
				var item = item
				if case .pdf(let f, var p) = item.content {
					p.layout.beside = on
					item.content = .pdf(fileId: f, pdf: p)
				}
				return item
			})
	}
}

@Test func strokeAcrossThePageEdgeGoesWhereMostOfItIs() {
	let doc = gridDoc()  // pages p0 p1 p2 at y 0, 164, 328
	let mostlyOn = doc.add(row(10, at: SIMD2(80, 50)), color: [0, 0, 0, 1])  // x 80…107: 7 of 10 on p0
	let mostlyOff = doc.add(row(10, at: SIMD2(95, 50)), color: [0, 0, 0, 1])  // 2 of 10 on p0: beside → p0's band
	#expect(doc.strokes.first { $0.id == mostlyOn }?.on == "p0")
	#expect(doc.strokes.first { $0.id == mostlyOff }?.on == "p0")
	doc.setBeside(false)
	let loose = doc.add(row(10, at: SIMD2(95, 50)), color: [0, 0, 0, 1])
	#expect(doc.strokes.first { $0.id == loose }?.on == nil)
}

@Test func inkInTheGutterAndSpaceBelongsToThePageAbove() {
	let doc = gridDoc(space0: 60)  // p0's extra space: y 140…224
	let id = doc.add(row(10, at: SIMD2(10, 190)), color: [0, 0, 0, 1])
	#expect(doc.strokes.first { $0.id == id }?.on == "p0")
}

@Test func undoRestoresItemsWithStrokes() {
	let doc = gridDoc()
	let before = doc.items
	doc.add(row(5, at: SIMD2(10, 10)), color: [0, 0, 0, 1])
	doc.undo()
	#expect(doc.items == before && doc.strokes.isEmpty)
}

@Test func besideGoesToTheRowsFirstAndLastPageAndItemsOnTopWin() {
	let doc = InkDocument(settings: plainPen())
	let image = InkItem(id: "img", x: 300, y: 0, w: 60, h: 60, content: .image(fileId: "i"))
	doc.load([], items: gridItems(cols: 2) + [image])  // rows: p0 p1 at y 0, p2 at y 164
	#expect(doc.owner(of: [SIMD2(-500, 50)]) == "p0")
	#expect(doc.owner(of: [SIMD2(900, 50)]) == "p1")
	#expect(doc.owner(of: [SIMD2(900, 200)]) == "p2")  // alone in its row: first and last
	#expect(doc.owner(of: [SIMD2(310, 10)]) == "img")  // on the image, not in p1's band
	#expect(doc.owner(of: [SIMD2(310, 10)], except: ["img"]) == "p1")
	#expect(doc.owner(of: [SIMD2(-500, 50)], except: ["p0"]) == nil)
	#expect(doc.pages("g").map(\.id) == ["p0", "p1", "p2"])
	#expect(doc.rect(image) == InkBox(lo: SIMD2(300, 0), hi: SIMD2(360, 60)))
	// copies, moves, recolours and cut pieces
	let id = doc.add(row(10, at: SIMD2(10, 50)), color: [0, 0, 0, 1])
	let copy = doc.duplicate([id], offset: SIMD2(0, 200))[0]
	#expect(doc.strokes.first { $0.id == copy }?.on == "p2")
	let moved = doc.transform([id], by: .translate(SIMD2(124, 0)))[0]
	#expect(doc.strokes.first { $0.id == moved }?.on == "p1")
	let red = doc.recolor([moved], [1, 0, 0, 1])[0]
	#expect(doc.strokes.first { $0.id == red }?.on == "p1")
	doc.eraseCut(at: SIMD2(148, 50), radius: 2)
	#expect(doc.strokes.filter { $0.color == [1, 0, 0, 1] }.map(\.on) == ["p1", "p1"])
}

// MARK: item operations

fileprivate extension InkItem {
	/// The placement's layout, for a PDF page.
	var pdfLayout: PdfLayout? {
		if case .pdf(_, let p) = content { return p.layout }
		return nil
	}
}

@Test func reorderCarriesTheInkOfEveryPageThatMoved() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	let note = doc.add(row(5, at: SIMD2(10, 180)), color: [0, 0, 0, 1])  // on page 1 (y 164…304)
	let noteTop = doc.box(note).lo.y
	let other = doc.add(row(5, at: SIMD2(500, 500)), color: [0, 0, 0, 1])  // loose (below the grid)
	doc.reorder("\(gid).1", toSlot: 0)
	#expect(doc.pages(gid).map(\.id) == ["\(gid).1", "\(gid).0", "\(gid).2"])
	let moved = doc.strokes.first { $0.on == "\(gid).1" }!
	#expect(abs(doc.box(moved.id).lo.y - (noteTop - 164)) < 0.01)
	#expect(doc.index(of: other) != nil)  // untouched: same id
}

@Test func notesBesideFollowAReorderOnlyWithBesideOn() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	let img = doc.placeImage(fileId: "img", w: 50, h: 50, at: SIMD2(400, 170))
	doc.add(row(5, at: SIMD2(300, 200)), color: [0, 0, 0, 1])  // beside page 1
	doc.add(row(5, at: SIMD2(405, 180)), color: [0, 0, 0, 1])  // on the image, level with page 1
	#expect(doc.strokes.map(\.on) == ["\(gid).1", img])
	var l = doc.pages(gid)[0].pdfLayout!  // test helper: the placement's layout
	l.beside = false
	doc.setLayout(gid, l)
	#expect(doc.strokes[0].on == nil)  // re-decided: no longer the page's
	doc.reorder("\(gid).1", toSlot: 0)
	#expect(doc.box(doc.strokes[0].id).lo.y > 190)  // stayed put
}

@Test func undoRestoresPagesAndTheirInk() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	doc.add(row(5, at: SIMD2(10, 180)), color: [0, 0, 0, 1])
	let (items, strokes) = (doc.items, doc.strokes)
	var l = PdfLayout.grid(cols: 2)
	doc.setLayout(gid, l)
	l.gap = 80
	doc.setLayout(gid, l)
	doc.undo(); doc.undo()
	#expect(doc.items == items && doc.strokes.map(\.samples) == strokes.map(\.samples) && doc.strokes.map(\.t) == strokes.map(\.t))
}

@Test func movingAGridPageMovesTheWholePdfAndFreePagesAlone() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	_ = doc.transform([], items: ["\(gid).0"], by: .translate(SIMD2(50, 0)))
	#expect(doc.pages(gid).map(\.x) == [50, 50])
	var free = doc.pages(gid)[0].pdfLayout!
	free.layout = .free
	doc.setLayout(gid, free)
	_ = doc.transform([], items: ["\(gid).1"], by: .scale(2, about: SIMD2(50, 164)))
	#expect(doc.pages(gid)[1].w == 200 && doc.pages(gid)[0].w == 100)
}

@Test func deletingAPageDeletesItsInkAndClosesTheGrid() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	doc.add(row(5, at: SIMD2(10, 20)), color: [0, 0, 0, 1])
	doc.delete([], items: ["\(gid).0"])
	#expect(doc.strokes.isEmpty && doc.pages(gid).map(\.y) == [0, 164])
}

@Test func inkInAGridsGutterIsNotTakenByTheNextGridsBand() {
	let doc = InkDocument(settings: plainPen())
	let a = doc.placePdf(fileId: "a", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	let b = doc.placePdf(fileId: "b", pages: Array(repeating: (100, 140), count: 2), at: SIMD2(300, 0))
	doc.add(row(5, at: SIMD2(10, 150)), color: [0, 0, 0, 1])  // a's gutter, level with b's first row
	doc.add(row(5, at: SIMD2(200, 150)), color: [0, 0, 0, 1])  // between the grids: b's band (placed last)
	#expect(doc.strokes.map(\.on) == ["\(a).0", "\(b).0"])
}

@Test func placingPutsTheGroupAtTheOriginOnTop() {
	let doc = InkDocument(settings: plainPen())
	let img = doc.placeImage(fileId: "i", w: 50, h: 40, at: SIMD2(5, 6))
	let gid = doc.placePdf(fileId: "f", pages: [(100, 140), (80, 140)], at: SIMD2(10, 20))
	#expect(doc.items.map(\.id) == [img, "\(gid).0", "\(gid).1"])
	#expect(doc.rect(doc.items[0]) == InkBox(lo: SIMD2(5, 6), hi: SIMD2(55, 46)))
	#expect(doc.pages(gid).map(\.x) == [10, 20] && doc.pages(gid).map(\.y) == [20, 184])
	#expect(doc.pages(gid)[0].pdfLayout == .grid())
	#expect(doc.item(at: SIMD2(20, 30)) == "\(gid).0")  // the topmost
	#expect(doc.item(at: SIMD2(200, 30)) == nil)
	doc.undo()
	#expect(doc.items.map(\.id) == [img] && doc.item(at: SIMD2(20, 30)) == img)
}

@Test func ownRowScaleAndTheSlotForADroppedPage() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	doc.setLayout(gid, .grid(cols: 2))  // p0 p1 / p2
	#expect(doc.pages(gid).map(\.y) == [0, 0, 164] && doc.pages(gid).map(\.x) == [0, 124, 0])
	doc.setAlone("\(gid).1", true)  // p0 / p1 / p2
	#expect(doc.pages(gid).map(\.y) == [0, 164, 328])
	#expect(doc.slot(for: "\(gid).0", at: SIMD2(200, 250)) == 1)  // p1's cell spans the grid
	#expect(doc.slot(for: "\(gid).0", at: SIMD2(40, 400)) == 2)
	let note = doc.add(row(5, at: SIMD2(10, 340)), color: [0, 0, 0, 1])  // on p2
	let x0 = doc.box(note).lo.x
	_ = doc.transform([], items: ["\(gid).2"], by: .scale(2, about: .zero))  // the whole grid
	#expect(doc.pages(gid).map(\.y) == [0, 328, 656] && doc.pages(gid)[0].pdfLayout?.scale == 2)
	#expect(abs(doc.box(doc.strokes[0].id).lo.x - 2 * x0) < 0.01)
}

@Test func lassoSelectsItemsWithHalfTheirArea() {
	let doc = InkDocument(settings: plainPen())
	let a = doc.placeImage(fileId: "a", w: 100, h: 100, at: .zero)
	let b = doc.placeImage(fileId: "b", w: 100, h: 100, at: SIMD2(200, 0))
	func lasso(to x: Float) -> [SIMD2<Float>] { [SIMD2(-10, -10), SIMD2(x, -10), SIMD2(x, 110), SIMD2(-10, 110)] }
	#expect(doc.selectItems(lasso: lasso(to: 240)) == [a])  // b: 3 of 8 columns
	#expect(doc.selectItems(lasso: lasso(to: 260)) == [a, b])  // b: 5 of 8
}

@Test func movingAnImageMovesItsInkOnceAndLooseInkIsReowned() {
	let doc = InkDocument(settings: plainPen())
	let b = doc.placeImage(fileId: "b", w: 100, h: 100, at: SIMD2(0, 200))
	let a = doc.placeImage(fileId: "a", w: 100, h: 100, at: SIMD2(300, 0))
	let on = doc.add(row(5, at: SIMD2(310, 10)), color: [0, 0, 0, 1])
	let loose = doc.add(row(5, at: SIMD2(10, 50)), color: [0, 0, 0, 1])
	#expect(doc.strokes.map(\.on) == [a, nil])
	let y0 = doc.box(on).lo.y
	let ids = doc.transform([on, loose], items: [a], by: .translate(SIMD2(0, 200)))
	#expect(ids.count == 2 && doc.strokes.map(\.on) == [a, b])
	#expect(abs(doc.box(ids[0]).lo.y - (y0 + 200)) < 0.01)  // moved once
	#expect(doc.rect(doc.items[1]).lo == SIMD2(300, 200))
	doc.delete([], items: [a])
	#expect(doc.items.map(\.id) == [b] && doc.strokes.map(\.on) == [b])
	doc.undo()
	#expect(doc.items.map(\.id) == [b, a] && doc.strokes.count == 2)
}

@Test func leavingAndEnteringFreeDecidesTheInksPageAgain() {
	// grid (beside off) → free (beside on) → grid (beside on) adopts ink written beside a page
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	var l = doc.pages(gid)[0].pdfLayout!
	l.beside = false
	doc.setLayout(gid, l)
	doc.add(row(5, at: SIMD2(300, 200)), color: [0, 0, 0, 1])  // beside page 1
	#expect(doc.strokes[0].on == nil)
	var free = l
	free.layout = .free
	free.beside = nil
	doc.setLayout(gid, free)
	var grid = free
	grid.layout = .grid
	doc.setLayout(gid, grid)
	#expect(doc.strokes[0].on == "\(gid).1")
	// grid (beside on) → free releases ink that only lay in a band and keeps ink on a page
	let g = InkDocument(settings: plainPen())
	let gid2 = g.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	g.add(row(5, at: SIMD2(300, 200)), color: [0, 0, 0, 1])
	g.add(row(5, at: SIMD2(10, 20)), color: [0, 0, 0, 1])
	#expect(g.strokes.map(\.on) == ["\(gid2).1", "\(gid2).0"])
	var f2 = g.pages(gid2)[0].pdfLayout!
	f2.layout = .free
	g.setLayout(gid2, f2)
	#expect(g.strokes.map(\.on) == [nil, "\(gid2).0"])
}

// MARK: insert space

@Test func insertSpaceMovesEverythingBelowAcrossTheWholeWidth() {
	let doc = InkDocument(settings: plainPen())
	let above = doc.add(row(5, at: SIMD2(-5000, 10)), color: [0, 0, 0, 1])
	let below = doc.add(row(5, at: SIMD2(9000, 300)), color: [0, 0, 0, 1])
	#expect(doc.insertSpace(at: SIMD2(0, 100), by: 50, .down) == 50)
	#expect(doc.index(of: above) != nil)
	#expect(abs(doc.box(doc.strokes[1].id).lo.y - (300 - 1 + 50)) < 2 && doc.strokes[1].id != below)
}

@Test func insertSpaceInsideAGridBecomesThatPagesSpace() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	doc.insertSpace(at: SIMD2(10, 150), by: 80, .down)  // in the gutter after page 0
	#expect(doc.pages(gid).map(\.y) == [0, 164 + 80, 328 + 80] as [Double])
	if case .pdf(_, let p) = doc.pages(gid)[0].content { #expect(p.space == 80) }
}

@Test func pullingUpStopsAtContentAndAtZeroSpace() {
	let doc = InkDocument(settings: plainPen())
	doc.add(row(5, at: SIMD2(0, 200)), color: [0, 0, 0, 1])
	#expect(doc.insertSpace(at: SIMD2(0, 100), by: -500, .down) > -100)  // stops at the stroke (top ≈ 199)
	let g = InkDocument(settings: plainPen())
	let gid = g.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	g.insertSpace(at: SIMD2(10, 150), by: 30, .down)
	#expect(g.insertSpace(at: SIMD2(10, 150), by: -100, .down) == -30)
	if case .pdf(_, let p) = g.pages(gid)[0].content { #expect((p.space ?? 0) == 0) }
}

@Test func rowsGridIsOneBlockForDownwardSpace() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	var l = PdfLayout.grid(); l.cols = nil; l.rows = 1
	doc.setLayout(gid, l)
	doc.insertSpace(at: SIMD2(10, 50), by: 40, .down)
	#expect(doc.pages(gid).map(\.y) == [0, 0])
}

@Test func insertSpaceMovesItemsAndWholeGridsWithTheirInkInOneStep() {
	let doc = InkDocument(settings: plainPen())
	let img = doc.placeImage(fileId: "i", w: 50, h: 50, at: SIMD2(0, 200))
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: SIMD2(300, 300))
	let onImg = doc.add(row(5, at: SIMD2(10, 210)), color: [0, 0, 0, 1])
	let onPage = doc.add(row(5, at: SIMD2(310, 320)), color: [0, 0, 0, 1])
	let crossing = doc.add((0..<10).map { InkSample(p: SIMD2(600, 140 + Float($0) * 3), force: 0.5, t: Double($0) / 240) }, color: [0, 0, 0, 1])
	#expect(doc.strokes.map(\.on) == [img, "\(gid).0", nil])
	let tops = [doc.box(onImg).lo.y, doc.box(onPage).lo.y]
	let (items, strokes) = (doc.items, doc.strokes)
	#expect(doc.insertSpace(at: SIMD2(0, 150), by: 40, .down) == 40)
	#expect(doc.rect(doc.items[0]).lo == SIMD2(0, 240) && doc.pages(gid).map(\.y) == [340, 504])
	#expect(abs(doc.box(doc.strokes[0].id).lo.y - (tops[0] + 40)) < 0.01)  // once, with the image
	#expect(abs(doc.box(doc.strokes[1].id).lo.y - (tops[1] + 40)) < 0.01)
	#expect(doc.strokes[2].id == crossing)  // crosses the line: stays
	doc.undo()
	#expect(doc.items == items && doc.strokes == strokes)
}

@Test func insertSpaceToTheRightIsTheTranspose() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 2), at: .zero)
	doc.insertSpace(at: SIMD2(50, 0), by: 30, .right)  // through a columns grid across its flow: one block
	#expect(doc.pages(gid).map(\.x) == [0, 0])
	doc.insertSpace(at: SIMD2(-10, 0), by: 30, .right)  // left of it: it moves
	#expect(doc.pages(gid).map(\.x) == [30, 30])
	var l = PdfLayout.grid(); l.cols = nil; l.rows = 1
	doc.setLayout(gid, l)  // pages at x 30, 154
	doc.insertSpace(at: SIMD2(150, 10), by: 20, .right)  // in the gutter after page 0
	#expect(doc.pages(gid).map(\.x) == [30, 174])
}

@Test func insertSpaceInAMultiColumnRowGoesToThePageInTheColumn() {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	doc.setLayout(gid, .grid(cols: 2))  // p0 p1 / p2
	func spaces() -> [Double?] {
		doc.pages(gid).map { if case .pdf(_, let p) = $0.content { return p.space } else { return nil } }
	}
	doc.insertSpace(at: SIMD2(200, 150), by: 10, .down)  // column 1: p1
	#expect(spaces() == [nil, 10, nil])
	doc.insertSpace(at: SIMD2(900, 150), by: 10, .down)  // beyond the grid: the row's first page, the room exactly 10
	#expect(spaces() == [20, 10, nil] && doc.pages(gid).map(\.y) == [0, 0, 184])
	#expect(doc.insertSpace(at: SIMD2(10, 150), by: -15, .down) == -15)  // each page of the row loses 15
	#expect(spaces() == [5, nil, nil] && doc.pages(gid).map(\.y) == [0, 0, 169])
}

@Test func insertSpaceInAnOldColumnPdfMakesItAOneColumnGrid() {
	let doc = InkDocument(settings: plainPen())
	let column = PdfLayout(layout: .column, coverAlone: true, gap: 24, scale: 1)
	let pages = (0..<3).map { i in
		InkItem(
			id: "p\(i)", x: 0, y: Double(i) * 164, w: 100, h: 140,
			content: .pdf(fileId: "f", pdf: PdfPlacement(gid: "g", page: i, w: 100, h: 140, layout: column)))
	}
	doc.load([], items: pages)
	let note = doc.add(row(5, at: SIMD2(10, 200)), color: [0, 0, 0, 1])  // on p1
	#expect(doc.strokes[0].on == "p1")
	let top = doc.box(note).lo.y
	let items = doc.items
	#expect(doc.insertSpace(at: SIMD2(10, 150), by: 40, .down) == 40)  // the gutter after p0
	#expect(doc.pages("g").map(\.y) == [0, 204, 368] && doc.pages("g")[0].pdfLayout == .grid(cols: 1))
	if case .pdf(_, let p) = doc.pages("g")[0].content { #expect(p.space == 40) }
	#expect(abs(doc.box(doc.strokes[0].id).lo.y - (top + 40)) < 0.01)
	doc.undo()
	#expect(doc.items == items)
}

// MARK: tap select, copy and paste

@Test func tapPicksTheTopmostStroke() {
	let doc = InkDocument(settings: plainPen())
	let below = doc.add(row(5, at: SIMD2(0, 0)), color: [0, 0, 0, 1])
	let above = doc.add(row(5, at: SIMD2(0, 0)), color: [1, 0, 0, 1])
	#expect(doc.stroke(at: SIMD2(5, 0), radius: 4) == above)
	doc.delete([above])
	#expect(doc.stroke(at: SIMD2(5, 0), radius: 4) == below)
	#expect(doc.stroke(at: SIMD2(5, 200), radius: 4) == nil)
}

@Test func pastePlacesACopyCentredWithNewPdfAndOwnInk() throws {
	let doc = InkDocument(settings: plainPen())
	let gid = doc.placePdf(fileId: "f", pages: Array(repeating: (100, 140), count: 3), at: .zero)
	let img = doc.placeImage(fileId: "img", w: 50, h: 50, at: SIMD2(400, 0))
	doc.add(row(5, at: SIMD2(10, 180)), color: [0, 0, 0, 1])  // on page 1
	let loose = doc.add(row(5, at: SIMD2(600, 600)), color: [1, 0, 0, 1])
	// pages 1 and 2 (with page 1's ink), the image, the loose stroke; through JSON like the pasteboard
	let clip = try #require(doc.clip([loose], items: ["\(gid).1", "\(gid).2", img]))
	let back = try JSONDecoder().decode(InkClip.self, from: JSONEncoder().encode(clip))
	#expect(back == clip && clip.strokes.count == 2 && clip.files == ["f": true, "img": false])
	let (items, strokes) = (doc.items, doc.strokes)
	let box = clip.box
	let (newStrokes, newItems) = doc.paste(back, at: SIMD2(2000, 2000))
	#expect(newStrokes.count == 2 && newItems.count == 3)
	#expect(Set(newStrokes).isDisjoint(with: strokes.map(\.id)) && Set(newItems).isDisjoint(with: items.map(\.id)))
	// centred on the point: everything moved by the same offset
	let d = SIMD2(2000 - (box[0] + box[2] / 2), 2000 - (box[1] + box[3] / 2))
	let pasted = doc.items.filter { newItems.contains($0.id) }
	let pages = pasted.compactMap(\.pdf)
	#expect(pages.count == 2 && Set(pages.map(\.gid)).count == 1 && pages[0].gid != gid)
	#expect(pages.map(\.page) == [1, 2] && pages.map(\.slot) == [0, 1] && pages.allSatisfy { $0.layout.layout == .free })
	let page1 = doc.items.first { $0.id == "\(gid).1" }!
	let copy1 = pasted.first { $0.pdf?.page == 1 }!
	#expect(abs(copy1.x - (page1.x + d.x)) < 1e-3 && abs(copy1.y - (page1.y + d.y)) < 1e-3)
	// the page's ink is on the copy of the page, the loose stroke stays loose, on top
	let copied = doc.strokes.filter { newStrokes.contains($0.id) }
	#expect(copied.map(\.on) == [copy1.id, nil])
	#expect(copied.allSatisfy { st in strokes.allSatisfy { $0.z < st.z } })
	// the original is untouched, and the paste is one undo step
	#expect(doc.pages(gid).count == 3)
	doc.undo()
	#expect(doc.items == items && doc.strokes == strokes)
}

// MARK: a pen per stroke

private func widePen() -> PenSettings {
	var pen = plainPen()
	pen.width = 8
	return pen
}

@Test func changingThePenLeavesDrawnStrokesAsTheyWere() {
	let doc = InkDocument(settings: plainPen())
	let thin = doc.add(row(10, at: .zero), color: [0, 0, 0, 1])
	let before = doc.shape(thin)
	doc.settings = widePen()
	#expect(doc.shape(thin) == before)
	let wide = doc.add(row(10, at: SIMD2(0, 40)), color: [0, 0, 0, 1])
	#expect(doc.strokes.last?.pen == InkPen(widePen()))
	#expect(doc.shape(wide)[3].r > before[3].r * 2)
	// edits keep each stroke's pen: a cut, a move, a recolour, a copy
	doc.eraseCut(at: SIMD2(13.5, 0), radius: 2)
	#expect(doc.strokes.filter { $0.pen == InkPen(plainPen()) }.count == 2)
	let moved = doc.transform([wide], by: .translate(SIMD2(5, 5)))
	let recoloured = doc.recolor(moved, [1, 0, 0, 1])
	let copies = doc.duplicate(recoloured, offset: SIMD2(1, 1))
	#expect(doc.strokes.first { $0.id == copies[0] }?.pen == InkPen(widePen()))
}

@Test func strokesKeepTheirPensThroughSavingAndPasting() throws {
	// rounded as the app stores them, so the shapes after saving are the same
	let doc = InkDocument(settings: plainPen())
	doc.add(InkCoding.quantized(row(10, at: .zero)), color: [0, 0, 0, 1])
	doc.settings = widePen()
	doc.add(InkCoding.quantized(row(10, at: SIMD2(0, 40))), color: [0, 0, 0, 1])
	let pens = doc.strokes.map(\.pen)
	// saved as tiles and opened again (with yet another current pen)
	let back = InkDocument(settings: PenSettings())
	back.load(InkCoding.tiles(doc).values.flatMap(\.strokes).map { s in
		let d = InkCoding.decode(s)!
		return (d.samples, d.t, d.color, InkPen(d.pen), d.z, d.on)
	})
	#expect(back.strokes.map(\.pen) == pens)
	#expect(back.strokes.map { back.shape($0.id) } == doc.strokes.map { doc.shape($0.id) })
	// copied and pasted
	let clip = try #require(doc.clip(doc.strokes.map(\.id)))
	let (pasted, _) = back.paste(clip, at: SIMD2(500, 500))
	#expect(pasted.compactMap { id in back.strokes.first { $0.id == id }?.pen } == pens)
}

// MARK: the notes tree and saving notes

@Test func notesTreeFollowsTheWebsOrder() {
	let projects = [
		Project(id: "b", name: "beta"), Project(id: "a", name: "Alpha"), Project(id: "x", name: "Old", archived: true),
	]
	let folders = [
		Folder(id: "f2", name: "Zeta", parentId: nil, projectId: "a"), Folder(id: "f1", name: "Eins", parentId: nil, projectId: "a"),
		Folder(id: "f3", name: "Inner", parentId: "f1", projectId: "a"),
		Folder(id: "loop", name: "Loop", parentId: "loop", projectId: nil),  // its own parent: never shown
	]
	let notes = [
		Note(id: "n2", title: "b note", type: "md", folderId: nil, projectId: "a"),
		Note(id: "n1", title: "A note", type: "ink", folderId: nil, projectId: "a"),
		Note(id: "n3", title: "deep", type: "ink", folderId: "f3", projectId: "a"),
		Note(id: "d", title: "2026-12-04", type: "md", projectId: nil, daily: "2026-12-04"),
		Note(id: "u", title: "loose", type: "md"),
		Note(id: "gone", title: "archived", type: "md", projectId: "x"),
	]
	let files = [
		FileMeta(id: "p", name: "paper.pdf", mime: "application/pdf", size: 1, tree: true, projectId: "a"),
		FileMeta(id: "img", name: "inline.png", mime: "image/png", size: 1),  // not a tree file
	]
	let roots = NotesTree.build(projects: projects, folders: folders, notes: notes, files: files)
	#expect(roots.map(\.id) == ["project:a", "project:b", "unfiled"])
	#expect(roots[0].children.map(\.id) == ["folder:f1", "folder:f2", "note:n1", "note:n2", "file:p"])
	#expect(roots[0].children[0].children?.first?.children?.map(\.id) == ["note:n3"])
	#expect(roots[0].children[2].children == nil)
	#expect(roots[2].children.map(\.id) == ["note:u"])  // no daily note, no folder cycle
}

@Test func browserListsOneLevelOfInkNotesAndFiles() {
	let folders = [
		Folder(id: "f2", name: "Zeta", parentId: nil, projectId: "a"), Folder(id: "f1", name: "Eins", parentId: nil, projectId: "a"),
		Folder(id: "f3", name: "Inner", parentId: "f1", projectId: "a"),
		Folder(id: "loop", name: "Loop", parentId: "loop", projectId: nil),
	]
	let notes = [
		Note(id: "md", title: "md note", type: "md", folderId: nil, projectId: "a"),
		Note(id: "cv", title: "canvas", type: "canvas", folderId: nil, projectId: "a"),
		Note(id: "n2", title: "b ink", type: "ink", folderId: nil, projectId: "a"),
		Note(id: "n1", title: "A ink", type: "ink", folderId: nil, projectId: "a"),
		Note(id: "n3", title: "deep", type: "ink", folderId: "f1", projectId: "a"),
		Note(id: "d", title: "2026-12-04", type: "ink", projectId: nil, daily: "2026-12-04"),
		Note(id: "u", title: "loose", type: "ink"),
	]
	let files = [
		FileMeta(id: "p", name: "paper.pdf", mime: "application/pdf", size: 1, tree: true, projectId: "a"),
		FileMeta(id: "img", name: "inline.png", mime: "image/png", size: 1, projectId: "a"),  // not a tree file
	]
	let list = { (p: String?, f: String?) in
		NotesTree.contents(project: p, folder: f, folders: folders, notes: notes, files: files).map(\.id)
	}
	#expect(list("a", nil) == ["folder:f1", "folder:f2", "note:n1", "note:n2", "file:p"])
	#expect(list("a", "f1") == ["folder:f3", "note:n3"])
	#expect(list(nil, nil) == ["note:u"])  // no daily note, the loop isn't at the root
	#expect(list(nil, "loop") == [])  // a folder isn't inside itself
	#expect(NotesTree.path(to: "f3", folders: folders).map(\.id) == ["f1", "f3"])
	#expect(NotesTree.path(to: nil, folders: folders).isEmpty)
	#expect(NotesTree.path(to: "loop", folders: folders).isEmpty)
	#expect(NotesTree.path(to: "missing", folders: folders).isEmpty)
}

@Test func savingKeepsStrokesTheAppDoesntDraw() throws {
	let tile = try JSONDecoder().decode(InkTile.self, from: fixture("tile-0,0.json"))
	let foreign = tile.strokes.filter { $0.ink != "cp" }
	try #require(!foreign.isEmpty)
	let doc = InkDocument(settings: plainPen())
	doc.add(InkCoding.quantized(row(10, at: SIMD2(5000, 5000))), color: [0, 0, 0, 1])
	let tiles = InkCoding.tiles(doc, keeping: foreign)
	let saved = tiles.values.flatMap(\.strokes)
	#expect(saved.filter { $0.ink != "cp" } .map(\.id).sorted() == foreign.map(\.id).sorted())
	#expect(saved.filter { $0.ink == "cp" }.count == 1)
	// the PencilKit strokes stay in the tile they came from, ours went to its own
	#expect(tiles.count == 2 && tiles["0,0"]?.strokes.allSatisfy { $0.ink != "cp" } == true)
}
