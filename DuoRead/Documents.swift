import UIKit
import PDFKit
import ZIPFoundation

struct Chapter: Identifiable {
    let id: Int
    let title: String
    let page: Int   // first page in the current layout
}

enum ReaderError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { switch self { case .invalid(let m): m } }
}

/// A book split into pages for the current page size.
@MainActor protocol ReadableBook: AnyObject {
    var pageCount: Int { get }
    var chapters: [Chapter] { get }
    func layout(pageSize: CGSize) async throws
    func makePageView(_ index: Int) -> UIView
    func position(ofPage page: Int) -> (chapter: Int, location: Int)
    func page(chapter: Int, location: Int) -> Int
}

// MARK: - PDF

@MainActor final class PDFBook: ReadableBook {
    let doc: PDFDocument
    let chapters: [Chapter]

    init(url: URL) throws {
        guard let doc = PDFDocument(url: url) else { throw ReaderError.invalid("This PDF can't be opened.") }
        self.doc = doc
        var list: [Chapter] = []
        if let root = doc.outlineRoot {
            for i in 0..<root.numberOfChildren {
                if let item = root.child(at: i), let page = item.destination?.page {
                    list.append(Chapter(id: list.count, title: item.label ?? "Chapter \(list.count + 1)", page: doc.index(for: page)))
                }
            }
        }
        chapters = list
    }

    var pageCount: Int { doc.pageCount }
    func layout(pageSize: CGSize) async throws {}
    func makePageView(_ index: Int) -> UIView { PDFPageView(page: doc.page(at: index)) }
    func position(ofPage page: Int) -> (chapter: Int, location: Int) { (0, page) }
    func page(chapter: Int, location: Int) -> Int { max(0, min(location, pageCount - 1)) }
}

final class PDFPageView: UIImageView {
    let page: PDFPage?
    private var renderedSize = CGSize.zero

    init(page: PDFPage?) {
        self.page = page
        super.init(image: nil)
        contentMode = .scaleAspectFit
        backgroundColor = .white
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let page, bounds.width > 0, bounds.size != renderedSize else { return }
        renderedSize = bounds.size
        let scale = max(traitCollection.displayScale, 2)
        image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
    }
}

// MARK: - EPUB

/// EPUB chapters are converted to attributed text and paginated with TextKit, so each page is a
/// real view that the page-curl controller can turn.
/// shortcut: fixed-layout EPUBs (manga, picture books) and rich CSS render as plain reflowed text; use Readium if those matter.
@MainActor final class EPUBBook: ReadableBook {
    struct Meta {
        var title = "", author = "", series = ""
        var volume: Double?
        var spine: [URL] = []
        var toc: [String: String] = [:]   // chapter file path -> title
    }

    struct Page {
        let chapter: Int
        let storage: NSTextStorage   // keeps the layout manager alive
        let layout: NSLayoutManager
        let glyphs: NSRange
        let chars: NSRange
    }

    static let insets = UIEdgeInsets(top: 28, left: 24, bottom: 28, right: 24)
    static let fontScale = 1.4   // HTML import defaults to 12pt

    let meta: Meta
    private var texts: [NSAttributedString] = []
    private var pages: [Page] = []
    private(set) var chapters: [Chapter] = []

    static func cacheDir(for url: URL) -> URL { URL.cachesDirectory.appending(path: "epub/" + url.lastPathComponent) }

