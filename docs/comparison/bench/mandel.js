const size = 1200; let total = 0;
for (let py = 0; py < size; py++) {
  const ci = py / size * 3.0 - 1.5;
  for (let px = 0; px < size; px++) {
    const cr = px / size * 3.0 - 2.0; let zr = 0, zi = 0, n = 0;
    while (n < 200 && zr * zr + zi * zi <= 4.0) { const t = zr * zr - zi * zi + cr; zi = 2.0 * zr * zi + ci; zr = t; n++; }
    total += n;
  }
}
console.log(total);
