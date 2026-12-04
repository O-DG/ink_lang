/* Tests the runtime's connection and listener ids (built by tests/net.sh with
   the runtime included): a listener id is never a valid connection id and the
   other way round, and a closed id does not come back after many reuses of
   its slot (the old 24-bit generation wrapped after 2^24 reuses). */
#include "classify_runtime.c"

static int failures;
static void expect(int cond, const char* what) { if (!cond) { printf("handles: %s\n", what); failures++; } }

int main(void) {
  int64_t conn, lst, stale;
  /* an open connection in slot 0 and an open listener in slot 0, same generation */
  ink_conn_used[0] = 1; ink_conn_gen[0] = 5;
  ink_listen_used[0] = 1; ink_listen_gen[0] = 5;
  conn = 0 | (int64_t)5 << 8;
  lst = INK_LISTEN_TAG | 0 | (int64_t)5 << 8;
  expect(ink_net_slot(conn) == 0, "a connection id is accepted as a connection");
  expect(ink_listen_slot(lst) == 0, "a listener id is accepted as a listener");
  expect(ink_net_slot(lst) == -1, "a listener id must not be a connection id");
  expect(ink_listen_slot(conn) == -1, "a connection id must not be a listener id");
  /* a closed id whose generation differs by 2^24 (what a 24-bit counter would wrap to) */
  stale = 0 | (int64_t)(5 + ((int64_t)1 << 24)) << 8;
  expect(ink_net_slot(stale) == -1, "an id 2^24 generations old must stay closed");
  stale = INK_LISTEN_TAG | 0 | (int64_t)(5 + ((int64_t)1 << 24)) << 8;
  expect(ink_listen_slot(stale) == -1, "a listener id 2^24 generations old must stay closed");
  /* the generation counter really has 48 bits */
  ink_conn_gen[0] = ((uint64_t)1 << 40) + 7;
  expect(ink_net_slot(0 | (int64_t)(((int64_t)1 << 40) + 7) << 8) == 0, "48-bit generations are compared in full");
  expect(ink_net_slot(0 | (int64_t)7 << 8) == -1, "the high bits of the generation matter");
  /* negative and out-of-range ids */
  expect(ink_net_slot(-1) == -1 && ink_listen_slot(-1) == -1, "negative ids are rejected");
  expect(ink_net_slot(63 | (int64_t)1 << 8) == -1 && ink_listen_slot(INK_LISTEN_TAG | 9 | (int64_t)1 << 8) == -1, "unused slots are rejected");
  if (failures) { printf("handles: %d failures\n", failures); return 1; }
  printf("handles: ok\n");
  return 0;
}
