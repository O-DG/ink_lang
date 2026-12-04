counts = {}
x = 42
for i in range(2000000):
    x = x * 48271 % 2147483647
    w = "w" + str(x % 5000)
    counts[w] = counts.get(w, 0) + 1
print(len(counts), max(counts.values()))