    init(url: URL) throws {
        let fm = FileManager.default
        let dir = Self.cacheDir(for: url)
        if !fm.fileExists(atPath: dir.path) {
            // Unzip to a temp folder first so a failed extraction never leaves a half-written cache.
            let tmp = URL.cachesDirectory.appending(path: UUID().uuidString)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            try fm.unzipItem(at: url, to: tmp)
            try fm.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: tmp, to: dir)
        }
        let container = try XNode.parse(Data(contentsOf: dir.appending(path: "META-INF/container.xml")))
        guard let opfPath = container.first("rootfile")?.attrs["full-path"] else { throw ReaderError.invalid("This EPUB is missing its package file.") }
        let opfURL = dir.appending(path: opfPath)
        meta = try Self.parseOPF(Data(contentsOf: opfURL), base: opfURL.deletingLastPathComponent())
    }

    static func resolve(_ href: String, _ base: URL) -> URL? {
        let path = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? href
        return URL(string: path, relativeTo: base)?.absoluteURL.standardized
    }

    static func parseOPF(_ data: Data, base: URL) throws -> Meta {
        let root = try XNode.parse(data)
        var m = Meta()
        m.title = root.first("title")?.text ?? ""
        m.author = root.first("creator")?.text ?? ""
        let metas = root.all("meta")
        // Calibre style: <meta name="calibre:series" content="..."/>
        m.series = metas.first { $0.attrs["name"] == "calibre:series" }?.attrs["content"] ?? ""
        m.volume = metas.first { $0.attrs["name"] == "calibre:series_index" }?.attrs["content"].flatMap(Double.init)
        // EPUB 3 style: <meta property="belongs-to-collection" id="c">Name</meta> + <meta refines="#c" property="group-position">2</meta>
        if m.series.isEmpty, let c = metas.first(where: { $0.attrs["property"] == "belongs-to-collection" }) {
            m.series = c.text
            if let id = c.attrs["id"] {
                m.volume = metas.first { $0.attrs["refines"] == "#" + id && $0.attrs["property"] == "group-position" }.flatMap { Double($0.text) }
            }
        }

        var manifest: [String: XNode] = [:]
        for item in root.all("item") { if let id = item.attrs["id"] { manifest[id] = item } }
        m.spine = root.all("itemref").compactMap { ref in
            ref.attrs["idref"].flatMap { manifest[$0]?.attrs["href"] }.flatMap { resolve($0, base) }
        }

        // Chapter titles: EPUB 2 NCX, else the EPUB 3 nav document.
        func addTOC(_ file: URL, _ entries: [(label: String, href: String?)]) {
            for e in entries {
                if let href = e.href, !e.label.isEmpty, let u = resolve(href, file.deletingLastPathComponent()), m.toc[u.path] == nil {
                    m.toc[u.path] = e.label
                }
            }
        }
        if let id = root.first("spine")?.attrs["toc"], let href = manifest[id]?.attrs["href"], let url = resolve(href, base),
           let ncx = try? XNode.parse(Data(contentsOf: url)) {
            addTOC(url, ncx.all("navPoint").map { ($0.first("text")?.text ?? "", $0.first("content")?.attrs["src"]) })
        }
        if m.toc.isEmpty,
           let nav = manifest.values.first(where: { ($0.attrs["properties"] ?? "").split(separator: " ").contains("nav") }),
           let href = nav.attrs["href"], let url = resolve(href, base), let doc = try? XNode.parse(Data(contentsOf: url)) {
            addTOC(url, doc.all("a").map { ($0.text, $0.attrs["href"]) })
        }
        return m
    }

    var pageCount: Int { pages.count }

    func layout(pageSize: CGSize) async throws {
        // Append-as-you-go so a cancelled run (screen resized mid-load) can be resumed by the next one.
        while texts.count < meta.spine.count {
            texts.append(Self.load(meta.spine[texts.count]))
            await Task.yield()
            try Task.checkCancellation()
        }
        let size = CGSize(width: max(50, pageSize.width - Self.insets.left - Self.insets.right),
                          height: max(50, pageSize.height - Self.insets.top - Self.insets.bottom))
        var result: [Page] = []
        for (ci, text) in texts.enumerated() {
            let storage = NSTextStorage(attributedString: Self.fitted(text, to: size))
            let layout = NSLayoutManager()
            storage.addLayoutManager(layout)
            while true {
                let container = NSTextContainer(size: size)
                container.lineFragmentPadding = 0
                layout.addTextContainer(container)
                let glyphs = layout.glyphRange(for: container)
                if glyphs.length == 0 { break }   // nothing more fits: end of chapter (guards against an endless loop)
                result.append(Page(chapter: ci, storage: storage, layout: layout, glyphs: glyphs,
                                   chars: layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)))
                if NSMaxRange(glyphs) >= layout.numberOfGlyphs { break }
            }
            await Task.yield()
            try Task.checkCancellation()
        }
        pages = result
        chapters = meta.spine.indices.compactMap { i in
            guard let title = meta.toc[meta.spine[i].path] ?? (meta.toc.isEmpty ? "Section \(i + 1)" : nil) else { return nil }
            return Chapter(id: i, title: title, page: page(chapter: i, location: 0))
        }
    }

    private static func load(_ url: URL) -> NSAttributedString {
        (try? NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.html,
                                                     .characterEncoding: String.Encoding.utf8.rawValue],
                                 documentAttributes: nil)) ?? NSAttributedString()
    }

    /// Bigger text, dark-mode-aware colour, and images shrunk to fit a page.
    private static func fitted(_ text: NSAttributedString, to size: CGSize) -> NSAttributedString {
        let m = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: m.length)
        m.enumerateAttribute(.font, in: all) { value, range, _ in
            if let f = value as? UIFont { m.addAttribute(.font, value: f.withSize(f.pointSize * fontScale), range: range) }
        }
        m.addAttribute(.foregroundColor, value: UIColor.label, range: all)
        m.enumerateAttribute(.attachment, in: all) { value, _, _ in
            guard let a = value as? NSTextAttachment,
                  let img = a.image ?? a.fileWrapper?.regularFileContents.flatMap(UIImage.init(data:)),
                  img.size.width > 0, img.size.height > 0 else { return }
            let scale = min(1, size.width / img.size.width, size.height * 0.9 / img.size.height)
            a.image = img
            a.bounds = CGRect(x: 0, y: 0, width: img.size.width * scale, height: img.size.height * scale)
        }
        return m
    }

    func makePageView(_ index: Int) -> UIView { EPUBPageView(page: pages[index]) }

    func position(ofPage page: Int) -> (chapter: Int, location: Int) {
        pages.indices.contains(page) ? (pages[page].chapter, pages[page].chars.location) : (0, 0)
    }

    func page(chapter: Int, location: Int) -> Int {
        pages.lastIndex { $0.chapter < chapter || ($0.chapter == chapter && $0.chars.location <= location) } ?? 0
    }
}

