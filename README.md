<img src="docs/quire.png" align="right" width="88" alt="Quire app icon">

# Quire

A lightweight, native LaTeX editor for macOS. Write on the left, see the PDF on the right, and jump between them in either direction.

**Quire was vibe-coded with GPT-6.3 Astra.**

[**Download Quire 1.2 for Apple silicon**](https://github.com/zackmweinstein/Quire/releases/download/v1.2/Quire-1.2-macOS-arm64.zip) · [User guide](docs/guide.md) · [Keyboard shortcuts](docs/guide.md#shortcuts)

![Quire showing a LaTeX manuscript on Gaussian wave packets alongside its typeset equations](docs/editor.png)

## Features

- **Write math quickly.** Use 72 editable snippets, linked placeholders, paired delimiters, multiple cursors, and ⌘/ for comments.
- **Find references.** Complete `\ref`, `\eqref`, and `\cite` across files. Search citations by key, author, title, or year.
- **Edit prose and bibliographies.** Highlight LaTeX and BibTeX syntax and check spelling in prose.
- **Build on save.** Use pdfLaTeX, XeLaTeX, or LuaLaTeX. The error log closes after a successful rebuild.
- **Navigate with SyncTeX.** Jump between source and PDF, detach the preview, or pin another paper while you write.
- **Organize projects.** Reorder tabs, restore sessions, and customize article and APS/REVTeX templates.
- **Work with Git.** Clone, pull, review changes, commit, and push, including with Overleaf Git. Quire suggests ignore rules for build files.

## Get started

The download requires **macOS 14 or later on Apple silicon**. Install [MacTeX](https://www.tug.org/mactex/) to compile documents. Unzip Quire, move it to Applications, and open the included example. Press ⇧⌘J to find a source line in the PDF. ⌘-click the PDF to jump back.

The app is locally signed and hasn’t been notarized by Apple. If macOS blocks it, you can [build from source](docs/guide.md#build-from-source).

## License

Quire is open source under the [MIT License](LICENSE).
