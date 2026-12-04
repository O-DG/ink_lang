// Runs the self-hosted compiler (playground/ink.wasm: compiler/*.ink compiled to
// WebAssembly by itself) in-process, so the fuzzers can compare it with the
// JavaScript reference implementation on every generated program.
import fs from 'node:fs';
import { instantiate } from '../playground/host.js';

const bytes = fs.readFileSync(new URL('../playground/ink.wasm', import.meta.url));
const enc = new TextEncoder();

/** Files that programs may import (path -> source text); shared with the reference compiler by the fuzzers. */
export const libs = new Map();

/** @returns {{ ok: boolean, wasm?: Uint8Array, diagnostics: {code: string, line: number, col: number}[] }} */
export function selfCompile(source, target = 'wasm') {
  const files = new Map([['main.ink', enc.encode(source)]]);
  for (const [p, text] of libs) files.set(p, enc.encode(text));
  const dec = new TextDecoder();
  let stdout = '';
  const inst = instantiate(bytes, {
    allow: ['io', 'fs', 'env'],
    args: ['ink', 'build', 'main.ink', '--target=' + target, '-o', 'out.bin', '--json'],
    stdout: (b) => { stdout += dec.decode(b, { stream: true }); }, stderr: () => {},
    fs: {
      open(path, mode) {
        if (mode === 'w') return { path, chunks: [] };
        const data = files.get(path);
        return data ? { data, pos: 0 } : 44;
      },
      read(h, buf) { const n = Math.min(buf.length, h.data.length - h.pos); buf.set(h.data.subarray(h.pos, h.pos + n)); h.pos += n; return n; },
      write(h, b) { h.chunks.push(b); return b.length; },
      close(h) { if (h.chunks) files.set(h.path, Buffer.concat(h.chunks)); },
    },
  });
  inst.run(); // a trap inside the compiler propagates as InkTrap
  if (inst.exitCode === 0) return { ok: true, wasm: files.get('out.bin'), diagnostics: [] };
  return { ok: false, diagnostics: JSON.parse(stdout).diagnostics };
}

/** Describes how the self-hosted compiler's result differs from the reference result, or null. */
export function selfDiff(source, ref, refJs) {
  let self;
  try { self = selfCompile(source); } catch (e) { return `self-hosted compiler failed: ${e.message}`; }
  if (self.ok !== ref.ok) return `acceptance differs: self-hosted ${self.ok}, reference ${ref.ok}`;
  if (ref.ok) {
    if (Buffer.compare(Buffer.from(self.wasm), Buffer.from(ref.wasm)) !== 0) return 'emitted WebAssembly differs';
    if (refJs) { // the JavaScript back end must emit the same text too
      let js;
      try { js = selfCompile(source, 'js'); } catch (e) { return `self-hosted compiler failed (js): ${e.message}`; }
      if (!js.ok || Buffer.from(js.wasm).toString('utf8') !== refJs.js) return 'emitted JavaScript differs';
    }
    return null;
  }
  const key = (ds) => ds.map((d) => `${d.code}@${d.line}:${d.col}`).join(' ');
  return key(self.diagnostics) === key(ref.diagnostics) ? null : `diagnostics differ:\n  self: ${key(self.diagnostics)}\n  ref:  ${key(ref.diagnostics)}`;
}
