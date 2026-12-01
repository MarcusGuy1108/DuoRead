import SwiftUI
import UIKit

@MainActor struct ReaderView: View {
    @Bindable var book: Book
    @State private var doc: (any ReadableBook)?
    @State private var page = 0
    @State private var visible = 1      // pages on screen: 2 when showing a spread
    @State private var ready = false
    @State private var showTOC = false
    @State private var error: String?

    /// Width rather than device model decides the layout: wide (unfolded) gets a two-page spread, narrow (cover screen) one page.
    static func isSpread(_ size: CGSize) -> Bool { size.width >= 600 }

    var body: some View {
        GeometryReader { geo in
            let spread = Self.isSpread(geo.size)
            Group {
                if let error {
                    ContentUnavailableView("Can't open book", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if let doc, ready {
                    PageCurlView(doc: doc, spread: spread, page: $page)
                        .id(spread)   // spine position is fixed when the page controller is created
                } else {
                    ProgressView("Laying out pages…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: geo.size) { await layout(size: geo.size, spread: spread) }
        }
        .navigationTitle(book.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Chapters", systemImage: "list.bullet") { showTOC = true }.disabled(!ready)
            }
            ToolbarItem(placement: .bottomBar) {
                if let doc, ready {
                    Text("\(book.currentChapter.isEmpty ? "" : book.currentChapter + " · ")Page \(page + 1) of \(doc.pageCount)")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .sheet(isPresented: $showTOC) {
            NavigationStack {
                List(doc?.chapters ?? []) { ch in
                    Button { page = ch.page; showTOC = false } label: {
                        HStack { Text(ch.title); Spacer(); Text("\(ch.page + 1)").foregroundStyle(.secondary) }
                    }
                }
                .overlay { if doc?.chapters.isEmpty ?? true { ContentUnavailableView("No chapters", systemImage: "list.bullet") } }
                .navigationTitle("Chapters")
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: page) { old, new in record(from: old, to: new) }
    }

    private func layout(size: CGSize, spread: Bool) async {
        guard size.width > 0, size.height > 0 else { return }
        do {
            if doc == nil { doc = book.isPDF ? try PDFBook(url: book.url) : try EPUBBook(url: book.url) }
            guard let doc else { return }
            let pos = ready ? doc.position(ofPage: page) : (chapter: book.chapterIndex, location: book.location)
            ready = false
            try await doc.layout(pageSize: CGSize(width: spread ? size.width / 2 : size.width, height: size.height))
            visible = spread ? 2 : 1
            page = doc.page(chapter: pos.chapter, location: pos.location)
            book.chapterCount = doc.chapters.count
            ready = true
        } catch is CancellationError {
            // The screen changed size mid-layout; the new task picks up from here.
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func record(from old: Int, to new: Int) {
        guard ready, let doc, doc.pageCount > 0 else { return }
        let pos = doc.position(ofPage: new)
        book.chapterIndex = pos.chapter
        book.location = pos.location
        book.currentChapter = doc.chapters.last { $0.page <= new }?.title ?? ""
        book.lastOpened = .now
        let reached = min(1, Double(new + visible) / Double(doc.pageCount))
        // Only normal page turns count as pages read, not jumps via the chapter list.
        if new > old, new - old <= visible, reached > book.progress { book.pagesRead += new - old }
        book.progress = max(book.progress, reached)
        if new + visible >= doc.pageCount { book.finished = true }
    }
}

/// UIPageViewController with a page-curl transition. Spread mode puts the spine in the middle
/// so two pages show side by side like an open book.
struct PageCurlView: UIViewControllerRepresentable {
    let doc: any ReadableBook
    let spread: Bool
    @Binding var page: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let spine: UIPageViewController.SpineLocation = spread ? .mid : .min
        let pvc = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                       options: [.spineLocation: NSNumber(value: spine.rawValue)])
        pvc.isDoubleSided = spread
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        context.coordinator.show(page, in: pvc)
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        let shown = (pvc.viewControllers?.first as? PageVC)?.index
        if shown != context.coordinator.aligned(page) { context.coordinator.show(page, in: pvc) }
    }

    @MainActor final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: PageCurlView
        init(_ parent: PageCurlView) { self.parent = parent }

        /// Spreads need an even number of pages; the last one is padded with a blank.
        var count: Int { parent.spread ? (parent.doc.pageCount + 1) / 2 * 2 : parent.doc.pageCount }
        func aligned(_ p: Int) -> Int { parent.spread ? p - p % 2 : p }

        func pageVC(_ i: Int) -> PageVC? {
            guard i >= 0, i < count else { return nil }
            return PageVC(index: i, content: i < parent.doc.pageCount ? parent.doc.makePageView(i) : UIView())
        }

        func show(_ p: Int, in pvc: UIPageViewController) {
            let first = aligned(p)
            let vcs = (parent.spread ? [first, first + 1] : [first]).compactMap(pageVC)
            guard vcs.count == (parent.spread ? 2 : 1) else { return }
            pvc.setViewControllers(vcs, direction: .forward, animated: false)
        }

        func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
            (vc as? PageVC).flatMap { pageVC($0.index - 1) }
        }

        func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
            (vc as? PageVC).flatMap { pageVC($0.index + 1) }
        }

        func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            if completed, let i = (pvc.viewControllers?.first as? PageVC)?.index { parent.page = i }
        }
    }
}

final class PageVC: UIViewController {
    let index: Int
    let content: UIView

    init(index: Int, content: UIView) {
        self.index = index
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        if content.backgroundColor == nil { content.backgroundColor = .systemBackground }
        view = content
    }
}
