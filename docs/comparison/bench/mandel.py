size = 1200
total = 0
for py in range(size):
    ci = py / size * 3.0 - 1.5
    for px in range(size):
        cr = px / size * 3.0 - 2.0
        zr = zi = 0.0
        n = 0
        while n < 200 and zr * zr + zi * zi <= 4.0:
            zr, zi = zr * zr - zi * zi + cr, 2.0 * zr * zi + ci
            n += 1
        total += n
print(total)
