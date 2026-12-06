"""Exercise bulk actions through the bundled Perl server with independent MP3 fixtures."""
import json, shutil, struct, subprocess, tempfile
import os
from pathlib import Path
from urllib.request import Request, urlopen
from urllib.error import HTTPError

def sync(n):
    return bytes((n >> shift) & 127 for shift in (21,14,7,0))

def frame(version, name, content):
    size = sync(len(content)) if version == 4 else struct.pack('>I',len(content))
    return name.encode()+size+b'\0\0'+content

def tag(version, frames):
    parts = b''.join(frame(version,*f) for f in frames)+bytes(512)
    return b'ID3'+bytes([version,0,0])+sync(len(parts))+parts

sample=Path('checks/original/a.mp3').read_bytes()
start=10+sum(c << shift for c,shift in zip(sample[6:10],(21,14,7,0)))
audio=sample[start:-128] if sample[-128:-125]==b'TAG' else sample[start:]
with tempfile.TemporaryDirectory() as td:
    root=Path(td).resolve()/'Musik';root.mkdir()
    originals={}
    for v in (3,4):
        enc=b'\0' if v==3 else b'\3'
        frames=[('TIT2',enc+b'Musik'),('TXXX',enc+b'ELECTRONICFRESH.COM\0promo'),
                ('TXXX',enc+b'HTTP://ELECTRONICFRESH.COM\0retain'),('TXXX',enc+b'Serato Markers2\0cues'),
                ('IPLS',enc+b'Drums\0Anna'),('PCNT',bytes.fromhex('00000009')),
                ('TXXX',enc+b'replaygain_album_gain\0-7.90 dB'),('GEOB',b'\0application/octet-stream\0\0Serato BeatGrid\0data'),('TXXX',enc+b'TraktorRemixer\0Mendo'),('TXXX',enc+b'TraktorRemixer\0promo'),
                ('TXXX',enc+b'Stems analysis\0keep'),('PRIV',b'owner\0\x00\xff\x01'),('TBPM',enc+b'125')]
        path=root/str(v)/'track.mp3';path.parent.mkdir()
        originals[v]=tag(v,frames)+audio
        path.write_bytes(originals[v])
    tail=b'TAG'+b'Titel'.ljust(30,b'\0')+bytes(64)+b'Kommentar'.ljust(28,b'\0')+b'\0\x06\x11'
    assert len(tail)==128
    (root/'legacy.mp3').write_bytes(audio+tail)
    proc=subprocess.Popen(['perl','build/Tagdock.app/Contents/Resources/server.pl'],env={**os.environ, "HOME": td, "TAGDOCK_NO_OPEN": "1"}, stdout=subprocess.PIPE,text=True)
    try:
        url=proc.stdout.readline().strip()
        def req(route,**args):
            r=Request(url+route,json.dumps(args).encode(),headers={'Origin':'/'.join(url.split('/')[:3]),'Content-Type':'application/json'})
            return json.load(urlopen(r))
        opened=req('open',folder=str(root),recursive=True);scan=opened['scan']
        rows=req('batch',scan=scan,**{'from':0})['rows']
        assert len(rows)==3
        def begin(mode,key):
            return req('cleanup-start',scan=scan,keys=[key],mode=mode)['backup']
        def apply(row,backup):
            return req('cleanup-file',scan=scan,id=row['id'],stamp=row['stamp'],backup=backup)['changed']
        def fail(row,backup):
            try: apply(row,backup)
            except HTTPError as e: return str(json.load(e)['error'])
            raise AssertionError('unexpected write')
        group={e['key']:e['group'] for e in rows[0]['inventory']}
        assert group['TXXX/ELECTRONICFRESH.COM']=='Exotisch' and group['TXXX/Serato Markers2']=='Serato'
        assert group['PRIV/owner']=='Gesperrt' and group['field/bpm']=='Standard' and group['field/title']=='Standard'
        assert 'geschützt' in fail(rows[0],begin('remove','TXXX/Serato Markers2'))
        key='TXXX/ELECTRONICFRESH.COM'
        backup=begin('clear',key)
        for row in rows[:2]:
            path=Path(row['path']);v=int(path.parent.name)
            assert apply(row,backup)==1
            assert (Path(backup)/path.relative_to(root)).read_bytes()==originals[v]
            assert 'Vorschau' in fail(row,backup)
            data=path.read_bytes();assert data.endswith(audio) and len(data)==len(originals[v])
            detail=req('details',id=row['id'],scan=scan)
            samples={e['key']:e['sample'] for e in detail['inventory']}
            assert samples[key]=='' and samples['TXXX/HTTP://ELECTRONICFRESH.COM']=='retain'
            assert samples['TXXX/Serato Markers2']=='cues'
        backup=begin('remove',key)
        for row in rows[:2]:
            current=req('details',id=row['id'],scan=scan)
            assert apply(current,backup)==1
            detail=req('details',id=row['id'],scan=scan)
            assert key not in {e['key'] for e in detail['inventory']}
            assert Path(row['path']).read_bytes().endswith(audio)
        keys=['id/IPLS','id/PCNT','TXXX/replaygain_album_gain']
        backup=req('cleanup-start',scan=scan,keys=keys,mode='remove')['backup']
        for row in rows[:2]:
            current=req('details',id=row['id'],scan=scan)
            types={e['key']:e['group'] for e in current['inventory']}
            assert [types[k] for k in keys]==['Standard','Standard','Exotisch']
            assert apply(current,backup)==1
            remaining={e['key']:e['group'] for e in req('details',id=row['id'],scan=scan)['inventory']}
            assert all(k not in remaining for k in keys)
            assert remaining['GEOB/Serato BeatGrid']=='Serato' and remaining['TXXX/Serato Markers2']=='Serato'
            assert remaining['TXXX/Stems analysis']=='Gesperrt'
            assert Path(row['path']).read_bytes().endswith(audio)
        key='TXXX/TraktorRemixer'
        filtered=req('cleanup-start',scan=scan,keys=[key],filters={key:'promo'},mode='remove')['backup']
        for row in rows[:2]:
            current=req('details',id=row['id'],scan=scan)
            assert apply(current,filtered)==1
            after=req('details',id=row['id'],scan=scan)
            item=next(e for e in after['inventory'] if e['key']==key)
            assert item['values']==['Mendo'] and item['group']=='Exotisch'
        assert apply(rows[-1],begin('remove','field/comment'))==1
        assert (root/'legacy.mp3').read_bytes()==audio+tail[:97]+bytes(28)+tail[125:]
        assert req('open',folder=str(root),recursive=True)['total']==3
        print('Passed: v2.3/v2.4 clear and remove, exact descriptor, protected frames, audio and backup bytes, stale preview, ID3v1 track and backup exclusion.')
    finally: proc.terminate();proc.wait()
