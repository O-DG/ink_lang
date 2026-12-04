/* a hand-written hash table: C has no map in its standard library */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define SLOTS 16384
static char keys[SLOTS][16];
static long long vals[SLOTS];
static unsigned hash(const char* s) { unsigned h = 2166136261u; while (*s) h = (h ^ (unsigned char)*s++) * 16777619u; return h; }
int main(void) {
  long long x = 42, distinct = 0, most = 0;
  char w[16];
  for (int i = 0; i < 2000000; i++) {
    x = x * 48271 % 2147483647;
    snprintf(w, sizeof w, "w%lld", x % 5000);
    unsigned h = hash(w) & (SLOTS - 1);
    while (keys[h][0] && strcmp(keys[h], w) != 0) h = (h + 1) & (SLOTS - 1);
    if (!keys[h][0]) { strcpy(keys[h], w); distinct++; }
    vals[h]++;
  }
  for (int i = 0; i < SLOTS; i++) if (vals[i] > most) most = vals[i];
  printf("%lld %lld\n", distinct, most);
  return 0;
}
