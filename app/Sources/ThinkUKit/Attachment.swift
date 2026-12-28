import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct Attachment: Decodable, Equatable, Sendable, Identifiable {
    public let id = UUID()
    public let name: String
    public let mime: String
    /// Where the core keeps a file that was sent earlier.
    public let path: String?
    public let data: Data?

    enum CodingKeys: String, CodingKey { case name, mime, path, data }

    public init(name: String, mime: String, data: Data) {
        (self.name, self.mime, self.path, self.data) = (name, mime, nil, data)
    }

    public static func == (a: Attachment, b: Attachment) -> Bool { a.id == b.id }

    public var isImage: Bool { mime.hasPrefix("image/") }
    public var contents: Data? { data ?? path.flatMap { FileManager.default.contents(atPath: $0) } }

    public struct Unreadable: LocalizedError {
        let reason: String
        public var errorDescription: String? { reason }
    }

    /// Pictures become PNG or JPEG of a size models use; documents become their text.
    public static func load(_ url: URL) throws -> Attachment {
        let name = url.lastPathComponent
        func fail(_ reason: String) -> Unreadable { Unreadable(reason: "“\(name)” \(reason)") }
        let values = try url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isDirectoryKey])
        if values.isDirectory == true { throw fail("adalah folder. Pakai “Pilih folder kerja” untuk folder.") }
        if (values.fileSize ?? 0) > 50_000_000 { throw fail("lebih besar dari 50 MB.") }
        let type = values.contentType ?? .data
        if type.conforms(to: .image), !type.conforms(to: .svg) {
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(shrink) else { throw fail("tidak bisa dibuka sebagai gambar.") }
            return try picture(image, name: name)
        }
        let text: String
        if type.conforms(to: .pdf) {
            guard let document = PDFDocument(url: url) else { throw fail("tidak bisa dibuka.") }
            text = document.string ?? ""
            if text.allSatisfy(\.isWhitespace) { throw fail("tidak berisi teks (mungkin hasil pindaian). Lampirkan halamannya sebagai gambar.") }
        } else if ["docx", "doc", "rtf", "odt"].contains(url.pathExtension.lowercased()) {
            text = try NSAttributedString(url: url, options: [:], documentAttributes: nil).string
        } else {
            let data = try Data(contentsOf: url)
            guard !data.contains(0), let plain = String(data: data, encoding: .utf8) else { throw fail("bukan gambar atau dokumen yang bisa dibaca.") }
            text = plain
        }
        return Attachment(name: name, mime: "text/plain", data: Data(text.utf8))
    }

    /// A picture from the clipboard.
    public static func paste(_ data: Data) throws -> Attachment {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil).flatMap(shrink) else {
            throw Unreadable(reason: "Gambar di papan klip tidak bisa dibaca.")
        }
        return try picture(image, name: "Gambar tempelan.png")
    }

    private static func shrink(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1568,
        ] as CFDictionary)
    }

    private static func picture(_ image: CGImage, name: String) throws -> Attachment {
        let bitmap = NSBitmapImageRep(cgImage: image)
        // PNG keeps screenshots sharp; photos would be several times larger than as JPEG.
        if let png = bitmap.representation(using: .png, properties: [:]), png.count < 1_500_000 {
            return Attachment(name: name, mime: "image/png", data: png)
        }
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            throw Unreadable(reason: "“\(name)” tidak bisa diubah.")
        }
        return Attachment(name: name, mime: "image/jpeg", data: jpeg)
    }
}
