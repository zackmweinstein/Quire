#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p work/tests
if ! test -x outputs/Quire.app/Contents/MacOS/Quire; then ./build.sh; fi
compile_test() {
    local name="$1"
    shift
    swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-cache-path "$PWD/work/swift-cache" "$@" "Tests/$name.swift" -o "work/tests/$name"
    "work/tests/$name"
}
if [[ $# == 0 || "$1" == "unit" ]]; then
    compile_test SnippetTests Sources/{BibTeX,Highlight,Snippets}.swift
    compile_test EditorTests Sources/{BibTeX,Highlight,Snippets,Editor}.swift
    compile_test HighlightTests Sources/{BibTeX,Highlight}.swift
    compile_test BibTeXTests Sources/{BibTeX,Highlight}.swift
    compile_test TabDragTests Sources/Views.swift
    compile_test SuggestionTests Sources/{BibTeX,Highlight,SuggestionIndex}.swift
    compile_test GitTests Sources/Git.swift
    compile_test TeXToolsTests Sources/TeXTools.swift
fi
if [[ $# == 0 || "$1" == "workspace" ]]; then
    files=()
    for src in Sources/*.swift; do if [[ $src != Sources/Launch.swift && $src != Sources/Preview.swift ]]; then files+=("$src"); fi; done
    compile_test WorkspaceTests "${files[@]}"
fi
if [[ $# == 0 || "$1" == "interaction" ]]; then
    files=()
    for src in Sources/*.swift; do if [[ $src != Sources/Launch.swift ]]; then files+=("$src"); fi; done
    compile_test InteractionTests "${files[@]}"
fi
