import XCTest
@testable import DuoRead

@MainActor final class EPUBMetadataTests: XCTestCase {
    let base = URL(fileURLWithPath: "/book/OEBPS/")

    func testCalibreSeriesAndSpine() throws {
        let opf = """
        <package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <metadata>
            <dc:title>The Second Book</dc:title><dc:creator>A. Writer</dc:creator>
            <meta name="calibre:series" content="Saga"/><meta name="calibre:series_index" content="2.0"/>
          </metadata>
          <manifest>
            <item id="c1" href="Text/ch%201.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="c2"/><itemref idref="c1"/></spine>
        </package>
        """
        let m = try EPUBBook.parseOPF(Data(opf.utf8), base: base)
        XCTAssertEqual(m.title, "The Second Book")
        XCTAssertEqual(m.author, "A. Writer")
        XCTAssertEqual(m.series, "Saga")
        XCTAssertEqual(m.volume, 2)
        XCTAssertEqual(m.spine.map(\.path), ["/book/OEBPS/Text/ch2.xhtml", "/book/OEBPS/Text/ch 1.xhtml"])
    }

    func testEPUB3Collection() throws {
        let opf = """
        <package><metadata>
          <meta property="belongs-to-collection" id="s">Chronicles</meta>
          <meta refines="#s" property="group-position">3</meta>
        </metadata><manifest/><spine/></package>
        """
        let m = try EPUBBook.parseOPF(Data(opf.utf8), base: base)
        XCTAssertEqual(m.series, "Chronicles")
        XCTAssertEqual(m.volume, 3)
    }

    func testResolveStripsFragmentAndDots() {
        XCTAssertEqual(EPUBBook.resolve("../Text/a.xhtml#p3", base.appending(path: "Nav/"))?.path, "/book/OEBPS/Text/a.xhtml")
    }
}
