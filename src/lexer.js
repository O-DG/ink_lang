import { InkError } from './diag.js';

export const KEYWORDS = new Set([
  'fn', 'let', 'var', 'if', 'else', 'while', 'for', 'in', 'return', 'break', 'continue',
  'match', 'struct', 'enum', 'const', 'true', 'false', 'none', 'some', 'uses', 'pub', 'import', 'try',
]);

const OPS = ['+%', '-%', '*%', '==', '!=', '<=', '>=', '&&', '||', '<<', '>>', '->', '..',
  '+=', '-=', '*=', '/=', '%=', '??'];
const SINGLE = '+-*/%<>=!&|^(){}[],:.;?';

// Code points that can make source text display differently from how it is
// compiled ("Trojan Source", CVE-2021-42574) or hide content. Rejected everywhere,
// including comments and string literals; use \u{...} escapes instead.
// Format, surrogate, private-use, unassigned and default-ignorable characters
// (soft hyphen, variation selectors, tag characters, Hangul fillers, ...).
const INVISIBLE = /[\p{Cf}\p{Cs}\p{Co}\p{Cn}\p{Default_Ignorable_Code_Point}]/u;
const PICTOGRAPH = /\p{Extended_Pictographic}/u;
const EMOJI = /\p{Emoji_Presentation}/u;
function forbidden(cp) {
  if (cp > 0x7f && INVISIBLE.test(String.fromCodePoint(cp))) return true;
  if (cp < 0x20) return cp !== 0x09 && cp !== 0x0a && cp !== 0x0d;
  if (cp === 0x7f) return true;
  if (cp >= 0x80 && cp <= 0x9f) return true;
  if (cp >= 0x202a && cp <= 0x202e) return true; // bidi embeddings/overrides
  if (cp >= 0x2066 && cp <= 0x2069) return true; // bidi isolates
  if (cp === 0x200e || cp === 0x200f || cp === 0x061c) return true; // bidi marks
  if (cp >= 0x200b && cp <= 0x200d) return true; // zero-width
  if (cp === 0x2060 || cp === 0xfeff) return true;
  if (cp === 0x2028 || cp === 0x2029) return true; // unicode line separators
  return false;
}

const MAX_INT = (1n << 63n);
const enc = new TextEncoder();

