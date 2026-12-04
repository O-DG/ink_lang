// JavaScript reference implementations of bench/bench.ink (idiomatic, fast JS:
// doubles and typed arrays where a JS programmer would use them).
// NOTE: JS numbers are doubles; Ink Ints are checked 64-bit integers, so the
// hash benchmark needs BigInt in JS to be equivalent.

function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

function sieve(n) {
  const composite = new Uint8Array(n);
  let count = 0;
  for (let i = 2; i < n; i++) {
    if (!composite[i]) {
      count++;
      for (let j = i * i; j < n; j += i) composite[j] = 1;
    }
  }
  return count;
}

function collatz(limit) {
  let best = 0, bestStart = 0;
  for (let start = 1; start < limit; start++) {
    let n = start, steps = 0;
    while (n !== 1) {
      n = n % 2 === 0 ? n / 2 : 3 * n + 1; // exceeds int32, so plain doubles
      steps++;
    }
    if (steps > best) { best = steps; bestStart = start; }
  }
  return bestStart;
}

function matmul(n) {
  const a = new Float64Array(n * n), b = new Float64Array(n * n), c = new Float64Array(n * n);
  for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) { a[i * n + j] = (i + j) / n; b[i * n + j] = (i - j) / n; }
  for (let i = 0; i < n; i++) for (let k = 0; k < n; k++) {
    const aik = a[i * n + k];
    for (let j = 0; j < n; j++) c[i * n + j] += aik * b[k * n + j];
  }
  let sum = 0;
  for (let i = 0; i < n * n; i++) sum += c[i];
  return sum;
}

function nbody(steps) {
  const bodies = [];
  for (let i = 0; i < 8; i++) bodies.push({ x: i, y: i * 0.5, z: -i, vx: 0, vy: 0.1 * i, vz: 0, mass: 1 + i });
  const n = bodies.length;
  for (let step = 0; step < steps; step++) {
    for (let i = 0; i < n; i++) {
      const bi = bodies[i];
      for (let j = i + 1; j < n; j++) {
        const bj = bodies[j];
        const dx = bi.x - bj.x, dy = bi.y - bj.y, dz = bi.z - bj.z;
        const d2 = dx * dx + dy * dy + dz * dz + 0.01;
        const mag = 0.001 / (d2 * Math.sqrt(d2));
        bi.vx -= dx * bj.mass * mag; bi.vy -= dy * bj.mass * mag; bi.vz -= dz * bj.mass * mag;
        bj.vx += dx * bi.mass * mag; bj.vy += dy * bi.mass * mag; bj.vz += dz * bi.mass * mag;
      }
    }
    for (const b of bodies) { b.x += 0.001 * b.vx; b.y += 0.001 * b.vy; b.z += 0.001 * b.vz; }
  }
  let e = 0;
  for (const b of bodies) e += 0.5 * b.mass * (b.vx * b.vx + b.vy * b.vy + b.vz * b.vz);
  return e;
}

function build(depth) { return depth === 0 ? null : { l: build(depth - 1), r: build(depth - 1) }; }
function count(t) { return t === null ? 1 : count(t.l) + count(t.r) + 1; }
function trees(depth, rounds) {
  let total = 0;
  for (let i = 0; i < rounds; i++) total += count(build(depth));
  return total;
}

function hash(n) {
  const data = new Uint8Array(4096);
  for (let i = 0; i < 4096; i++) data[i] = (i * 31 + 7) & 255;
  let h = 1469598103934665603n;
  const prime = 1099511628211n;
  for (let round = 0; round < n; round++) {
    for (let i = 0; i < 4096; i++) h = BigInt.asIntN(64, (h ^ BigInt(data[i])) * prime);
  }
  return h & 0xffffffffn;
}

export const benchmarks = [
  ['fib(35)', () => fib(35)],
  ['sieve(2e7)', () => sieve(20000000)],
  ['collatz(1e6)', () => collatz(1000000)],
  ['matmul(300)', () => matmul(300)],
  ['nbody(3e5)', () => nbody(300000)],
  ['trees(18x20)', () => trees(18, 20)],
  ['hash(5000x4k)', () => hash(5000)],
];
