"""Real loopback HTTP/SSH Git fixture for the Android emulator. Synthetic keys only."""
import json, os, subprocess, sys, tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

root=Path(tempfile.mkdtemp(prefix='network-',dir='build'))
seed=root/'seed';seed.mkdir();origin=root/'origin.git'
def git(*args):
    return subprocess.run(['git','-c','user.name=Synthetic','-c','user.email=test@example.invalid','-c','commit.gpgSign=false','-c','core.autocrlf=false',*map(str,args)],check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE).stdout
git('-C',seed,'init','-b','main')
(seed/'.gitattributes').write_text('* -text\n',newline='\n');(seed/'a.md').write_text('initial\n',newline='\n')
samples={'lf.md':'A\nB\n','crlf.md':'A\r\nB\r\n','cr.md':'A\rB\r','mixed.md':'A\r\nB\rC\n'}
for name,text in samples.items():(seed/name).write_bytes(text.encode())
git('-C',seed,'add','.');git('-C',seed,'commit','-m','initial');git('clone','--bare',seed,origin)
exec_path=Path(git('--exec-path').decode().strip())
backend=exec_path/('git-http-backend.exe' if os.name=='nt' else 'git-http-backend')
ssh=subprocess.Popen([sys.executable,'test/support/ssh_server.py',str(root),str(origin.resolve())],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
ssh_info=json.loads(ssh.stdout.readline())
phase=0
class Http(BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*args): pass
    def do_GET(self): self.respond()
    def do_POST(self): self.respond()
    def respond(self):
        global phase
        if self.path=='/_test/current':
            value=(seed/'a.md').read_bytes();self.send_response(200);self.send_header('Content-Length',str(len(value)));self.end_headers();self.wfile.write(value);return
        if self.path=='/_test/advance':
            phase+=1;value=f'phase {phase}\n';(seed/'a.md').write_text(value,newline='\n')
            git('-C',seed,'add','a.md');git('-C',seed,'commit','-m',f'phase {phase}');git('-C',seed,'push',str(origin.resolve()),'main')
            self.send_response(200);self.send_header('Content-Length',str(len(value.encode())));self.end_headers();self.wfile.write(value.encode());return
        path,_,query=self.path.partition('?')
        if self.headers.get('Transfer-Encoding','').lower()=='chunked':
            chunks=[]
            while True:
                size=int(self.rfile.readline().split(b';')[0],16)
                if not size:
                    while self.rfile.readline().strip():pass
                    break
                chunks.append(self.rfile.read(size));self.rfile.read(2)
            body=b''.join(chunks)
        else:body=self.rfile.read(int(self.headers.get('Content-Length','0')))
        result=subprocess.run([str(backend)],input=body,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,env={**os.environ,'GIT_PROJECT_ROOT':str(root.resolve()),'GIT_HTTP_EXPORT_ALL':'1','REQUEST_METHOD':self.command,'PATH_INFO':path,'QUERY_STRING':query,'CONTENT_TYPE':self.headers.get('Content-Type',''),'CONTENT_LENGTH':str(len(body))})
        delimiter=b'\r\n\r\n' if b'\r\n\r\n' in result.stdout else b'\n\n'
        header,_,body=result.stdout.partition(delimiter);headers=[];status=200
        for row in header.decode('latin1').splitlines():
            key,_,value=row.partition(':')
            if key.lower()=='status': status=int(value.strip().split()[0])
            else: headers.append((key,value.strip()))
        self.send_response(status)
        for key,value in headers:self.send_header(key,value)
        self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)
server=ThreadingHTTPServer(('127.0.0.1',0),Http)
data={'fixturePid':os.getpid(),'sshPid':ssh.pid,'httpUrl':f'http://10.0.2.2:{server.server_port}/origin.git','control':f'http://10.0.2.2:{server.server_port}/_test/advance','sshUrl':f'ssh://git@10.0.2.2:{ssh_info["port"]}/repository.git','publicKey':(root/'client.pub').read_text(),'privateKey':(root/'client.pem').read_text(),'hostFingerprint':ssh_info['fingerprint']}
fixture=Path('build/network-fixture-emulator.json');fixture.write_text(json.dumps(data));print(str(fixture.resolve()),flush=True)
try:server.serve_forever()
finally:ssh.terminate()
