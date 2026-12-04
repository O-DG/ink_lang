# Drives tests/net/multi.ink: two clients connected at the same time, messages
# interleaved between them, then one client closes while the other stays open.
import os, socket, subprocess, sys

exe = sys.argv[1]
if os.name == 'nt' and not exe.lower().endswith('.exe') and os.path.exists(exe + '.exe'):
    exe += '.exe'
env = dict(os.environ, INK_ALLOW_LISTEN='127.0.0.1:0')
proc = subprocess.Popen([exe], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
first = proc.stdout.readline().decode().strip()
lines = [first]
if first.startswith('port '):
    port = int(first.split()[1])
    a = socket.create_connection(('127.0.0.1', port), timeout=5)
    b = socket.create_connection(('127.0.0.1', port), timeout=5)
    for sock, name, text in [(b, 'b', b'b1'), (a, 'a', b'a1'), (b, 'b', b'b2')]:
        sock.sendall(text)
        lines.append(name + ' got ' + sock.recv(100).decode())
    b.close()
    try:
        out, _ = proc.communicate(timeout=30)
    except subprocess.TimeoutExpired:
        proc.kill()
        out, _ = proc.communicate()
        lines.append('TIMEOUT')
    a.close()
else:
    out, _ = proc.communicate(timeout=30)
lines += out.decode().replace('\r', '').splitlines()
lines.append('exit ' + str(proc.returncode))
print('\n'.join(lines))
