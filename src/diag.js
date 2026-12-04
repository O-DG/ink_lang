// Structured diagnostics. Every error has a stable code, a position and
// (when possible) a machine-usable hint — designed to be consumed by AI agents.
export class InkError extends Error {
  constructor(code, message, pos, hint) {
    super(message);
    this.code = code;
    this.line = pos ? pos.line : 0;
    this.col = pos ? pos.col : 0;
    this.file = pos && pos.file ? pos.file : null;
    this.hint = hint || null;
  }
  toJSON() {
    return { code: this.code, severity: 'error', message: this.message, file: this.file, line: this.line, col: this.col, hint: this.hint };
  }
}

export function formatDiag(d, file, src) {
  let out = `${file}:${d.line}:${d.col}: error[${d.code}]: ${d.message}`;
  if (src && d.line > 0) {
    const text = src.split('\n')[d.line - 1];
    if (text !== undefined) {
      out += `\n  ${String(d.line).padStart(4)} | ${text.replace(/\r$/, '')}`;
      out += `\n       | ${' '.repeat(Math.max(0, d.col - 1))}^`;
    }
  }
  if (d.hint) out += `\n  hint: ${d.hint}`;
  return out;
}
