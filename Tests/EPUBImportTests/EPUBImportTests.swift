import Compression
import Foundation
import PaperModel
import Testing
import zlib
@testable import EPUBImport

@Suite("EPUBImport Tests")
struct EPUBImportTests {
    // MARK: - Minimal Test ZIP Writer (Stored + Deflate)

    struct ZipFixtureEntry {
        let path: String
        let data: Data
        let deflate: Bool

        init(path: String, text: String, deflate: Bool = false) {
            self.path = path
            self.data = Data(text.utf8)
            self.deflate = deflate
        }

        init(path: String, data: Data, deflate: Bool = false) {
            self.path = path
            self.data = data
            self.deflate = deflate
        }
    }

    private func writeEPUBZip(_ entries: [ZipFixtureEntry], to url: URL) throws {
        var archive = Data()
        var centralDir = Data()

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let uncompSize = UInt32(entry.data.count)

            let payload: Data
            let method: UInt16
            if entry.deflate, !entry.data.isEmpty, let deflated = rawDeflate(entry.data) {
                payload = deflated
                method = 8
            } else {
                payload = entry.data
                method = 0
            }

            let compSize = UInt32(payload.count)
            let localOffset = UInt32(archive.count)

            // Local file header
            archive.appendLE32(0x04034B50)
            archive.appendLE16(20)
            archive.appendLE16(0x0800)
            archive.appendLE16(method)
            archive.appendLE16(0)
            archive.appendLE16(0x5421)
            archive.appendLE32(crc)
            archive.appendLE32(compSize)
            archive.appendLE32(uncompSize)
            archive.appendLE16(UInt16(nameData.count))
            archive.appendLE16(0)
            archive.append(nameData)
            archive.append(payload)

            // Central directory header
            centralDir.appendLE32(0x02014B50)
            centralDir.appendLE16(20)
            centralDir.appendLE16(20)
            centralDir.appendLE16(0x0800)
            centralDir.appendLE16(method)
            centralDir.appendLE16(0)
            centralDir.appendLE16(0x5421)
            centralDir.appendLE32(crc)
            centralDir.appendLE32(compSize)
            centralDir.appendLE32(uncompSize)
            centralDir.appendLE16(UInt16(nameData.count))
            centralDir.appendLE16(0)
            centralDir.appendLE16(0)
            centralDir.appendLE16(0)
            centralDir.appendLE16(0)
            centralDir.appendLE32(0)
            centralDir.appendLE32(localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        // EOCD
        archive.appendLE32(0x06054B50)
        archive.appendLE16(0)
        archive.appendLE16(0)
        archive.appendLE16(UInt16(entries.count))
        archive.appendLE16(UInt16(entries.count))
        archive.appendLE32(cdSize)
        archive.appendLE32(cdOffset)
        archive.appendLE16(0)

        try archive.write(to: url)
    }

    private func rawDeflate(_ input: Data) -> Data? {
        let cap = max(64, input.count + 128)
        var dst = Data(count: cap)
        let written = input.withUnsafeBytes { srcBuf -> Int in
            guard let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return dst.withUnsafeMutableBytes { dstBuf -> Int in
                guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dstPtr, cap, srcPtr, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        dst.count = written
        return dst
    }

    private func crc32(_ data: Data) -> UInt32 {
        if data.isEmpty { return 0 }
        let value = data.withUnsafeBytes { raw -> UInt in
            guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return zlib.crc32(0, ptr, uInt(data.count))
        }
        return UInt32(truncatingIfNeeded: value)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("epub-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static let samplePNGData = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
        0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
        0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
        0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
        0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
        0x44, 0xAE, 0x42, 0x60, 0x82
    ])

    // MARK: - Core Feature Tests

    @Test("Imports deflated EPUB3 with spine order, styles, table, figure, math, footnotes, crossrefs, cover, and roles")
    func fullEPUB3Import() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let epubURL = tmp.appendingPathComponent("book.epub")
        let assetsDir = tmp.appendingPathComponent("assets", isDirectory: true)

        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """

        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Reflowable Science</dc:title>
            <dc:creator>Ada Lovelace</dc:creator>
            <dc:creator>Alan Turing</dc:creator>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="cover-img" href="images/cover.png" media-type="image/png" properties="cover-image"/>
            <item id="fig1" href="images/fig1.png" media-type="image/png"/>
            <item id="svgfig" href="images/svgfig.png" media-type="image/png"/>
            <item id="titlepage" href="text/title.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="back" href="text/back.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="nav"/>
            <itemref idref="titlepage"/>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
            <itemref idref="back"/>
          </spine>
        </package>
        """

        let navXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body>
          <nav epub:type="toc">
            <ol>
              <li><a href="text/ch1.xhtml">Chapter One</a></li>
              <li><a href="text/ch2.xhtml">Chapter Two</a></li>
            </ol>
          </nav>
        </body>
        </html>
        """

        let titleXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body epub:type="titlepage">
          <p>Published by Analytical Press</p>
        </body>
        </html>
        """

        let ch1XHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <body>
          <nav epub:type="page-list"><ol><li><a href="#p1">1</a></li></ol></nav>
          <span epub:type="pagebreak" id="pg1">1</span>
          <div class="running-header">Header Should Disappear</div>
          <a id="sec-intro"/>
          <h2 id="h-intro">Introduction</h2>
          <p>This has <em>italic</em>, <strong>bold</strong>, <code>code()</code>, x<sup>2</sup>, and H<sub>2</sub>O.<a epub:type="noteref" href="#fn1">1</a></p>
          <p>Inline math <math alttext="E = mc^2"><mi>E</mi><mo>=</mo><msup><mi>mc</mi><mn>2</mn></msup></math> and link to <a href="ch2.xhtml#tbl1">Table 1</a> or <a href="#fig-1">Figure 1</a>.</p>
          <ul><li>First bullet</li><li>Second bullet</li></ul>
          <figure id="fig-1">
            <img src="../images/fig1.png" alt="Plot"/>
            <figcaption>Figure 1: Sample plot caption.</figcaption>
          </figure>
          <figure id="fig-svg">
            <svg viewBox="0 0 100 100" xmlns:xlink="http://www.w3.org/1999/xlink">
              <image width="100" height="100" xlink:href="../images/svgfig.png"/>
            </svg>
            <figcaption>Simple SVG figure.</figcaption>
          </figure>
          <svg viewBox="0 0 100 100"><path d="M0 0 L10 10"/></svg>
          <pre>let x = 42</pre>
          <aside epub:type="footnote" id="fn1"><p>1. First footnote detail.</p></aside>
        </body>
        </html>
        """

        let ch2XHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body>
          <h3>Methods</h3>
          <table id="tbl1">
            <thead>
              <tr><th colspan="2">Summary</th></tr>
            </thead>
            <tbody>
              <tr><td rowspan="2">RowA</td><td>10</td></tr>
              <tr><td>20</td></tr>
            </tbody>
          </table>
        </body>
        </html>
        """

        let backXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body>
          <h2>References</h2>
          <p>Smith (2024). Analytical Engines.</p>
          <h2>Appendix A: Proofs</h2>
          <p>Extra proof details.</p>
        </body>
        </html>
        """

        try writeEPUBZip([
            ZipFixtureEntry(path: "mimetype", text: "application/epub+zip", deflate: false),
            ZipFixtureEntry(path: "META-INF/container.xml", text: containerXML, deflate: true),
            ZipFixtureEntry(path: "OEBPS/content.opf", text: opfXML, deflate: true),
            ZipFixtureEntry(path: "OEBPS/nav.xhtml", text: navXHTML, deflate: true),
            ZipFixtureEntry(path: "OEBPS/images/cover.png", data: Self.samplePNGData, deflate: true),
            ZipFixtureEntry(path: "OEBPS/images/fig1.png", data: Self.samplePNGData, deflate: true),
            ZipFixtureEntry(path: "OEBPS/images/svgfig.png", data: Self.samplePNGData, deflate: true),
            ZipFixtureEntry(path: "OEBPS/text/title.xhtml", text: titleXHTML, deflate: true),
            ZipFixtureEntry(path: "OEBPS/text/ch2.xhtml", text: ch2XHTML, deflate: true),
            ZipFixtureEntry(path: "OEBPS/text/ch1.xhtml", text: ch1XHTML, deflate: true),
            ZipFixtureEntry(path: "OEBPS/text/back.xhtml", text: backXHTML, deflate: true),
        ], to: epubURL)

        let paper = try await EPUBImporter().importBook(epubURL: epubURL, assetsDir: assetsDir)

        #expect(paper.source == .epub)
        #expect(paper.title == "Reflowable Science")
        #expect(paper.authors == ["Ada Lovelace", "Alan Turing"])
        #expect(paper.coverImagePath == "cover.png")
        #expect(FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent("cover.png").path))

        // Sequential IDs b0, b1, ...
        for (idx, block) in paper.blocks.enumerated() {
            #expect(block.id == "b\(idx)")
        }

        // Front role for title page, nav skipped, running header & pagebreak skipped
        #expect(paper.blocks.first?.role == .front)
        #expect(!paper.blocks.contains { block in
            if case .paragraph(let inlines) = block.kind {
                return inlines.displayText.contains("Header Should Disappear")
            }
            return false
        })

        // Heading levels shifted so h2 -> level 1, h3 -> level 2
        let headings = paper.blocks.compactMap { block -> (Int, String, BlockRole, String)? in
            guard case .heading(let lvl, _, let txt) = block.kind else { return nil }
            return (lvl, txt, block.role, block.id)
        }
        #expect(headings.map(\.1) == ["Introduction", "Methods", "References", "Appendix A: Proofs"])
        #expect(headings.map(\.0) == [1, 2, 1, 1])
        #expect(headings.map(\.2) == [.body, .body, .references, .appendix])

        // Styles + footnoteRef + MathML + crossRefs
        let paraInlines = paper.blocks.compactMap { block -> [Inline]? in
            guard case .paragraph(let inlines) = block.kind else { return nil }
            return inlines
        }
        #expect(paraInlines.contains { $0.contains(.text("italic", style: .italic)) })
        #expect(paraInlines.contains { $0.contains(.text("bold", style: .bold)) })
        #expect(paraInlines.contains { $0.contains(.text("code()", style: .monospace)) })
        #expect(paraInlines.contains { $0.contains(.text("2", style: .superscript)) })
        #expect(paraInlines.contains { $0.contains(.text("2", style: .subscript_)) })

        let allInlines = paraInlines.flatMap { $0 }
        #expect(allInlines.contains {
            if case .math(let latex, _) = $0 { return latex == "E = mc^2" }
            return false
        })
        #expect(allInlines.contains {
            if case .footnoteRef(_, let mark) = $0 { return mark == "1" }
            return false
        })
        #expect(paper.footnotes.count == 1)
        #expect(paper.footnotes[0].content.displayText.contains("First footnote detail"))

        // Cross-refs resolve to Table and Figure block IDs
        let figBlock = paper.blocks.first {
            if case .figure(let f) = $0.kind { return f.label == "Figure 1" }
            return false
        }
        let tableBlock = paper.blocks.first {
            if case .table = $0.kind { return true }
            return false
        }
        #expect(figBlock != nil)
        #expect(tableBlock != nil)
        #expect(allInlines.contains(.crossRef(display: "Table 1", targetBlockID: tableBlock?.id)))
        #expect(allInlines.contains(.crossRef(display: "Figure 1", targetBlockID: figBlock?.id)))

        // Table details
        if case .table(let tbl)? = tableBlock?.kind {
            #expect(tbl.headerRowCount == 1)
            #expect(tbl.rows.count == 3)
            #expect(tbl.rows[0][0].isHeader)
            #expect(tbl.rows[0][0].colSpan == 2)
            #expect(tbl.rows[1][0].rowSpan == 2)
        } else {
            Issue.record("Missing table block")
        }

        // Figures (including simple SVG, excluding complex SVG)
        let figures = paper.blocks.compactMap { block -> Figure? in
            guard case .figure(let fig) = block.kind else { return nil }
            return fig
        }
        #expect(figures.count == 2)
        for fig in figures {
            for rel in fig.imagePaths {
                #expect(rel.hasPrefix("img/"))
                #expect(FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent(rel).path))
            }
        }

        // Code block
        #expect(paper.blocks.contains {
            if case .code(_, let txt) = $0.kind { return txt == "let x = 42" }
            return false
        })

        // Roles after References and Appendix
        let refParagraph = paper.blocks.first {
            if case .paragraph(let inlines) = $0.kind { return inlines.displayText.contains("Smith (2024)") }
            return false
        }
        let appParagraph = paper.blocks.first {
            if case .paragraph(let inlines) = $0.kind { return inlines.displayText.contains("Extra proof details") }
            return false
        }
        #expect(refParagraph?.role == .references)
        #expect(appParagraph?.role == .appendix)
    }

    @Test("EPUB2 NCX TOC headings used when XHTML lacks h1/h2, split files get no extra heading, and font obfuscation is allowed")
    func epub2NcxTocAndFontObfuscation() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let epubURL = tmp.appendingPathComponent("novel.epub")
        let assetsDir = tmp.appendingPathComponent("assets", isDirectory: true)

        let containerXML = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """

        // Includes obfuscated font in encryption.xml (must NOT trigger DRM failure).
        let encryptionXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
            <enc:CipherData><enc:CipherReference URI="OPS/fonts/body.otf"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """

        let opfXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
            <dc:title>A Tale of Split Files</dc:title>
            <dc:creator opf:role="aut">Jane Author</dc:creator>
            <meta name="cover" content="my-cover"/>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="my-cover" href="cover.jpg" media-type="image/jpeg"/>
            <item id="font1" href="fonts/body.otf" media-type="application/vnd.ms-opentype"/>
            <item id="coverpage" href="cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch1_a" href="ch1_a.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch1_b" href="ch1_b.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="coverpage"/>
            <itemref idref="ch1_a"/>
            <itemref idref="ch1_b"/>
          </spine>
        </package>
        """

        let ncxXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="np1" playOrder="1">
              <navLabel><text>Chapter 1: Departure</text></navLabel>
              <content src="ch1_a.xhtml"/>
            </navPoint>
          </navMap>
        </ncx>
        """

        let coverXHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml">
          <body><div><img src="cover.jpg" alt="Cover"/></div></body>
        </html>
        """

        let ch1AXHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml">
          <body><p>Opening paragraph without an h1 tag.</p></body>
        </html>
        """

        let ch1BXHTML = """
        <html xmlns="http://www.w3.org/1999/xhtml">
          <body><p>Continuation split file paragraph.</p></body>
        </html>
        """

        try writeEPUBZip([
            ZipFixtureEntry(path: "META-INF/container.xml", text: containerXML),
            ZipFixtureEntry(path: "META-INF/encryption.xml", text: encryptionXML),
            ZipFixtureEntry(path: "OPS/package.opf", text: opfXML),
            ZipFixtureEntry(path: "OPS/toc.ncx", text: ncxXML),
            ZipFixtureEntry(path: "OPS/cover.jpg", data: Self.samplePNGData),
            ZipFixtureEntry(path: "OPS/fonts/body.otf", data: Data([0x00, 0x01, 0x02])),
            ZipFixtureEntry(path: "OPS/cover.xhtml", text: coverXHTML),
            ZipFixtureEntry(path: "OPS/ch1_a.xhtml", text: ch1AXHTML),
            ZipFixtureEntry(path: "OPS/ch1_b.xhtml", text: ch1BXHTML),
        ], to: epubURL)

        let paper = try await EPUBImporter().importBook(epubURL: epubURL, assetsDir: assetsDir)
        #expect(paper.coverImagePath == "cover.jpg")
        #expect(FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent("cover.jpg").path))

        let headings = paper.blocks.compactMap { block -> String? in
            guard case .heading(_, _, let text) = block.kind else { return nil }
            return text
        }
        // Only ONE heading synthesized from NCX; split file ch1_b gets NO extra heading.
        #expect(headings == ["Chapter 1: Departure"])
        #expect(paper.blocks.count == 3)
    }

    @Test("Extracts cover from cover XHTML first image when OPF has no cover meta or property")
    func coverFromXHTMLFallback() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let epubURL = tmp.appendingPathComponent("cover-xhtml.epub")
        let assetsDir = tmp.appendingPathComponent("assets", isDirectory: true)

        let containerXML = """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opfXML = """
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Cover Fallback</dc:title></metadata>
          <manifest>
            <item id="cov" href="cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="cimg" href="art/front.png" media-type="image/png"/>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="cov"/><itemref idref="ch1"/></spine>
        </package>
        """
        let coverXHTML = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><img src=\"art/front.png\"/></body></html>"
        let ch1XHTML = "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><h1>One</h1><p>Text.</p></body></html>"

        try writeEPUBZip([
            ZipFixtureEntry(path: "META-INF/container.xml", text: containerXML),
            ZipFixtureEntry(path: "content.opf", text: opfXML),
            ZipFixtureEntry(path: "cover.xhtml", text: coverXHTML),
            ZipFixtureEntry(path: "art/front.png", data: Self.samplePNGData),
            ZipFixtureEntry(path: "ch1.xhtml", text: ch1XHTML),
        ], to: epubURL)

        let paper = try await EPUBImporter().importBook(epubURL: epubURL, assetsDir: assetsDir)
        #expect(paper.coverImagePath == "cover.png")
        #expect(FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent("cover.png").path))
    }

    @Test("Rejects DRM-encrypted EPUB with clear ImportError.parse message")
    func rejectsDRMEncryptedEPUB() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let epubURL = tmp.appendingPathComponent("drm.epub")
        let assetsDir = tmp.appendingPathComponent("assets", isDirectory: true)

        let containerXML = """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let encryptionXML = """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
            <enc:CipherData><enc:CipherReference URI="ch1.xhtml"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
        let opfXML = """
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Locked</dc:title></metadata>
          <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="ch1"/></spine>
        </package>
        """

        try writeEPUBZip([
            ZipFixtureEntry(path: "META-INF/container.xml", text: containerXML),
            ZipFixtureEntry(path: "META-INF/encryption.xml", text: encryptionXML),
            ZipFixtureEntry(path: "content.opf", text: opfXML),
            ZipFixtureEntry(path: "ch1.xhtml", text: "encrypted-garbage"),
        ], to: epubURL)

        var caughtDRMError = false
        do {
            _ = try await EPUBImporter().importBook(epubURL: epubURL, assetsDir: assetsDir)
            Issue.record("Expected DRM-encrypted EPUB to throw")
        } catch ImportError.parse(let message) {
            caughtDRMError = message.lowercased().contains("drm")
        }
        #expect(caughtDRMError)
    }

    @Test("Handles HTML entities and div-wrapped standalone images")
    func htmlEntitiesAndDivWrappedImages() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let epubURL = tmp.appendingPathComponent("entities.epub")
        let assetsDir = tmp.appendingPathComponent("assets", isDirectory: true)

        let containerXML = """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opfXML = """
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Entities &amp; Images</dc:title></metadata>
          <manifest>
            <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
            <item id="im1" href="page1.png" media-type="image/png"/>
          </manifest>
          <spine><itemref idref="p1"/></spine>
        </package>
        """
        let p1XHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
          <body>
            <p>Hello&nbsp;world&mdash;&ldquo;it&rsquo;s&rdquo; working.</p>
            <div><img src="page1.png" alt="Page 1"/></div>
          </body>
        </html>
        """

        try writeEPUBZip([
            ZipFixtureEntry(path: "META-INF/container.xml", text: containerXML),
            ZipFixtureEntry(path: "content.opf", text: opfXML),
            ZipFixtureEntry(path: "p1.xhtml", text: p1XHTML),
            ZipFixtureEntry(path: "page1.png", data: Self.samplePNGData),
        ], to: epubURL)

        let paper = try await EPUBImporter().importBook(epubURL: epubURL, assetsDir: assetsDir)
        #expect(paper.title == "Entities & Images")
        #expect(paper.blocks.count == 2)
        if case .paragraph(let inlines) = paper.blocks[0].kind {
            #expect(inlines.displayText == "Hello world\u{2014}\u{201C}it\u{2019}s\u{201D} working.")
        } else {
            Issue.record("Expected paragraph block")
        }
        if case .figure(let fig) = paper.blocks[1].kind {
            #expect(fig.imagePaths == ["img/page1.png"])
        } else {
            Issue.record("Expected figure block for div-wrapped img")
        }
    }

