"""Loopback-only SSH upload-pack fixture; never uses a user's SSH configuration."""
import base64, hashlib, json, os, shlex, socket, subprocess, sys, threading
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'build/test-tools'))
import paramiko

root, repository = map(Path, sys.argv[1:3])
host = paramiko.RSAKey.generate(2048)
client = paramiko.RSAKey.generate(2048)
client.write_private_key_file(str(root / 'client.pem'))
(root / 'client.pub').write_text(f'{client.get_name()} {client.get_base64()}\n')

class Server(paramiko.ServerInterface):
    def check_auth_publickey(self, username, key):
        return paramiko.AUTH_SUCCESSFUL if username == 'git' and key == client else paramiko.AUTH_FAILED
    def get_allowed_auths(self, username): return 'publickey'
    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_SUCCEEDED if kind == 'session' else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED
    def check_channel_exec_request(self, channel, command):
        try: parts = shlex.split(command.decode())
        except Exception: return False
        if parts not in (['git-upload-pack', '/repository.git'], ['git-upload-pack', 'repository.git']): return False
        def serve():
            process = subprocess.Popen(['git', 'upload-pack', str(repository)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            def receive():
                try:
                    while True:
                        data = channel.recv(32768)
                        if not data: break
                        process.stdin.write(data); process.stdin.flush()
                except (OSError, EOFError): pass
                finally:
                    try: process.stdin.close()
                    except OSError: pass
            threading.Thread(target=receive, daemon=True).start()
            try:
                while True:
                    data = os.read(process.stdout.fileno(), 32768)
                    if not data: break
                    channel.sendall(data)
                channel.send_exit_status(process.wait())
            except (OSError, EOFError): process.kill()
            finally: channel.close()
        threading.Thread(target=serve, daemon=True).start()
        return True

listener = socket.socket(); listener.bind(('127.0.0.1', 0)); listener.listen(8)
print(json.dumps({'port': listener.getsockname()[1], 'fingerprint': 'SHA256:' + base64.b64encode(hashlib.sha256(host.asbytes()).digest()).decode().rstrip('=')}), flush=True)
def connect(sock):
    transport = paramiko.Transport(sock)
    transport.add_server_key(host)
    try:
        transport.start_server(server=Server())
        while transport.is_active():
            channel = transport.accept(1)
            if channel is not None:
                while not channel.closed and transport.is_active(): threading.Event().wait(.05)
    except Exception: pass
    finally: transport.close()
while True:
    sock, _ = listener.accept()
    threading.Thread(target=connect, args=(sock,), daemon=True).start()
