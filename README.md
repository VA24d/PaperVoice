# PaperVoice

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
  <img src="docs/images/icon-light.png" width="96" align="right" alt="PaperVoice app icon">
</picture>

PaperVoice is an iPhone and iPad app that reads research papers and books aloud. It rebuilds a PDF, arXiv paper or EPUB into a clean reading view and speaks it with an on-device neural voice (Kokoro-82M), including formulas, tables and abbreviations. Nothing leaves the device.

Listen to [docs/kokoro-sample-r2vul.m4a](docs/kokoro-sample-r2vul.m4a) for 41 seconds of the voice reading a heading, a sentence, Equation 2 and a table row from the R2Vul paper.

**Install:** add `https://github.com/VA24d/PaperVoice/releases/latest/download/altstore-source.json` as a source in SideStore or AltStore, or build it with a free Apple ID. See [docs/install.md](docs/install.md).

## What it does

### Papers

- If the PDF is an arXiv paper, the app downloads arXiv's HTML version. Tables keep their real cells and header rows, and every formula keeps its LaTeX.
- Other PDFs are converted on the device with PDFKit and Apple's Vision document reader. Page headers, footers, page numbers and the arXiv margin stamp are removed, and two-column pages are read left column first. Paragraphs split by a column or page break are joined again.
- Formulas are rendered with SwiftMath. By default the voice says what a formula means, in a sentence written by Apple's on-device model (Apple Intelligence). Settings can switch to reading the symbols: `\mathcal{L}_{\text{SFT}}=-\frac{1}{n}\sum_{i=1}^{n}\log P(r_i^+ \mid x_i;\theta)` becomes "L sub S F T equals minus 1 over n the sum from i equals 1 to n of log P of r sub i plus given x sub i, theta". The app also reads the symbols when Apple Intelligence is off or takes longer than 4 seconds.
- Tables get a one- or two-sentence spoken summary from the same on-device model. Settings also offer the caption only, or every row ("Qwen 2.5, 0.5 billion, R 2 Vul: C sharp 82.80, JavaScript 74.60, …"). Explanations for the next five formulas and tables are prepared while you listen.
- Abbreviations a paper defines are read as words: after "vulnerability detection (VD)", "VD" is read "vulnerability detection", and "RQ1" is read "research question 1". Familiar ones (LLM, GPT, API) keep their letters but are spoken as one quick word, so "LLM" sounds like "el-el-em" instead of three separate letters.
- **Ask about this paper.** Type a question and Apple's on-device model answers from the paper's own text, with numbered sources you can tap to jump to the paragraph, table or equation. Long-press a block and choose "Ask about this" to ask about that part. Answers can be read aloud. Questions the paper doesn't cover get a plain "the paper does not cover this".

### Books

- EPUB 2 and EPUB 3 books import with their cover, chapters, footnotes, tables, images and MathML. Books with only font obfuscation open normally; DRM-encrypted books are refused with a message saying so. All 424 EPUBs in one test library imported, most in under half a second.
- Long PDFs such as textbooks and reports read in full. Acknowledgements, a table of contents or an "Appendixes" entry in the first pages don't stop the voice.

### Reading and listening

- The reader uses 19 pt type on iPhone and 21 pt on iPad, in a centered column. Figures and tables move to just after the paragraph that first mentions them, and the voice reaches them at the same point. Each top-level section opens with a short "In short" card, and the paper with "Paper in short" (Apple Intelligence only). Tap a section heading to fold it; References and the appendix start folded. Focus mode dims everything except the paragraph being read.
- Speech skips citations, footnote marks, references and the appendix by default. The sentence being read is highlighted, and the app saves your position in each document.
- Audio keeps playing in the background, with lock-screen and AirPods controls and speed from 0.75x to 2.5x.

### Library, iPad and sync

