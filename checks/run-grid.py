import os
from pathlib import Path
import base64,json,shutil,subprocess,tempfile,urllib.request
with tempfile.TemporaryDirectory() as tmp:
    fixture=Path(tmp).resolve()/'music'
    shutil.copytree('checks/original',fixture)
    with subprocess.Popen(['perl','source/server.pl'],env={**os.environ, "HOME": tmp, "TAGDOCK_NO_OPEN": "1"}, stdout=subprocess.PIPE,text=True) as server:
        try:
            url=server.stdout.readline().strip()
            origin='/'.join(url.split('/')[:3])
            def req(route,data):
                request=urllib.request.Request(url+route,data=json.dumps(data).encode(),headers={'Origin':origin,'Content-Type':'application/json'})
                with urllib.request.urlopen(request) as r: return json.load(r)
            state=req('open',{'folder':str(fixture),'recursive':True})
            rows=req('batch',{'scan':state['scan'],'from':0})['rows']
            a=next(row for row in rows if row['file']=='a.mp3')
            req('write',{'scan':state['scan'],'id':a['id'],'field':'cover','image':base64.b64encode(Path('checks/cover.png').read_bytes()).decode()})
            subprocess.run(['node','checks/grid.cjs',url,str(fixture)],check=True)
        finally: server.terminate()
