# Runs the server test program given as argv[1]: reads the port it prints,
# connects as a client, and prints everything the program wrote.
import os, socket, subprocess, sys

env = dict(os.environ, INK_ALLOW_LISTEN='127.0.0.1:0,localhost:0,192.0.2.1:0')
exe = sys.argv[1]
if os.name == 'nt' and not exe.lower().endswith('.exe') and os.path.exists(exe + '.exe'):
    exe += '.exe'  # a C compiler on Windows adds the extension
proc = subprocess.Popen([exe], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
first = proc.stdout.readline().decode().strip()
lines = [first]
if first.startswith('port '):
    port = int(first.split()[1])
    with socket.create_connection(('127.0.0.1', port), timeout=5) as s:
        s.sendall(b'hello server\n')
        reply = s.recv(1000)
    lines.append('client got: ' + reply.decode().strip())
try:
    out, _ = proc.communicate(timeout=30)
except subprocess.TimeoutExpired:
    proc.kill()
    out, _ = proc.communicate()
    lines.append('TIMEOUT')
lines += out.decode().replace('\r', '').splitlines()
lines.append('exit ' + str(proc.returncode))
print('\n'.join(lines))
