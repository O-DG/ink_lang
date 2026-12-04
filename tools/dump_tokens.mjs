// Bootstrap-time check only: prints the tokens produced by the stage-0 (JavaScript)
// lexer in the format of compiler/dump_tokens.ink.
import fs from 'node:fs';
import { lex } from '../src/lexer.js';

const KIND = { int: 1, float: 2, str: 3, id: 4, kw: 5, op: 6, eof: 7 };
const src = fs.readFileSync(process.argv[2], 'utf8');
try {
  const out = lex(src).map((t) => {
    let text = t.v ?? '';
    if (t.t === 'str') text = Buffer.from(t.v).toString('hex');
    if (t.t === 'int') text = String(t.v);
    if (t.t === 'float') text = t.text;
    return `${KIND[t.t]} ${text} ${t.line} ${t.col} ${t.nl ? 1 : 0}`;
  });
  console.log(out.join('\n'));
} catch (e) {
  console.log(`ERR ${e.code} ${e.line} ${e.col} ${e.message}`);
}