- The library looks like Apple Books: covers from the PDF's first page or the EPUB's cover, a Continue shelf with each paper's main figure, grid or list view, collections, and search over titles, authors and text. Finished items leave the Continue shelf.
- On iPad the app uses a sidebar (Continue, Papers, Books, Finished, collections), a library column and the reader side by side. Papers open in their own window from the context menu or by dragging a cover. Drop PDFs or EPUBs onto the library to import them. Keyboard shortcuts: Space plays or pauses, ⌘F searches, ⌘O imports, ⌘[ and ⌘] skip sentences, ⇧⌘[ and ⇧⌘] skip sections, ⌘+ and ⌘− change text size.
- PDFs and EPUBs saved to the app's Import folder in Files (or Finder's file-sharing pane) are imported the next time the app opens.
- To sync between iPhone and iPad, pick a folder in Files (an iCloud Drive folder works).

## Install

Short version for a Mac with Xcode and a free Apple ID:

```bash
brew install xcodegen
DEVELOPMENT_TEAM=YOURTEAMID make device               # build and install over USB or Wi-Fi
DEVELOPMENT_TEAM=YOURTEAMID make auto-deploy-install  # keep it signed every week, over Wi-Fi
```

A free account signs the app for 7 days. `make auto-deploy-install` adds a LaunchAgent that renews the signature and installs new commits from `main` whenever the phone is on the same Wi-Fi. [docs/install.md](docs/install.md) has the full steps, the SideStore and AltStore route for people without a Mac, and how releases are published.

## Development

| Command | What it does |
|---|---|
| `make project` | Generate `App/PaperVoice.xcodeproj` with XcodeGen |
| `make sim` | Build for the iOS Simulator |
| `make device` | Build and install on a connected or Wi-Fi-paired device |
| `make ipa` | Build an IPA (unsigned unless `DEVELOPMENT_TEAM` is set) |
| `make icon` | Render the app icon from `App/scripts/render-icon.py` |
| `swift test --parallel` | Run the package tests |

The app icon is an Icon Composer file, `App/Resources/AppIcon.icon`, with three glass layers: a tilted page behind, the front page, and the waveform. iOS 26 renders it with Liquid Glass in the default, dark, clear and tinted styles. `make icon` regenerates it from `App/scripts/render-icon.py`, along with flat PNGs for the asset catalog, the README and the SideStore source. To fine-tune the glass, open the `.icon` file in Icon Composer (Xcode > Open Developer Tool).

### Layout

| Path | Contents |
|---|---|
| `Sources/PaperModel` | Document model and the interfaces the other modules implement |
| `Sources/ArxivImport` | arXiv HTML (LaTeXML) to `Paper` |
| `Sources/PDFImport` | On-device PDF to `Paper`: columns, headers and footers, equations, tables, figures, footnotes |
| `Sources/EPUBImport` | EPUB 2/3 to `Paper`: ZIP reader, OPF and table of contents, XHTML conversion, covers |
| `Sources/SpeechScript` | `Paper` to sentences for speech, LaTeX to words, abbreviation expansion |
| `Sources/NeuralTTS` | Kokoro (FluidAudio, Core ML) and Apple voice engines, acronym pronunciation |
| `Sources/PaperQA` | Chunking, BM25 retrieval, prompts and citation parsing for questions about a paper |
| `Sources/Annotations` | Highlight anchors that survive re-import, sentence ranges, in-paper and library search (SQLite FTS5), Markdown export |
| `App/` | SwiftUI app, XcodeGen project, scripts for deploy, IPA, icon and releases |
| `docs/install.md` | Installing, auto-deploy, releases, troubleshooting |
| `docs/spec.md` | Design spec |

### Tests

```bash
swift test --parallel
```

The PDF tests read sample papers from `~/Downloads/david_lo_top10_papers` and skip if that folder is missing. The Kokoro model download test runs only with `PAPERVOICE_KOKORO_IT=1`. The EPUB corpus test runs against a folder of your own books with `PAPERVOICE_BOOKS_DIR=/path/to/books`.