final class EPUBPageView: UIView {
    let page: EPUBBook.Page

    init(page: EPUBBook.Page) {
        self.page = page
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        // Glyph positions are relative to the page's own text container.
        let origin = CGPoint(x: EPUBBook.insets.left, y: EPUBBook.insets.top)
        page.layout.drawBackground(forGlyphRange: page.glyphs, at: origin)
        page.layout.drawGlyphs(forGlyphRange: page.glyphs, at: origin)
    }
}

// MARK: - Minimal XML tree

final class XNode: NSObject, XMLParserDelegate {
    let name: String
    var attrs: [String: String] = [:]
    var children: [XNode] = []
    private var ownText = ""
    private var stack: [XNode] = []

    init(name: String) { self.name = name }

    var text: String { (ownText + children.map(\.text).joined()).trimmingCharacters(in: .whitespacesAndNewlines) }

    static func parse(_ data: Data) throws -> XNode {
        let root = XNode(name: "")
        root.stack = [root]
        let parser = XMLParser(data: data)
        parser.delegate = root
        guard parser.parse() else { throw parser.parserError ?? ReaderError.invalid("Unreadable XML.") }
        root.stack = []
        return root
    }

    /// Depth-first search by local name (namespace prefix ignored).
    func first(_ name: String) -> XNode? {
        for c in children { if c.name == name { return c }; if let f = c.first(name) { return f } }
        return nil
    }

    func all(_ name: String) -> [XNode] {
        children.flatMap { ($0.name == name ? [$0] : []) + $0.all(name) }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let node = XNode(name: String(elementName.split(separator: ":").last ?? ""))
        node.attrs = attributes
        stack.last?.children.append(node)
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        stack.removeLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.ownText += string
    }
}