    @Test("Rejects non-ZIP / corrupt file with ImportError.parse")
    func rejectsInvalidArchive() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let badURL = tmp.appendingPathComponent("not-an-epub.epub")
        let assetsDir = tmp.appendingPathComponent("assets", isDirectory: true)
        try Data("not a zip archive at all".utf8).write(to: badURL)

        var threwParse = false
        do {
            _ = try await EPUBImporter().importBook(epubURL: badURL, assetsDir: assetsDir)
        } catch ImportError.parse {
            threwParse = true
        }
        #expect(threwParse)
    }

    // MARK: - Opt-in Real Library Corpus Test

    private func collectEPUBURLs(in booksURL: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: booksURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var epubURLs: [URL] = []
        for case let url as URL in enumerator {
            if url.pathExtension.lowercased() == "epub" {
                epubURLs.append(url)
            }
        }
        epubURLs.sort { $0.path < $1.path }
        return epubURLs
    }

    @Test("Opt-in corpus test against PAPERVOICE_BOOKS_DIR")
    func corpusLibraryImport() async throws {
        guard let booksDirPath = ProcessInfo.processInfo.environment["PAPERVOICE_BOOKS_DIR"],
              !booksDirPath.isEmpty else {
            return
        }

        let booksURL = URL(fileURLWithPath: booksDirPath, isDirectory: true)
        let fm = FileManager.default
        let epubURLs = collectEPUBURLs(in: booksURL)
        if epubURLs.isEmpty {
            Issue.record("No .epub files found in PAPERVOICE_BOOKS_DIR at \(booksDirPath)")
            return
        }

        let importer = EPUBImporter()
        let startAll = ContinuousClock.now
        var succeeded = 0
        var totalBlocks = 0
        var coversExtracted = 0
        var failures: [(String, String)] = []
        var zeroBlockBooks: [String] = []
        var maxDuration: (name: String, seconds: Double) = ("", 0)

        for epubURL in epubURLs {
            let tmpAssets = fm.temporaryDirectory.appendingPathComponent("corpus-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: tmpAssets) }

            let t0 = ContinuousClock.now
            do {
                let paper = try await importer.importBook(epubURL: epubURL, assetsDir: tmpAssets)
                let elapsed = t0.duration(to: .now)
                let secs = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                if secs > maxDuration.seconds {
                    maxDuration = (epubURL.lastPathComponent, secs)
                }
                succeeded += 1
                totalBlocks += paper.blocks.count
                if paper.coverImagePath != nil { coversExtracted += 1 }
                if paper.blocks.isEmpty {
                    zeroBlockBooks.append(epubURL.lastPathComponent)
                }
            } catch {
                failures.append((epubURL.lastPathComponent, String(describing: error)))
            }
        }

        let totalElapsed = startAll.duration(to: .now)
        let totalSecs = Double(totalElapsed.components.seconds) + Double(totalElapsed.components.attoseconds) / 1e18

        print("""
        === EPUB CORPUS SUMMARY ===
        Total: \(epubURLs.count), Succeeded: \(succeeded), Failed: \(failures.count)
        Covers: \(coversExtracted), Total blocks: \(totalBlocks), Zero-block books: \(zeroBlockBooks.count)
        Total time: \(String(format: "%.2f", totalSecs))s, Slowest: \(maxDuration.name) (\(String(format: "%.2f", maxDuration.seconds))s)
        """)
        for (name, err) in failures.prefix(25) {
            print("FAIL: \(name) -> \(err)")
        }
        for name in zeroBlockBooks.prefix(25) {
            print("ZERO_BLOCKS: \(name)")
        }

        #expect(failures.isEmpty, "Failed \(failures.count) EPUBs out of \(epubURLs.count)")
        #expect(zeroBlockBooks.isEmpty, "Found \(zeroBlockBooks.count) EPUBs with 0 blocks")
    }
}

private extension Data {
    mutating func appendLE16(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE32(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
