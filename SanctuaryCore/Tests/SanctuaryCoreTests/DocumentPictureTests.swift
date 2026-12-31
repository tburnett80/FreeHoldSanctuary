import Foundation
import Testing

@testable import SanctuaryCore

@Suite struct DocumentThumbnailTests {
    private func send(_ name: String, type: String, to world: PhotoWorld) async throws -> RemoteFile {
        let url = try world.files.newFile()
        try Data(name.utf8).write(to: url)
        world.server.keepsThumbnails.value = true
        return try await world.picking.upload(FileToUpload(url: url, name: name, contentType: type)) { _ in }
    }

    @Test(arguments: [("Scan.PDF", "application/octet-stream"), ("scan", "application/pdf")])
    func upload_Pdf_KeepsAndSendsItsFirstPage(name: String, type: String) async throws {
        let world = PhotoWorld()

        let stored = try await send(name, type: type, to: world)

        #expect(world.server.pictures.value[stored.id]?.content == Data("first page".utf8))
        #expect(world.thumbnails.load(try world.vaults.current().mark(of: stored)) == Data("first page".utf8))
    }

    @Test func upload_NotAPdf_DrawsNothing() async throws {
        let world = PhotoWorld()

        let stored = try await send("notes.txt", type: "text/plain", to: world)

        #expect(world.server.pictures.value[stored.id] == nil)
    }

    @Test(arguments: [nil, Data(count: 256 * 1024 + 1)])
    func upload_PdfWithoutAUsablePicture_IsStillStored(drawn: Data?) async throws {
        let world = PhotoWorld()
        world.documents.drawn.value = drawn

        let stored = try await send("scan.pdf", type: "application/pdf", to: world)

        #expect(world.server.stored.value.map(\.file.id) == [stored.id])
        #expect(world.server.pictures.value[stored.id] == nil)
        #expect(world.thumbnails.load(try world.vaults.current().mark(of: stored)) == nil)
    }
}

#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO

@Suite struct DocumentPictureAccessorTests {
    private let folder = TemporaryFolder()

    private func file(_ content: Data) throws -> URL {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let url = folder.url.appending(path: UUID().uuidString)
        try content.write(to: url)
        return url
    }

    /// One page with a black square in its lower left corner.
    private func pdf(width: Int, height: Int, rotate: Int = 0) throws -> URL {
        let drawing = "0 0 0 rg 0 0 \(width / 2) \(height / 2) re f"
        let text = """
            %PDF-1.4
            1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
            2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
            3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Rotate \(rotate) /Contents 4 0 R >> endobj
            4 0 obj << /Length \(drawing.utf8.count) >> stream
            \(drawing)
            endstream endobj
            trailer << /Root 1 0 R >>
            %%EOF
            """
        return try file(Data(text.utf8))
    }

    private func image(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.jpeg")
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// Whether the pixel is dark, counted from the top left.
    private func isDark(_ image: CGImage, x: Int, y: Int) throws -> Bool {
        let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(
            CGContext(
                data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes[0] < 128
    }

    @Test(arguments: [
        (200, 400, 320, 640),  // A small page is enlarged.
        (1000, 800, 400, 320),
        (100, 2000, 64, 1280),  // A very long one is fitted.
    ])
    func firstPage_Sizes(width: Int, height: Int, wide: Int, high: Int) throws {
        let data = try #require(CoreGraphicsDocumentPictureAccessor().firstPage(of: try pdf(width: width, height: height)))

        let drawn = try image(data)

        #expect(drawn.width == wide)
        #expect(drawn.height == high)
        #expect(try isDark(drawn, x: wide / 4, y: high * 3 / 4))
        #expect(try !isDark(drawn, x: wide * 3 / 4, y: high / 4))
    }

    @Test func firstPage_TurnedPage_IsDrawnAsShown() throws {
        let url = try pdf(width: 200, height: 400, rotate: 90)

        let drawn = try image(try #require(CoreGraphicsDocumentPictureAccessor().firstPage(of: url)))

        #expect(drawn.width == 640)
        #expect(drawn.height == 320)
        // A quarter turn clockwise takes the lower left corner to the upper left.
        #expect(try isDark(drawn, x: 160, y: 80))
        #expect(try !isDark(drawn, x: 480, y: 240))
    }

    @Test func firstPage_Damaged_IsNil() throws {
        #expect(CoreGraphicsDocumentPictureAccessor().firstPage(of: try file(Data("not a pdf".utf8))) == nil)
    }

    @Test func firstPage_PasswordProtected_IsNil() throws {
        let url = try file(Data())
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let options = [kCGPDFContextUserPassword: "test", kCGPDFContextOwnerPassword: "test-owner"] as CFDictionary
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, options))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()

        #expect(CoreGraphicsDocumentPictureAccessor().firstPage(of: url) == nil)
    }
}
#endif
