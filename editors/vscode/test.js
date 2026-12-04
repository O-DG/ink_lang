// Tests the extension's client against the real `ink lsp`, with a small
// stand-in for the VS Code API (no editor needed).
//
//   node editors/vscode/test.js /path/to/ink(.exe)
'use strict';
const Module = require('module');
const path = require('path');

const exe = process.argv[2];
const listeners = { open: [], change: [], close: [] };
const published = new Map();
let waiting = null;

const fake = {
  Range: class { constructor(sl, sc, el, ec) { Object.assign(this, { sl, sc, el, ec }); } },
  Diagnostic: class { constructor(range, message, severity) { Object.assign(this, { range, message, severity }); } },
  DiagnosticSeverity: { Error: 0 },
  Uri: { parse: (s) => ({ toString: () => s }) },
  languages: {
    createDiagnosticCollection: () => ({
      set: (uri, list) => { published.set(uri.toString(), list); if (waiting) { const w = waiting; waiting = null; w(); } },
      delete: (uri) => published.delete(uri.toString()),
      dispose() {},
    }),
  },
  window: { showWarningMessage: (m) => { console.log('WARNING: ' + m); process.exit(1); } },
  workspace: {
    getConfiguration: () => ({ get: () => exe }),
    textDocuments: [],
    onDidOpenTextDocument: (f) => { listeners.open.push(f); return { dispose() {} }; },
    onDidChangeTextDocument: (f) => { listeners.change.push(f); return { dispose() {} }; },
    onDidCloseTextDocument: (f) => { listeners.close.push(f); return { dispose() {} }; },
  },
};
const load = Module._load;
Module._load = (request, ...rest) => (request === 'vscode' ? fake : load(request, ...rest));
const ext = require(path.join(__dirname, 'extension.js'));

const doc = (text, version) => ({ languageId: 'ink', version, uri: { toString: () => 'file:///tmp/vscode-test.ink' }, getText: () => text });
const next = () => new Promise((resolve, reject) => { waiting = resolve; setTimeout(() => reject(new Error('no diagnostics within 10 s')), 10000).unref(); });
const check = (cond, what) => { if (!cond) { console.log('FAIL: ' + what); process.exit(1); } };

(async () => {
  // a document that is already open when the extension starts
  fake.workspace.textDocuments.push(doc('fn main() uses io {\n  let x: Float = 1\n}\n', 1));
  ext.activate({ subscriptions: [] });
  await next();
  let list = published.get('file:///tmp/vscode-test.ink');
  check(list.length === 1 && list[0].code === 'E0300' && list[0].range.sl === 1 && list[0].range.sc === 17, 'one E0300 at line 1, character 17: ' + JSON.stringify(list));
  check(list[0].message.includes('expected Float') && list[0].message.includes('hint:'), 'message with hint');
  // the user fixes the error
  const fixed = doc('fn main() uses io {\n  let x: Float = 1.0\n}\n', 2);
  const wait = next();
  for (const f of listeners.change) f({ document: fixed });
  await wait;
  list = published.get('file:///tmp/vscode-test.ink');
  check(list.length === 0, 'no diagnostics after the fix: ' + JSON.stringify(list));
  for (const f of listeners.close) f(fixed);
  check(!published.has('file:///tmp/vscode-test.ink'), 'diagnostics removed when the document closes');
  ext.deactivate();
  console.log('vscode extension: ok');
})().catch((e) => { console.log('FAIL: ' + e.message); process.exit(1); });
