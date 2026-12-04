// Bootstrap-time check only: stage-0 (JavaScript) parser result in the format of
// compiler/dump_parse.ink.
import fs from 'node:fs';
import { parse } from '../src/parser.js';

const src = fs.readFileSync(process.argv[2], 'utf8');
try {
  console.log(`OK ${parse(src).length}`);
} catch (e) {
  console.log(`ERR ${e.code} ${e.line} ${e.col} ${e.message} | ${e.hint ?? ''}`);
}
