# Quire user guide

[Download Quire](https://github.com/zackmweinstein/Quire/releases/latest) · [Shortcuts](#shortcuts) · [Build from source](#build-from-source)

## First session

Open **Quire.app**. The first launch opens an editable copy of a two-page physics note. In the source, click an equation and press **⇧⌘J** to find it in the PDF. Then **⌘-click** a word or equation in the PDF to jump back to its source line.

Press **⌘O** to open a project folder or a file. A folder gets a project tab at the top. Click a file in the sidebar to open an editor tab below it. Quire remembers open projects and files between launches. Keep a separate folder for each paper. Right-click a file for **Reveal in Finder**. Images and other supported figures open in their default Mac viewer.

Press **⌘N** for a blank file, an article note, an APS paper using REVTeX 4.2 in PRL reprint format, or any custom template. By default, creating Notes.tex creates a folder named Notes with the source inside. Clear the checkbox to put the file directly in the chosen directory. Use **⇧⌘N** for another file in the current project, such as references.bib or appendix.tex. Templates never expand while you type.

## Editing

- **Write naturally.** Quire inserts matching braces and square brackets. Type the closing character to move through one that Quire supplied. Try `\section{Introduction}` or `$a$`. Backspace inside `{}` removes both braces and leaves a preceding `^` or `_` intact. To wrap a selection, type `(`, `[` or `{`.
- **Toggle comments.** Press **⌘/** on a line or over a selection. A mixed block receives a new layer of `%` markers after indentation. Press the shortcut again to restore the original text. **⌥⌘/** opens the shortcut reference.
- **Find labels and citations.** Inside `\ref{}` or `\eqref{}`, type part of a label. Quire shows matches from your manuscript and included files with source locations. Inside `\cite{}`, search by key, author, title or year. A comma starts a new search. Use ↑ and ↓ to choose a match, Return to insert it and Esc to dismiss. Tab still moves through snippet fields.
- **Read and edit bibliographies.** Entry types and field names use separate colors from the LaTeX palette. Quire groups REVTeX notes files such as `mainNotes.bib` under **Build files** when a matching source such as `main.tex` exists. Other bibliographies stay visible.
- **Stay in the editor.** Learning a spelling clears matching underlines throughout the current document. An error opens the build log. The next successful build closes it. You can still toggle it manually with **⇧⌘L**.
- **Arrange projects.** Drag a project tab to a new position or right-click it to move it left or right. Quire remembers the order.
- **Work with Git.** Clone a project, pull a collaborator’s edits, or review and push your changes. The Git toolbar appears only for repositories with a remote.

Suggestions work locally before the first build. Quire reads standard, literal `\label`, `\input`, `\include` and `\subfile` commands and the project's BibTeX files, including unsaved editor text. It does not run LaTeX to expand custom macros. Use a separate folder per manuscript to keep suggestions relevant.

## Git projects

Choose **File → Clone from Git…** or **Clone from Git…** under **New Document**. Supply a repository URL, the local project name you want, and a parent folder. Quire opens the new project with its original remote. If the folder already exists, choose another name or location. Existing clones work through **⌘O**.

Quire uses the installed Git command and your configured credentials. For a private remote, first ensure Git can access it without a terminal prompt. For Overleaf, use the project's Git clone URL and a Git authentication token saved through your Git credential helper. Keep passwords and tokens out of the URL. Quire does not need a separate account or background sync service.

1. **Pull** before editing. Quire refreshes open files after a fast-forward update. Save your edits first. Tracked files must be clean. If both sides have commits, use **Open in Terminal** to reconcile them. Quire never force-pushes or automatically stashes work.
2. **Push** opens **Commit & Push**. Review the destination, check the files to include, enter a message and confirm. Quire commits the full on-disk version of each chosen file. Other staged files remain staged. A push sends all pending commits on the branch.
3. If a push fails after a successful commit, the commit remains local. Choose **Retry Push** or **Push Only** when ready. You do not need to commit the changes again.

Leave **Add ignore rules** selected to add missing LaTeX build patterns, the main PDF, its generated notes bibliography, and `.DS_Store` to `.gitignore`. For `paper.tex`, this covers `paper.pdf` and `paperNotes.bib` while leaving figure PDFs available. Existing rules are preserved. Canceling the review leaves the rules unchanged.

Quire excludes new `.DS_Store` files even if you skip the ignore rules. If a project already tracks Finder metadata, leave **Stop tracking** selected to remove it from Git in your next commit while keeping it on your Mac. This preserves past commits. If an unpublished commit already contains new or modified Finder data, Quire stops before pushing and asks you to review the history in Terminal.

## Templates

Choose **Templates** above Snippets in the sidebar, or **Quire → Edit Templates**. The Templates tab keeps your papers open. Pick **Note.tex** or **APS.tex** on the left and edit it like any other LaTeX file, with syntax highlighting and snippets. Press **⌘S** to save. Quire skips compilation and PDF synchronization in this tab, even when Build on Save is enabled.

- Choose **New Template** or press **⇧⌘N** while in Templates. Enter a name, then start with a blank file or a copy of a saved template. You can also right-click a template and choose **Duplicate Template**.
- Choose **Use Template** to create a separate project with that template already selected. In any project, **⌘N** lists templates in **Start with**. If a template has unsaved edits, you can save them or use the last saved version.
- Templates are plain UTF-8 .tex files in ~/Library/Application Support/Quire/Templates/. Right-click one and choose **Reveal in Finder** to see the folder. To import another template, copy its .tex file here. Quire copies only the source text to new documents. Keep any external assets or class files available separately.

Editing a template leaves existing papers unchanged. The two bundled starters are copied into this folder when missing, and updating the app preserves edited copies.

## Shortcuts

| Keys | Action |
| --- | --- |
| ⌘S | Save the current file and normally compile its project |
| ⇧⌘S | Save once without compiling |
| ⌘R | Save changed project sources and build |
| ⌘. | Stop the current build |
| ⇧⌘L | Toggle the build log |
| ⌘1 / ⌘2 / ⌘3 | Editor only / side by side / detached PDF |
| ⇧⌘J | Reveal the current source line in its PDF |
| ⌥⌘J | Go to the source nearest the center of the PDF view |
| ⌘-click in PDF | Go to the source under the pointer |
| ⇧⌘E | Wrap the current line or selected lines in split |
| ⌥⌘E | Wrap in an environment of your choice |
| ⌘D | Select the word, then add the next occurrence with each press |
| Esc | Leave a snippet or return to one cursor |
| Tab / ⇧Tab | Move forward / back through snippet fields |
| ⌘, | Edit snippets |
| ⌘Z / ⇧⌘Z | Undo / redo in this file |
| ⌘F / ⌥⌘F | Find / replace |
| ⌘L | Go to line |
| ⌘B | Toggle sidebar |
| ⇧⌘[ / ⇧⌘] | Switch projects |
| ⌃Tab / ⌃⇧Tab | Switch source files |
| ⌘W / ⇧⌘W | Close file or auxiliary window / close project |
| ⌘= / ⌘− / ⌘0 | Increase / decrease / reset editor type size |
| ⌘/ | Toggle line comments |
| ⌥⌘/ | Open the shortcut reference |
| ↑ / ↓ / Return / Esc | Navigate, accept or dismiss a reference or citation suggestion |

## Reading one paper while writing another

Click the PDF filename and choose another open project's PDF, or **Choose PDF…** for a file on disk. This pins it while you change projects, including in a separate window. Choose **Follow Active Project** to resume automatic switching. Drag either vertical divider to change pane widths.

Forward sync switches to the correct PDF, opening the viewer if needed. It saves and builds when the map is missing or open sources are stale. Reverse sync follows the displayed PDF back to the appropriate project and file. SyncTeX needs the matching .synctex.gz file beside the PDF. When a PDF comes from another computer, rebuild from the local source to update the recorded paths. Position matching is approximate, especially in macros, floats, whitespace and multi-line equations.

## Snippets

Try typing **mk**, then **//**, then **;a**, then Tab, then **x**, then **sr**. This produces a fraction with alpha over x squared. Use Tab to leave the fraction and inline math fields. Type **dm** at a word boundary for a numbered display equation. In **bn**, editing the opening environment name also updates the closing name.

Click **Snippets** or press **⌘,**. Quire ships with 72 snippet definitions. Add or remove entire blocks and press **⌘S**. Invalid definitions show a line number and leave the active snippets alone. The commands below are examples for a new definition.

~~~text
snippet ;w "angular frequency" iAm
\omega_{1}$0
endsnippet
~~~

The automatic literal syntax includes wA at word boundaries, iA inside words, and m for math only. A priority line above a rule resolves overlaps. Numbered fields are visited in order. Repeating a number links fields. Use ${1:default} for initial text, ${1:${VISUAL}} for selected text and $0 for the exit. Quire supports literal triggers and does not execute JavaScript or regular-expression triggers.

Multiple cursors always suspend expansions. The lexer also skips labels, references, citation keys, comments and literal environments. Use **Edit → Expand Snippets** to pause expansion manually. **Edit → Check Spelling in Prose** controls macOS spelling checks. Right-click an underlined word for suggestions. Custom macros can require extra context rules.

## Builds and storage

Use the arrow beside **Build** to toggle **Build on Save** or select the main file. Quire looks for a document class, a parent document that includes the current file, or a main.tex file. For complex layouts, right-click the root .tex file in the sidebar and select **Use as Main**. Alternatively, put a directive like this at the top of a chapter.

~~~tex
% !TeX root = ../main.tex
~~~

The default engine is pdfLaTeX. Put one of the following at the top of the main file to switch engines.

~~~tex
% !TeX program = xelatex
% !TeX program = lualatex
~~~

Quire runs latexmk asynchronously in the main file's directory. Outputs stay alongside that file. Build on Save can be disabled. Open only projects you trust. Quire disables shell escape and latexmk startup scripts, so projects that need custom build scripts, an alternate output directory, or external commands may require a separate build.

Sources are UTF-8. Saving uses atomic writes, checks for changes on disk and preserves a UTF-8 byte-order mark and uniform CRLF endings. Each file has a separate in-memory undo history. Quire asks before closing unsaved buffers. Unsaved edits and undo history do not survive a crash or restart. Save regularly.

The editable snippets, templates and example are in ~/Library/Application Support/Quire/. Changes there survive replacing the application. Your own TeX projects stay in their original folders.

## Build from source

The prebuilt app targets Apple silicon and macOS 14 or later. It is locally signed and has no Developer ID notarization. If macOS blocks a downloaded copy, the included source can be built locally. Install the Apple command line developer tools and MacTeX, including latexmk, synctex, physics, REVTeX 4.2, mathpazo and TikZ. The editor itself uses AppKit and PDFKit with no third-party Swift packages.

Clone the repository, build the app, and run the tests.

~~~sh
git clone https://github.com/zackmweinstein/Quire.git
cd Quire
./build.sh
./test.sh
~~~

The first script builds and locally signs `outputs/Quire.app` for the Mac running it. The second runs the editor, snippets, BibTeX, spelling, project tabs, suggestion, Git, compilation, SyncTeX and workspace tests. Git tests use temporary local repositories. They require no remote credentials. The workspace suite uses a substitute for the PDF display, while the interaction suite uses the app’s actual editor, toolbar and preview pane.
