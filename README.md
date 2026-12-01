# DuoRead

EPUB and PDF reader for iPhone, including Apple's foldable iPhone.

- **Wide screen (unfolded):** two pages side by side with a page-curl turn.
- **Narrow screen (cover):** one page, also with page curl. The layout follows the window width (600 pt or more shows a spread), so it re-flows when you fold or unfold.
- **Adding books:** tap **+** to pick files from your iPhone or iCloud Drive (they are copied into the app), use "Open in DuoRead" from another app, or drop files into *Files → On My iPhone → DuoRead*.
- **Organising:** books are grouped by series and sorted by volume. Series and volume come from the EPUB metadata (Calibre or EPUB 3) when available, and you can edit them (swipe a book, or long-press it).
- **Chapters:** taken from the EPUB table of contents or the PDF outline. Tap the list button while reading to jump to a chapter.
- **Stats:** books finished, books in progress, and pages read (only normal page turns count).

## Build

Requires Xcode 15 or later and iOS 17.

```sh
brew install xcodegen
xcodegen            # creates DuoRead.xcodeproj from project.yml
open DuoRead.xcodeproj
```

Set your signing team in the DuoRead target, then run. Run the tests with ⌘U.
