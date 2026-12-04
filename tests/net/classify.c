/* Tests the runtime's classification of non-public addresses (used to refuse
   host names that resolve into the local network). Built by tests/net.sh:
   the runtime is included with INK_USE_NET, then every address below is
   checked against the expected answer. */
#include "classify_runtime.c"
#ifndef _WIN32
#include <arpa/inet.h> /* inet_pton: the runtime itself does not need it (GCC 14 refuses implicit declarations) */
#endif

static int failures;

static void check(const char* text, int want_local) {
  struct sockaddr_storage ss;
  memset(&ss, 0, sizeof ss);
  if (strchr(text, ':')) {
    struct sockaddr_in6* a = (struct sockaddr_in6*)&ss;
    a->sin6_family = AF_INET6;
    if (inet_pton(AF_INET6, text, &a->sin6_addr) != 1) { printf("bad test address %s\n", text); failures++; return; }
  } else {
    struct sockaddr_in* a = (struct sockaddr_in*)&ss;
    a->sin_family = AF_INET;
    if (inet_pton(AF_INET, text, &a->sin_addr) != 1) { printf("bad test address %s\n", text); failures++; return; }
  }
  if (ink_net_local((struct sockaddr*)&ss) != want_local) { printf("%s: expected %s\n", text, want_local ? "local" : "public"); failures++; }
}

int main(void) {
  static const char* const local[] = {
    "0.0.0.0", "0.255.255.255", "10.0.0.1", "10.255.255.255", "100.64.0.0", "100.127.255.255", "127.0.0.1", "127.255.255.255",
    "169.254.0.1", "172.16.0.0", "172.31.255.255", "192.0.0.0", "192.0.0.170", "192.0.2.1", "192.88.99.1", "192.168.0.1",
    "198.18.0.0", "198.19.255.255", "198.51.100.1", "203.0.113.1", "224.0.0.1", "240.0.0.1", "255.255.255.255",
    "::", "::1", "::127.0.0.1", "::ffff:127.0.0.1", "::ffff:10.0.0.1", "::ffff:0:127.0.0.1", "::ffff:0:10.0.0.1",
    "64:ff9b::10.0.0.1", "64:ff9b::127.0.0.1", "64:ff9b:1::1", "2002:a00:1::1", "2002:7f00:1::", "2002:c0a8:101::1",
    "2001:0:4136:e378:8000:63bf:f5ff:fefe", "2001:db8::1", "100::1", "fc00::1", "fd12:3456::1", "fe80::1", "fec0::1", "feff::1", "ff02::1",
  };
  static const char* const public_[] = {
    "1.1.1.1", "8.8.8.8", "9.255.255.255", "11.0.0.0", "100.63.255.255", "100.128.0.0", "126.255.255.255", "128.0.0.0",
    "169.253.255.255", "169.255.0.0", "172.15.255.255", "172.32.0.0", "192.0.1.0", "192.167.255.255", "192.169.0.0",
    "198.17.255.255", "198.20.0.0", "223.255.255.255",
    "2606:4700:4700::1111", "2001:4860:4860::8888", "::ffff:8.8.8.8", "64:ff9b::8.8.8.8", "2002:808:808::1", "2001:1::1", "fbff::1",
  };
  for (size_t i = 0; i < sizeof local / sizeof local[0]; i++) check(local[i], 1);
  for (size_t i = 0; i < sizeof public_ / sizeof public_[0]; i++) check(public_[i], 0);
  if (failures) { printf("classify: %d failures\n", failures); return 1; }
  printf("classify: ok\n");
  return 0;
}