export function lex(src) {
  if (src.charCodeAt(0) === 0xfeff) src = ' ' + src.slice(1); // tolerate a leading BOM
  const toks = [];
  let i = 0, line = 1, col = 1, nl = true;
  const n = src.length;
  const err = (code, msg, hint, l = line, c = col) => { throw new InkError(code, msg, { line: l, col: c }, hint); };

  // Pass 1: reject dangerous code points anywhere in the file.
  {
    let l = 1, c = 1;
    for (let k = 0; k < src.length;) {
      const cp = src.codePointAt(k);
      const ch = String.fromCodePoint(cp);
      k += ch.length;
      // A lone CR looks like a line break in editors but is not one for the compiler.
      if (cp === 0x0d && src.charCodeAt(k) !== 0x0a) {
        err('E0004', 'carriage return (CR) that is not part of a CRLF line ending', 'use LF or CRLF line endings', l, c);
      }
      // Emoji presentation: U+FE0F after a pictograph or keycap base, and U+200D
      // joining two pictographs, are ordinary parts of visible emoji.
      const prev = k - ch.length > 0 ? String.fromCodePoint(src.codePointAt(k - ch.length - (src.charCodeAt(k - ch.length - 1) >= 0xdc00 && src.charCodeAt(k - ch.length - 1) <= 0xdfff ? 2 : 1))) : '';
      const next = k < src.length ? src.codePointAt(k) : 0;
      // Accepted only where they change what is displayed: U+FE0F after a text-style
      // pictograph or in a keycap; U+200D joining emoji into one glyph.
      const nextCh = next ? String.fromCodePoint(next) : '';
      const afterNext = next ? src.codePointAt(k + nextCh.length) : 0;
      const emojiPart = (cp === 0xfe0f && ((PICTOGRAPH.test(prev) && !EMOJI.test(prev)) || (/[0-9#*]/.test(prev) && next === 0x20e3)))
        || (cp === 0x200d && (EMOJI.test(prev) || prev === '\ufe0f' || /[\u{1F3FB}-\u{1F3FF}]/u.test(prev))
          && next !== 0 && (EMOJI.test(nextCh) || (PICTOGRAPH.test(nextCh) && afterNext === 0xfe0f)));
      if (!emojiPart && forbidden(cp)) {
        err('E0004', `forbidden control/invisible character U+${cp.toString(16).toUpperCase().padStart(4, '0')} in source`,
          'remove it, or write it inside a string literal as a \\u{...} escape', l, c);
      }
      if (cp === 0x0a) { l++; c = 1; } else c += ch.length;
    }
  }

  const isIdStart = (c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95;
  const isDigit = (c) => c >= 48 && c <= 57;
  const isId = (c) => isIdStart(c) || isDigit(c);
  const push = (t, v, l, c) => { toks.push({ t, v, line: l, col: c, nl }); nl = false; };

  while (i < n) {
    const c = src.charCodeAt(i);
    if (c === 10) { i++; line++; col = 1; nl = true; continue; }
    if (c === 32 || c === 9 || c === 13) { i++; col++; continue; }
    if (c === 47 && src.charCodeAt(i + 1) === 47) { // comment
      while (i < n && src.charCodeAt(i) !== 10) i++;
      continue;
    }
    const l0 = line, c0 = col;
    if (isIdStart(c)) {
      let j = i + 1;
      while (j < n && isId(src.charCodeAt(j))) j++;
      const w = src.slice(i, j);
      push(KEYWORDS.has(w) ? 'kw' : 'id', w, l0, c0);
      col += j - i; i = j;
      continue;
    }
    if (isDigit(c)) {
      let j = i;
      let isFloat = false;
      let text;
      const c1 = src[i + 1];
      if (c === 48 && (c1 === 'x' || c1 === 'b')) {
        j = i + 2;
        const re = c1 === 'x' ? /[0-9a-fA-F_]/ : /[01_]/;
        while (j < n && re.test(src[j])) j++;
        text = src.slice(i, j).replace(/_/g, '');
        if (text.length <= 2) err('E0001', 'malformed integer literal');
      } else {
        while (j < n && (isDigit(src.charCodeAt(j)) || src[j] === '_')) j++;
        if (src[j] === '.' && isDigit(src.charCodeAt(j + 1))) {
          isFloat = true; j++;
          while (j < n && (isDigit(src.charCodeAt(j)) || src[j] === '_')) j++;
        }
        if (src[j] === 'e' || src[j] === 'E') {
          let k = j + 1;
          if (src[k] === '+' || src[k] === '-') k++;
          if (isDigit(src.charCodeAt(k))) {
            isFloat = true;
            while (k < n && isDigit(src.charCodeAt(k))) k++;
            j = k;
          }
        }
        text = src.slice(i, j).replace(/_/g, '');
      }
      if (j < n && isIdStart(src.charCodeAt(j))) err('E0001', 'malformed number literal', 'separate the number from the following identifier');
      if (isFloat) { push('float', Number(text), l0, c0); toks[toks.length - 1].text = text; }
      else {
        const v = BigInt(text);
        if (v > MAX_INT) err('E0005', 'integer literal out of range for Int (64-bit signed)');
        push('int', v, l0, c0);
      }
      col += j - i; i = j;
      continue;
    }
    if (c === 34) { // string
      const bytes = [];
      let j = i + 1;
      let chunkStart = j;
      const flush = (end) => { if (end > chunkStart) for (const b of enc.encode(src.slice(chunkStart, end))) bytes.push(b); };
      for (;;) {
        if (j >= n || src.charCodeAt(j) === 10) err('E0002', 'unterminated string literal', 'close the string with " on the same line; use \\n for newlines');
        const ch = src[j];
        if (ch === '"') { flush(j); j++; break; }
        if (ch === '\\') {
          flush(j);
          const e = src[j + 1];
          const ecol = col + (j - i);
          if (e === 'n') { bytes.push(10); j += 2; }
          else if (e === 't') { bytes.push(9); j += 2; }
          else if (e === 'r') { bytes.push(13); j += 2; }
          else if (e === '0') { bytes.push(0); j += 2; }
          else if (e === '\\') { bytes.push(92); j += 2; }
          else if (e === '"') { bytes.push(34); j += 2; }
          else if (e === 'x') {
            const h = src.slice(j + 2, j + 4);
            if (!/^[0-9a-fA-F]{2}$/.test(h)) err('E0003', 'invalid \\x escape; expected two hex digits', null, line, ecol);
            bytes.push(parseInt(h, 16)); j += 4;
          } else if (e === 'u') {
            const m = /^\{([0-9a-fA-F]{1,6})\}/.exec(src.slice(j + 2, j + 11));
            if (!m) err('E0003', 'invalid \\u escape; expected \\u{HEX}', null, line, ecol);
            const cp = parseInt(m[1], 16);
            if (cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) err('E0003', 'invalid unicode scalar value in \\u escape', null, line, ecol);
            for (const b of enc.encode(String.fromCodePoint(cp))) bytes.push(b);
            j += 2 + m[0].length;
          } else err('E0003', `invalid escape sequence \\${e ?? ''}`, 'valid escapes: \\n \\t \\r \\0 \\\\ \\" \\xHH \\u{HEX}', line, ecol);
          chunkStart = j;
          continue;
        }
        j++;
      }
      push('str', Uint8Array.from(bytes), l0, c0);
      col += j - i; i = j;
      continue;
    }
    if (c === 39) { // character literal: an Int holding one ASCII byte, e.g. 'a' == 97
      let v, j;
      if (src[i + 1] === '\\') {
        const e = src[i + 2];
        const simple = { n: 10, t: 9, r: 13, 0: 0, '\\': 92, "'": 39, '"': 34 };
        if (e === 'x' && /^[0-9a-fA-F]{2}$/.test(src.slice(i + 3, i + 5))) { v = parseInt(src.slice(i + 3, i + 5), 16); j = i + 5; }
        else if (e !== undefined && Object.hasOwn(simple, e)) { v = simple[e]; j = i + 3; }
        else err('E0003', 'invalid escape sequence in character literal', "valid escapes: \\n \\t \\r \\0 \\\\ \\' \\xHH");
      } else {
        v = src.charCodeAt(i + 1); j = i + 2;
        if (!(v >= 32 && v < 127) || v === 39) err('E0001', 'invalid character literal', "character literals hold one ASCII byte, e.g. 'a'; use a string for other text");
      }
      if (src[j] !== "'") err('E0001', 'unterminated character literal', "character literals hold exactly one ASCII byte, e.g. 'a'; strings use double quotes");
      j++;
      push('int', BigInt(v), l0, c0);
      col += j - i; i = j;
      continue;
    }
    const two = src.slice(i, i + 2);
    if (OPS.includes(two)) { push('op', two, l0, c0); i += 2; col += 2; continue; }
    if (SINGLE.includes(src[i])) { push('op', src[i], l0, c0); i++; col++; continue; }
    if (c > 127) err('E0001', `unexpected non-ASCII character '${String.fromCodePoint(src.codePointAt(i))}'`, 'identifiers and operators are ASCII-only; non-ASCII text is allowed only in strings and comments');
    err('E0001', `unexpected character '${src[i]}'`);
  }
  toks.push({ t: 'eof', v: null, line, col, nl: true });
  return toks;
}
