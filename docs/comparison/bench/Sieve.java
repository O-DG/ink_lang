public class Sieve {
  public static void main(String[] a) {
    int n = 10000000; long count = 0;
    for (int round = 0; round < 5; round++) {
      boolean[] c = new boolean[n]; count = 0;
      for (int i = 2; i < n; i++) if (!c[i]) { count++; for (long j = (long) i * i; j < n; j += i) c[(int) j] = true; }
    }
    System.out.println(count);
  }
}
