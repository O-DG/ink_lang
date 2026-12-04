# A slow reader for tests/net.sh: prints its port, then accepts connections and
# reads 2000 bytes every half second through a small receive buffer.
import socket, threading, time

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4096)
srv.bind(('127.0.0.1', 0))
srv.listen(4)
print(srv.getsockname()[1], flush=True)


def drip(conn):
    try:
        while conn.recv(2000):
            time.sleep(0.5)
    except OSError:
        pass
    finally:
        conn.close()


def accept_loop():
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=drip, args=(conn,), daemon=True).start()


threading.Thread(target=accept_loop, daemon=True).start()
threading.Event().wait(60)
