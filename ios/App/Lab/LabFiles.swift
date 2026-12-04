// Ink lab: the files of the note's items (PDFs, images) on the server. A file's content never
// changes under its id (an upload gets a new one), so a download is kept in Caches/lab-files/<id>
// and an upload goes there too. PDFs added from Files are uploaded into the notes tree (Unfiled:
// the lab note has no project or folder), images as plain files.
import CommonplaceKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum LabFiles {
	private static var dir: URL {
		FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "lab-files")
	}

	private static func cached(_ fileId: String) -> URL {
		dir.appending(path: fileId.replacingOccurrences(of: "/", with: "_"))
	}

	private static func keep(_ data: Data, _ fileId: String) {
		try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		try? data.write(to: cached(fileId))
	}

	/// The file's content: from the cache, else `GET /files/<id>` (then cached).
	static func data(_ fileId: String, server: String) async throws -> Data {
		if let d = try? Data(contentsOf: cached(fileId)) { return d }
		let base = try LabSync.base(server)
		await LabSync.cookies()
		let (d, _) = try await LabSync.send(URLRequest(url: base.appending(path: "files/\(fileId)")), "GET file")
		keep(d, fileId)
		return d
	}

	/// Uploads a file; returns its new id (a UUID, given by the server). With `tree` it becomes an
	/// item of the notes tree, in Unfiled.
	static func upload(_ data: Data, name: String, mime: String, tree: Bool, server: String) async throws -> String {
		let base = try LabSync.base(server)
		await LabSync.cookies()
		let res = try await post(base, file: data, name: name, mime: mime, fields: tree ? [("projectId", "")] : [], "upload file")
		let id = try JSONDecoder().decode(FileMeta.self, from: res).id
		keep(data, id)
		return id
	}

	/// The PDFs of the notes tree (`GET /api/files`, `tree` and `application/pdf`).
	static func treePdfs(server: String) async throws -> [FileMeta] {
		let base = try LabSync.base(server)
		await LabSync.cookies()
		let (d, _) = try await LabSync.send(URLRequest(url: base.appending(path: "api/files")), "GET files")
		// a doc that doesn't read as a file (an old shape) is left out, not the whole list
		struct Lossy: Decodable {
			let file: FileMeta?
			init(from decoder: Decoder) throws { file = try? FileMeta(from: decoder) }
		}
		return try JSONDecoder().decode([Lossy].self, from: d).compactMap(\.file)
			.filter { $0.tree == true && $0.mime == "application/pdf" }
			.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}

	/// `POST /api/upload` as multipart: `file` plus the given fields; returns the response body.
	@discardableResult
	static func post(_ base: URL, file: Data, name: String, mime: String, fields: [(String, String)], _ what: String) async throws -> Data {
		let boundary = UUID().uuidString
		var body = Data()
		for (k, v) in fields {
			body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".data(using: .utf8)!)
		}
		let filename = name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
		body.append(
			"--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n"
				.data(using: .utf8)!)
		body.append(file)
		body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
		var req = URLRequest(url: base.appending(path: "api/upload"))
		req.httpMethod = "POST"
		req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
		req.httpBody = body
		return try await LabSync.send(req, what).0
	}

	/// An image as browsers show it: JPEG, PNG, GIF and WebP as they are, anything else (HEIC from
	/// Photos) as JPEG at quality 0.85 (orientation kept). Nil if it isn't an image.
	static func webImage(_ data: Data) -> (data: Data, mime: String, ext: String)? {
		guard let src = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(src).map({ $0 as String }),
			let ut = UTType(type), CGImageSourceGetCount(src) > 0
		else { return nil }
		if [UTType.jpeg, .png, .gif, .webP].contains(where: { ut.conforms(to: $0) }), let mime = ut.preferredMIMEType {
			return (data, mime, ut.preferredFilenameExtension ?? "img")
		}
		let out = NSMutableData()
		guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
		CGImageDestinationAddImageFromSource(dest, src, 0, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
		guard CGImageDestinationFinalize(dest) else { return nil }
		return (out as Data, "image/jpeg", "jpg")
	}
}
