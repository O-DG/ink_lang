import java.util.HashMap;
public class Words {
  public static void main(String[] a) {
    HashMap<String, Long> counts = new HashMap<>(); long x = 42;
    for (int i = 0; i < 2000000; i++) { x = x * 48271 % 2147483647; String w = "w" + (x % 5000); counts.merge(w, 1L, Long::sum); }
    long most = 0; for (long v : counts.values()) most = Math.max(most, v);
    System.out.println(counts.size() + " " + most);
  }
}
