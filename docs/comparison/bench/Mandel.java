public class Mandel {
  public static void main(String[] a) {
    int size = 1200; long total = 0;
    for (int py = 0; py < size; py++) {
      double ci = (double) py / size * 3.0 - 1.5;
      for (int px = 0; px < size; px++) {
        double cr = (double) px / size * 3.0 - 2.0, zr = 0, zi = 0; int n = 0;
        while (n < 200 && zr * zr + zi * zi <= 4.0) { double t = zr * zr - zi * zi + cr; zi = 2.0 * zr * zi + ci; zr = t; n++; }
        total += n;
      }
    }
    System.out.println(total);
  }
}
