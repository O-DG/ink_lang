const counts = new Map();
let x = 42;
for (let i = 0; i < 2000000; i++) {
  x = x * 48271 % 2147483647;
  const w = "w" + (x % 5000);
  counts.set(w, (counts.get(w) ?? 0) + 1);
}
console.log(counts.size, Math.max(...counts.values()));
