#include <stdio.h>
#include <stdlib.h>
int main(void) {
  long long n = 10000000, count = 0;
  for (int round = 0; round < 5; round++) {
    char* c = calloc((size_t)n, 1);
    count = 0;
    for (long long i = 2; i < n; i++)
      if (!c[i]) { count++; for (long long j = i * i; j < n; j += i) c[j] = 1; }
    free(c);
  }
  printf("%lld\n", count);
  return 0;
}
