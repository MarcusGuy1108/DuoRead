import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Book.title) private var books: [Book]
    @State private var importing = false
    @State private var editing: Book?
    @State private var failed: [String] = []

    /// Series sorted by name (standalone last), books by volume then title.
    private var groups: [(series: String, books: [Book])] {
        Dictionary(grouping: books, by: \.series)
            .map { (series: $0.key, books: $0.value.sorted { ($0.volume ?? .infinity, $0.title) < ($1.volume ?? .infinity, $1.title) }) }
            .sorted { $0.series.isEmpty != $1.series.isEmpty ? !$0.series.isEmpty : $0.series < $1.series }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Reading stats") {
                    LabeledContent("Books finished", value: "\(books.filter(\.finished).count) of \(books.count)")
                    LabeledContent("In progress", value: "\(books.filter { !$0.finished && $0.progress > 0 }.count)")
                    LabeledContent("Pages read", value: "\(books.reduce(0) { $0 + $1.pagesRead })")
                }
                ForEach(groups, id: \.series) { group in
                    Section(group.series.isEmpty ? "Standalone" : "\(group.series) · \(group.books.count) vol.") {
                        ForEach(group.books) { book in
                            NavigationLink(value: book) { BookRow(book: book) }
                                .swipeActions {
                                    Button("Delete", systemImage: "trash", role: .destructive) { Library.delete(book, context) }
                                    Button("Edit", systemImage: "pencil") { editing = book }
                                }
                                .contextMenu { Button("Edit Details", systemImage: "pencil") { editing = book } }
                        }
                    }
                }
            }
            .overlay {
                if books.isEmpty {
                    ContentUnavailableView("No books yet", systemImage: "books.vertical",
                                           description: Text("Tap + to add EPUB or PDF files from your iPhone or iCloud Drive."))
                }
            }
            .navigationTitle("DuoRead")
            .navigationDestination(for: Book.self) { ReaderView(book: $0) }
            .toolbar { Button("Add Books", systemImage: "plus") { importing = true } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.epub, .pdf], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { add(urls) }
            }
            .onOpenURL { add([$0]) }
            .task { Library.sync(context) }
            .onChange(of: scenePhase) { if scenePhase == .active { Library.sync(context) } }
            .sheet(item: $editing) { EditBookView(book: $0) }
            .alert("Couldn't import", isPresented: .constant(!failed.isEmpty)) {
                Button("OK") { failed = [] }
            } message: { Text(failed.joined(separator: "\n")) }
        }
    }

    private func add(_ urls: [URL]) {
        failed = Library.importFiles(urls)
        Library.sync(context)
    }
}

struct BookRow: View {
    let book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let v = book.volume { Text("Vol. \(v.formatted())").font(.caption.bold()).foregroundStyle(.tint) }
                Text(book.title).font(.headline).lineLimit(2)
                if book.finished { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            }
            if !book.author.isEmpty { Text(book.author).font(.subheadline).foregroundStyle(.secondary) }
            ProgressView(value: book.progress)
            Text([book.currentChapter,
                  book.chapterCount > 0 ? "\(book.chapterCount) chapters" : "",
                  "\(book.pagesRead) pages read"].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

struct EditBookView: View {
    @Bindable var book: Book
    @Environment(\.dismiss) private var dismiss
    @State private var volume = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $book.title)
                TextField("Author", text: $book.author)
                Section("Series") {
                    TextField("Series name (blank for standalone)", text: $book.series)
                    TextField("Volume number", text: $volume).keyboardType(.decimalPad)
                }
                Toggle("Finished", isOn: $book.finished)
            }
            .navigationTitle("Edit Book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") {
                    book.volume = Double(volume.replacingOccurrences(of: ",", with: "."))
                    dismiss()
                }
            }
            .onAppear { volume = book.volume?.formatted() ?? "" }
        }
    }
}
