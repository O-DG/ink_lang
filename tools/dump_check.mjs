// Bootstrap-time check only: stage-0 (JavaScript) checker diagnostics in the
// format of compiler/dump_check.ink.
import fs from 'node:fs';
import { compile } from '../src/compiler.js';

const file = process.argv[2];
const res = compile(fs.readFileSync(file, 'utf8'), {
  file: file.replace(/\\/g, '/'),
  readFile: (p) => { try { return fs.readFileSync(p, 'utf8'); } catch { return null; } },
});
if (res.ok) console.log('OK');
else console.log(res.diagnostics.map((d) => `${d.code} ${d.file ?? '?'}:${d.line}:${d.col} ${d.message} | ${d.hint ?? ''}`).join('\n'));
