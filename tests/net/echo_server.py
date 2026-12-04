# Echo server for tests/net.sh: prints its port, echoes everything it receives,
# except that the exact message b"quiet" gets no answer. Exits after 60 seconds.
import socket, sys, threading

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.bind(('127.0.0.1', 0))
srv.listen(8)
print(srv.getsockname()[1], flush=True)


def serve(conn):
    try:
        while True:
            data = conn.recv(65536)
            if not data:
                break
            if data == b'quiet':
                continue
            conn.sendall(data)
    except OSError:
        pass
    finally:
        conn.close()


def accept_loop():
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=serve, args=(conn,), daemon=True).start()


threading.Thread(target=accept_loop, daemon=True).start()
threading.Event().wait(60)
