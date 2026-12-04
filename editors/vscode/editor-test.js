// Runs inside a real VS Code (extension development host):
//
//   code --extensionDevelopmentPath=editors/vscode --extensionTestsPath=editors/vscode/editor-test.js <folder>
//
// The folder must contain demo.ink and .vscode/settings.json with "ink.path".
// Opens demo.ink, waits for the diagnostics the extension publishes, and writes
// what the editor shows to editor-test-result.json in that folder.
'use strict';
const vscode = require('vscode');
const fs = require('fs');
const path = require('path');

exports.run = async function run() {
  const folder = vscode.workspace.workspaceFolders[0].uri.fsPath;
  const result = { vscode: vscode.version, ok: false };
  try {
    const doc = await vscode.workspace.openTextDocument(path.join(folder, 'demo.ink'));
    await vscode.window.showTextDocument(doc);
    result.languageId = doc.languageId;
    let diags = [];
    for (let i = 0; i < 100 && diags.length === 0; i++) {
      await new Promise((r) => setTimeout(r, 200));
      diags = vscode.languages.getDiagnostics(doc.uri);
    }
    result.diagnostics = diags.map((d) => ({ line: d.range.start.line, character: d.range.start.character, code: d.code, source: d.source, message: d.message.split('\n')[0] }));
    // fix the file through the editor and wait for the diagnostics to disappear
    const edit = new vscode.WorkspaceEdit();
    edit.replace(doc.uri, new vscode.Range(0, 0, doc.lineCount, 0), 'fn main() uses io {\n  print("fixed")\n}\n');
    await vscode.workspace.applyEdit(edit);
    let after = diags;
    for (let i = 0; i < 100 && after.length > 0; i++) {
      await new Promise((r) => setTimeout(r, 200));
      after = vscode.languages.getDiagnostics(doc.uri);
    }
    result.afterFix = after.length;
    result.ok = result.languageId === 'ink' && diags.length > 0 && after.length === 0;
  } catch (e) {
    result.error = String(e && e.stack || e);
  }
  fs.writeFileSync(path.join(folder, 'editor-test-result.json'), JSON.stringify(result, null, 2));
  if (!result.ok) throw new Error('editor test failed: ' + JSON.stringify(result));
};
