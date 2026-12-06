import json, os, shutil, subprocess, tempfile
from pathlib import Path
from urllib.request import Request, urlopen

with tempfile.TemporaryDirectory() as temp:
    root=Path(temp).resolve()
    sample=Path('checks/original/a.mp3')
    for name in ['ok','permission','hardlink','broken','old']:
        shutil.copy(sample,root/(name+'.mp3'))
    (root/'permission.mp3').chmod(0o444)
    os.link(root/'hardlink.mp3',root/'linked.mp3')
    (root/'broken.mp3').write_bytes(b'ID3')
    (root/'old.mp3').write_bytes(b'ID3\x02'+bytes(6)+b'\xff\xfb'+bytes(150))
    p=subprocess.Popen(['perl','build/Tagdock.app/Contents/Resources/server.pl'],env={**os.environ, "HOME": temp, "TAGDOCK_NO_OPEN": "1"}, stdout=subprocess.PIPE,text=True)
    try:
        url=p.stdout.readline().strip()
        def req(route,**data):
            return json.load(urlopen(Request(url+route,json.dumps(data).encode(),headers={'Origin':'/'.join(url.split('/')[:3]),'Content-Type':'application/json'})))
        scan=req('open',folder=temp)['scan']
        rows=req('batch',scan=scan,**{'from':0})['rows']
        by_name={row['file']:row for row in rows}
        for name,reason in [('permission','Schreibberechtigung'),('hardlink','Hardlinks'),('old','ID3v2.2'),('broken','prüfen')]:
            row=by_name[name+'.mp3']
            assert row['readOnly'] and reason in row['lockReason'],row
        assert not by_name['ok.mp3']['readOnly']
        (root/'permission.mp3').chmod(0o644)
        assert not req('details',scan=scan,id=by_name['permission.mp3']['id'])['readOnly']
        print('Read-only reasons and permission refresh verified')
    finally: p.terminate();p.wait()
