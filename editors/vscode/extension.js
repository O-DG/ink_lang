// VS Code support for Ink: shows the compiler's diagnostics while you type.
// It talks to `ink lsp` directly (no npm dependencies), so the folder can be
// copied into ~/.vscode/extensions/ as it is.
'use strict';
const vscode = require('vscode');
const cp = require('child_process');

let proc = null;
let collection = null;
let pending = Buffer.alloc(0);
let warned = false;

function send(message) {
  if (!proc || !proc.stdin.writable) return;
  const body = Buffer.from(JSON.stringify(message), 'utf8');
  proc.stdin.write(Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body]));
}

// Splits the server's output into messages (Content-Length framing).
function receive(chunk) {
  pending = Buffer.concat([pending, chunk]);
  for (;;) {
    const headEnd = pending.indexOf('\r\n\r\n');
    if (headEnd < 0) return;
    const m = /Content-Length: (\d+)/i.exec(pending.subarray(0, headEnd).toString('latin1'));
    if (!m) { pending = pending.subarray(headEnd + 4); continue; }
    const start = headEnd + 4, end = start + Number(m[1]);
    if (pending.length < end) return;
    let message = null;
    try { message = JSON.parse(pending.subarray(start, end).toString('utf8')); } catch { /* ignore a damaged message */ }
    pending = pending.subarray(end);
    if (message) handle(message);
  }
}

function handle(message) {
  if (message.method !== 'textDocument/publishDiagnostics' || !message.params) return;
  const list = (message.params.diagnostics || []).map((d) => {
    const range = new vscode.Range(d.range.start.line, d.range.start.character, d.range.end.line, d.range.end.character);
    const diag = new vscode.Diagnostic(range, d.message, vscode.DiagnosticSeverity.Error);
    diag.code = d.code;
    diag.source = 'ink';
    return diag;
  });
  collection.set(vscode.Uri.parse(message.params.uri), list);
}

const isInk = (doc) => doc.languageId === 'ink';
const opened = (doc) => send({ jsonrpc: '2.0', method: 'textDocument/didOpen', params: { textDocument: { uri: doc.uri.toString(), languageId: 'ink', version: doc.version, text: doc.getText() } } });

function activate(context) {
  collection = vscode.languages.createDiagnosticCollection('ink');
  context.subscriptions.push(collection);
  const exe = vscode.workspace.getConfiguration('ink').get('path') || 'ink';
  proc = cp.spawn(exe, ['lsp'], { stdio: ['pipe', 'pipe', 'ignore'] });
  proc.on('error', (e) => {
    proc = null;
    if (!warned) {
      warned = true;
      vscode.window.showWarningMessage(`Ink: cannot start '${exe} lsp' (${e.message}). Set "ink.path" to the compiler executable.`);
    }
  });
  proc.stdout.on('data', receive);
  send({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { processId: process.pid, rootUri: null, capabilities: {} } });
  send({ jsonrpc: '2.0', method: 'initialized', params: {} });
  for (const doc of vscode.workspace.textDocuments) if (isInk(doc)) opened(doc);
  context.subscriptions.push(
    vscode.workspace.onDidOpenTextDocument((doc) => { if (isInk(doc)) opened(doc); }),
    vscode.workspace.onDidChangeTextDocument((e) => {
      if (isInk(e.document)) send({ jsonrpc: '2.0', method: 'textDocument/didChange', params: { textDocument: { uri: e.document.uri.toString(), version: e.document.version }, contentChanges: [{ text: e.document.getText() }] } });
    }),
    vscode.workspace.onDidCloseTextDocument((doc) => {
      if (isInk(doc)) { send({ jsonrpc: '2.0', method: 'textDocument/didClose', params: { textDocument: { uri: doc.uri.toString() } } }); collection.delete(doc.uri); }
    }),
  );
}

function deactivate() {
  if (!proc) return;
  send({ jsonrpc: '2.0', id: 2, method: 'shutdown' });
  send({ jsonrpc: '2.0', method: 'exit' });
  proc = null;
}

module.exports = { activate, deactivate };
