# Ink for VS Code

Syntax highlighting for `.ink` files and the compiler's diagnostics while you
type (codes, messages and hints, the same as `ink check`).

The extension has no dependencies: it starts `ink lsp` and speaks the Language
Server Protocol to it directly.

## Install

1. Build the compiler (`./build.sh` in the repository root).
2. Copy this folder to your VS Code extensions directory as `ink-language`:
   - Windows: `%USERPROFILE%\.vscode\extensions\ink-language`
   - Linux / macOS: `~/.vscode/extensions/ink-language`
3. Restart VS Code and set **Ink: Path** (`ink.path`) to the compiler
   executable (`build/ink`, on Windows `build\ink.exe`), unless `ink` is on PATH.

## Test

`node editors/vscode/test.js /path/to/ink` runs the extension's client against
the real language server with a stand-in for the VS Code API.

`editor-test.js` runs inside a real VS Code: put a `demo.ink` with an error and a
`.vscode/settings.json` containing `"ink.path"` into a folder, then

    code --extensionDevelopmentPath=editors/vscode --extensionTestsPath=editors/vscode/editor-test.js --wait <folder>

It writes what the editor shows to `editor-test-result.json` in that folder.

Other editors: any LSP client can use `ink lsp` (standard input/output,
full-text synchronisation, diagnostics only).
