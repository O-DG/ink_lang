const n = 10000000;
let count = 0;
for (let round = 0; round < 5; round++) {
  const c = new Uint8Array(n);
  count = 0;
  for (let i = 2; i < n; i++) if (!c[i]) { count++; for (let j = i * i; j < n; j += i) c[j] = 1; }
}
console.log(count);
