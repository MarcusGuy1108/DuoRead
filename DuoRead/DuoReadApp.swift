import SwiftUI
import SwiftData
import PDFKit

@main
struct DuoReadApp: App {
    var body: some Scene {
        WindowGroup { LibraryView() }
            .modelContainer(for: Book.self)
    }
}

@Model final class Book {
    @Attribute(.unique) var fileName: String
    var title: String
    var author: String
    var series: String          // "" = standalone
    var volume: Double?
    var chapterCount: Int = 0
    var currentChapter: String = ""
    // Reading position: spine index + character offset for EPUB, page index (chapter 0) for PDF.
    // Survives re-layout when the screen size changes.
    var chapterIndex: Int = 0
    var location: Int = 0
    var progress: Double = 0          // furthest point reached, 0...1
    var pagesRead: Int = 0
    var finished: Bool = false
    var addedAt: Date = Date()
    var lastOpened: Date?

    init(fileName: String, title: String, author: String, series: String = "", volume: Double? = nil) {
        self.fileName = fileName
        self.title = title
        self.author = author
        self.series = series
        self.volume = volume
    }

    var url: URL { Library.folder.appending(path: fileName) }
    var isPDF: Bool { fileName.lowercased().hasSuffix(".pdf") }
}

/// Books live in the app's Documents folder. Picked files (local or iCloud Drive) are copied in,
/// and anything dropped into the folder via the Files app is picked up by `sync`.
enum Library {
    static let folder = URL.documentsDirectory

    /// Returns the names of files that failed to import.
    static func importFiles(_ urls: [URL]) -> [String] {
        var failed: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var coordError: NSError?
            var copyError: Error?
            // A coordinated read makes iCloud Drive download the file first if it only exists in the cloud.
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { src in
                let dest = folder.appending(path: src.lastPathComponent)
                guard src.standardizedFileURL != dest.standardizedFileURL else { return }
                do {
                    if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                    try FileManager.default.copyItem(at: src, to: dest)
                    try? FileManager.default.removeItem(at: EPUBBook.cacheDir(for: dest))
                } catch { copyError = error }
            }
            if coordError != nil || copyError != nil { failed.append(url.lastPathComponent) }
        }
        return failed
    }

    /// Adds a Book for every EPUB/PDF in the folder that isn't in the library yet.
    @MainActor static func sync(_ context: ModelContext) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let known = Set(((try? context.fetch(FetchDescriptor<Book>())) ?? []).map(\.fileName))
        for name in names where !known.contains(name) {
            let url = folder.appending(path: name)
            let fallback = url.deletingPathExtension().lastPathComponent
            switch url.pathExtension.lowercased() {
            case "pdf":
                let attrs = PDFDocument(url: url)?.documentAttributes
                context.insert(Book(fileName: name,
                                    title: attrs?[PDFDocumentAttribute.titleAttribute] as? String ?? fallback,
                                    author: attrs?[PDFDocumentAttribute.authorAttribute] as? String ?? ""))
            case "epub":
                let meta = (try? EPUBBook(url: url))?.meta
                context.insert(Book(fileName: name,
                                    title: meta?.title.isEmpty == false ? meta!.title : fallback,
                                    author: meta?.author ?? "",
                                    series: meta?.series ?? "",
                                    volume: meta?.volume))
            default:
                continue
            }
        }
    }

    @MainActor static func delete(_ book: Book, _ context: ModelContext) {
        try? FileManager.default.removeItem(at: book.url)
        try? FileManager.default.removeItem(at: EPUBBook.cacheDir(for: book.url))
        context.delete(book)
    }
}
