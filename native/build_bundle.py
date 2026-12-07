"""Build the small Apple Silicon AppKit/WebKit host, using the macOS arm64 ABI."""
from pathlib import Path
import hashlib, plistlib, shutil, struct, uuid, zipfile

root = Path('build/Tagdock.app')
contents = root/'Contents'
if root.exists():
    shutil.rmtree(root)
(contents/'MacOS').mkdir(parents=True)
shutil.copytree('source',contents/'Resources')
shutil.copy2('assets/Tagdock.icns',contents/'Resources/Tagdock.icns')
shutil.copy2('assets/Info.plist',contents/'Info.plist')
P = lambda *a: struct.pack('<'+'I'*len(a), *a)
Q = lambda *a: struct.pack('<'+'Q'*len(a), *a)
BE = lambda *a: struct.pack('>'+'I'*len(a), *a)
align = lambda x,n: (x+n-1)//n*n
code = bytearray()
data = {}
strings = {}
imports = {}
labels = {}
fixups = []
def emit(n): code.extend(P(n))
def label(name): labels[name] = len(code)
def literal(s):
    strings.setdefault(s,0)
    return ('string',s)
def slot(s):
    data.setdefault(s,0)
    return ('data',s)
def addr(reg, dest):
    fixups.append((len(code),'address',reg,dest))
    emit(0); emit(0)
def mov(dst,src): emit(0xaa0003e0 | src<<16 | dst)
def num(r,v): emit(0xd2800000 | ((v&65535)<<5) | r)
def load(r,base,offset=0): emit(0xf9400000 | (offset//8)<<10 | base<<5 | r)
def store(r,base,offset=0): emit(0xf9000000 | (offset//8)<<10 | base<<5 | r)
def symbol(name):
    imports.setdefault(name,0)
    addr(16,('import',name));load(16,16);emit(0xd63f0200)
def jump(target, op='b'):
    if op=='ne1': emit(0xf100041f) # cmp x0,#1
    fixups.append((len(code),op,0,('label',target)));emit(0)
def start(name):
    label(name)
    emit(0xa9bf7bfd);emit(0x910003fd);emit(0xd10203ff) # 128 local bytes
    for r in range(8):store(r,31,r*8)
def end():
    emit(0x910203ff);emit(0xa8c17bfd);emit(0xd65f03c0)
def keep(key):
    addr(15,slot(key));store(0,15)
def arg(r,v):
    if isinstance(v,int): num(r,v)
    elif isinstance(v,tuple): addr(r,v)
    elif v.startswith('%'): load(r,31,int(v[1:])*8)
    else: addr(r,slot(v));load(r,r)
def cls(name):
    addr(0,literal(name));symbol('_objc_getClass')
def sel(name):
    addr(0,literal(name));symbol('_sel_registerName')
def msg(receiver,selector,*args,save=None):
    sel(selector);mov(1,0)
    if receiver.startswith('@'):
        store(1,31,120);cls(receiver[1:]);load(1,31,120)
    else:arg(0,receiver)
    for i,v in enumerate(args):arg(i+2,v)
    symbol('_objc_msgSend')
    if save:keep(save)
def ns(s):
    key='str.'+s
    msg('@NSString','stringWithUTF8String:',literal(s),save=key)
    return key
def new(name,key):msg('@'+name,'new',save=key)
def boolret(v):num(0,v);end()
def method(selector,func,sig):
    sel(selector);mov(1,0);arg(0,'delegateClass')
    addr(2,('label',func));addr(3,literal(sig));symbol('_class_addMethod')
def callblock(slotnum,value):
    arg(0,'%'+str(slotnum));arg(1,value);load(16,0,16);emit(0xd63f0200)
start('main')
symbol('_objc_autoreleasePoolPush');keep('pool')
msg('@NSApplication','sharedApplication',save='app')
cls('NSObject');addr(1,literal('TagdockWindowDelegate'));num(2,0)
symbol('_objc_allocateClassPair');keep('delegateClass')
for s,f,t in [
 ('applicationDidFinishLaunching:','launch','v@:@'),('windowShouldClose:','close','B@:@'),
 ('applicationShouldTerminate:','close','Q@:@'),('tick:','tick','v@:@'),
 ('userContentController:didReceiveScriptMessage:','folder','v@:@@'),
 ('webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:','cover','v@:@@@@?'),
 ('webView:decidePolicyForNavigationAction:decisionHandler:','policy','v@:@@@?'),
 ('webView:didFinishNavigation:','ready','v@:@@'),
 ('applicationShouldHandleReopen:hasVisibleWindows:','reopen','B@:@B')]:
    method(s,f,t)
arg(0,'delegateClass');symbol('_objc_registerClassPair')
msg('delegateClass','new',save='delegate')
msg('app','setDelegate:','delegate');msg('app','setActivationPolicy:',0)
msg('app','run');arg(0,'pool');symbol('_objc_autoreleasePoolPop');boolret(0)
start('launch')
new('NSMenu','menubar')
for title,items in [('Tagdock',[('Tagdock beenden','terminate:','q')]),('Bearbeiten',[('Widerrufen','undo:','z'),('Ausschneiden','cut:','x'),('Kopieren','copy:','c'),('Einsetzen','paste:','v'),('Alles auswählen','selectAll:','a')])]:
    new('NSMenuItem','menuItem');msg('menubar','addItem:','menuItem')
    msg('@NSMenu','alloc',save='menu');msg('menu','initWithTitle:',ns(title),save='menu')
    for title,action,key in items:
        sel(action);keep('action')
        msg('menu','addItemWithTitle:action:keyEquivalent:',ns(title),'action',ns(key))
    msg('menuItem','setSubmenu:','menu')
msg('app','setMainMenu:','menubar')
def rect():
    for i,n in enumerate((0,0,1250,775)):
        num(9,n);emit(0x9e620000 | 9<<5 | i) # scvtf dN,x9
def rectmsg(obj,name,*args,save):
    sel(name);mov(1,0);arg(0,obj)
    for i,v in enumerate(args):arg(i+2,v)
    rect();symbol('_objc_msgSend');keep(save)
msg('@NSWindow','alloc',save='win')
rectmsg('win','initWithContentRect:styleMask:backing:defer:',15,2,0,save='win')
msg('win','setTitle:',ns('Tagdock'));msg('win','center')
msg('win','setFrameAutosaveName:',ns('Tagdock'))
msg('win','setDelegate:','delegate')
new('WKWebViewConfiguration','config')
msg('config','userContentController',save='controller')
msg('controller','addScriptMessageHandler:name:','delegate',ns('chooseMusicFolder'))
msg('@WKWebView','alloc',save='web')
rectmsg('web','initWithFrame:configuration:','config',save='web')
msg('web','setNavigationDelegate:','delegate');msg('web','setUIDelegate:','delegate')
msg('win','setContentView:','web');msg('win','makeKeyAndOrderFront:',0);msg('app','activateIgnoringOtherApps:',1)
new('NSTask','task')
msg('task','setLaunchPath:',ns('/usr/bin/perl'))
msg('@NSBundle','mainBundle',save='bundle');msg('bundle','resourcePath',save='resources')
msg('resources','stringByAppendingPathComponent:',ns('server.pl'),save='script')
msg('@NSArray','arrayWithObject:','script',save='args');msg('task','setArguments:','args')
msg('@NSProcessInfo','processInfo',save='process');msg('process','environment',save='env');msg('env','mutableCopy',save='env')
msg('env','setObject:forKey:',ns('1'),ns('TAGDOCK_NO_OPEN'))
msg('@NSLocale','preferredLanguages',save='languages');msg('languages','firstObject',save='language')
jump('skipLanguage','cbz');msg('env','setObject:forKey:','language',ns('TAGDOCK_SYSTEM_LANGUAGE'))
label('skipLanguage');msg('task','setEnvironment:','env')
msg('@NSPipe','pipe',save='pipe');msg('task','setStandardOutput:','pipe')
msg('task','launchAndReturnError:',0);jump('bad','cbz')
msg('pipe','fileHandleForReading',save='fh');msg('fh','availableData',save='bytes')
msg('@NSString','alloc',save='line');msg('line','initWithData:encoding:','bytes',4,save='line')
msg('@NSCharacterSet','whitespaceAndNewlineCharacterSet',save='whitespace')
msg('line','stringByTrimmingCharactersInSet:','whitespace',save='urlString')
msg('urlString','hasPrefix:',ns('http://127.0.0.1:'));jump('bad','cbz')
msg('urlString','copy',save='urlString')
msg('@NSURL','URLWithString:','urlString',save='url');msg('@NSURLRequest','requestWithURL:','url',save='request')
msg('web','loadRequest:','request')
sel('tick:');keep('tickSel')
# Time interval is passed in d0, all other parameters in x2..x5.
sel('scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:');store(0,31,120)
cls('NSTimer');load(1,31,120);arg(2,'delegate');arg(3,'tickSel');num(4,0);num(5,1)
num(9,1);emit(0x9e620120);symbol('_objc_msgSend');end()
label('bad')
new('NSAlert','alert');msg('alert','setMessageText:',ns('Der lokale Tagdock-Dienst konnte nicht gestartet werden.'));msg('alert','runModal')
msg('task','isRunning');jump('badexit','cbz');msg('task','terminate')
label('badexit');num(0,1);symbol('_exit')
start('ready');num(0,1);keep('ready');end()
start('reopen');msg('win','makeKeyAndOrderFront:',0);boolret(1)
start('close')
msg('task','isRunning');jump('allowClose','cbz')
arg(0,'ready');jump('stopServer','cbz')
msg('web','evaluateJavaScript:completionHandler:',ns('void quitTagdock()'),0);boolret(0)
label('stopServer');msg('task','terminate');boolret(0)
label('allowClose');boolret(1)
start('tick');msg('task','isRunning');jump('tickDone','cbnz');msg('app','terminate:',0)
label('tickDone');end()
start('policy')
msg('%3','request',save='navreq');msg('navreq','URL',save='navurl');msg('navurl','absoluteString',save='nstr')
msg('nstr','hasPrefix:','urlString');store(0,31,64);callblock(4,'%8');end()
start('cover')
msg('@NSOpenPanel','openPanel',save='panel');msg('panel','runModal')
jump('coverCancel','ne1');msg('panel','URLs',save='urls');callblock(5,'urls');end()
label('coverCancel');callblock(5,0);end()
start('folder')
msg('%3','frameInfo',save='frame');msg('frame','isMainFrame');jump('folderDone','cbz')
msg('@NSOpenPanel','openPanel',save='panel');msg('panel','setCanChooseDirectories:',1);msg('panel','setCanChooseFiles:',0)
msg('panel','runModal');jump('folderDone','ne1')
msg('panel','URL',save='chosen');msg('chosen','path',save='path')
msg('@NSDictionary','dictionaryWithObject:forKey:','path',ns('path'),save='params')
msg('@WKContentWorld','pageWorld',save='world')
msg('web','callAsyncJavaScript:arguments:inFrame:inContentWorld:completionHandler:',ns('return await startImport({folder:path})'),'params',0,'world',0)
label('folderDone');end()

page=16384
base=0x100000000
textoff=4096
textend=textoff+len(code)
cstrings=bytearray()
for s in strings:
    strings[s]=textend+len(cstrings);cstrings.extend(s.encode()+b'\0')
dataoff=align(textend+len(cstrings),page)
for i,k in enumerate(imports): imports[k]=dataoff+8*i
for i,k in enumerate(data): data[k]=dataoff+8*(len(imports)+i)
linkoff=dataoff+page
assert len(data)*8+len(imports)*8<=page
for pos,op,r,(kind,key) in fixups:
    pc=textoff+pos
    dst={'label':lambda:textoff+labels[key],'import':lambda:imports[key],'data':lambda:data[key],'string':lambda:strings[key]}[kind]()
    if op=='address':
        imm=((dst>>12)-(pc>>12))&0x1fffff
        code[pos:pos+8]=P(0x90000000|((imm&3)<<29)|((imm>>2)<<5)|r,0x91000000|((dst&4095)<<10)|(r<<5)|r)
    else:
        delta=(dst-pc)//4
        ins=(0x14000000|(delta&0x3ffffff)) if op=='b' else ({'cbz':0xb4000000,'cbnz':0xb5000000,'ne1':0x54000001}[op]|((delta&0x7ffff)<<5))
        code[pos:pos+4]=P(ins)
def name16(s): return s.encode().ljust(16,b'\0')
def lc(t,p):
    n=align(8+len(p),8)
    return P(t,n)+p.ljust(n-8,b'\0')
def section(name,seg,off,size,flags,a=3,ind=0):
    return name16(name)+name16(seg)+Q(base+off,size)+P(off,a,0,0,flags,ind,0,0)
def segment(name,vm,vs,off,fs,prot,sects=()):
    return lc(0x19,name16(name)+Q(vm,vs,off,fs)+P(prot,prot,len(sects),0)+b''.join(sects))
def uleb(n):
    b=b''
    while n>=128: b+=bytes([(n&127)|128]);n>>=7
    return b+bytes([n])
bind=bytearray()
names=b'\0'
sym=b''
for i,k in enumerate(imports):
    ordinal=2 if k.startswith('_objc') or k.startswith('_sel_') or k.startswith('_class_') else 1
    bind+=bytes([0x10|ordinal,0x40])+k.encode()+b'\0'+bytes([0x51,0x72])+uleb(i*8)+b'\x90'
    sym+=struct.pack('<IBBHQ',len(names),1,0,ordinal<<8,0)
    names+=k.encode()+b'\0'
bind+=b'\0'
link=bytearray()
def append(buf,n=8):
    link.extend(bytes(align(len(link),n)-len(link)));off=linkoff+len(link);link.extend(buf);return off
bindOff=append(bind); symOff=append(sym); indOff=append(P(*range(len(imports)))); strOff=append(names)
sigOff=append(b'',16)
# Seal resources and Info.plist in an ad-hoc SHA-256 CodeDirectory.
info=plistlib.loads((contents/'Info.plist').read_bytes())
(contents/'Info.plist').write_bytes(plistlib.dumps(info))
resourcefiles={str(p.relative_to(contents)):p.read_bytes() for p in (contents/'Resources').rglob('*') if p.is_file()}
seal=plistlib.dumps({'files':{k:hashlib.sha1(v).digest() for k,v in resourcefiles.items()},
 'files2':{k:{'hash':hashlib.sha1(v).digest(),'hash2':hashlib.sha256(v).digest()} for k,v in resourcefiles.items()},
 'rules':{'^Resources/':True},'rules2':{'^.*':True,'^Info\\.plist$':{'omit':True,'weight':20},'^PkgInfo$':{'omit':True,'weight':20}}})
(contents/'_CodeSignature').mkdir(exist_ok=True);(contents/'_CodeSignature/CodeResources').write_bytes(seal)
ident=info['CFBundleIdentifier'].encode()+b'\0'; npages=align(sigOff,4096)//4096
hashOff=88+len(ident)+96
cdSize=hashOff+32*npages
sigSize=20+cdSize
segments=[
 segment('__PAGEZERO',0,base,0,0,0),
 segment('__TEXT',base,dataoff,0,dataoff,5,(
 section('__text','__TEXT',textoff,len(code),0x80000400,2),
 section('__cstring','__TEXT',textend,len(cstrings),2,0))),
 segment('__DATA',base+dataoff,page,dataoff,page,3,(
 section('__nl_symbol_ptr','__DATA',dataoff,len(imports)*8,6),
 section('__data','__DATA',dataoff+len(imports)*8,len(data)*8,0))),
 segment('__LINKEDIT',base+linkoff,align(sigOff+sigSize-linkoff,page),linkoff,sigOff+sigSize-linkoff,1)]
commands=segments+[
 lc(0x80000022,P(0,0,bindOff,len(bind),0,0,0,0,0,0)),
 lc(2,P(symOff,len(imports),strOff,len(names))),
 lc(0xb,P(0,0,0,0,0,len(imports),0,0,0,0,0,0,indOff,len(imports),0,0,0,0)),
 lc(0xe,P(12)+b'/usr/lib/dyld\0'),lc(0x1b,uuid.uuid4().bytes),
 lc(0x32,P(1,12<<16,12<<16,0)),lc(0x80000028,Q(textoff,0))]
for path in ['/usr/lib/libSystem.B.dylib','/usr/lib/libobjc.A.dylib']+['/System/Library/Frameworks/'+n+'.framework/Versions/'+('C' if n in ('Foundation','AppKit') else 'A')+'/'+n for n in ['Foundation','AppKit','WebKit']]:
    commands.append(lc(0xc,P(24,2,0x10000,0x10000)+path.encode()+b'\0'))
commands.append(lc(0x1d,P(sigOff,sigSize)))
commandsBlob=b''.join(commands)
header=P(0xfeedfacf,0x100000c,0,2,len(commands),len(commandsBlob),0x200085,0)+commandsBlob
assert len(header)<=textoff
image=(header.ljust(textoff,b'\0')+code+cstrings).ljust(linkoff,b'\0')+link
assert len(image)==sigOff
sha=lambda b:hashlib.sha256(b).digest()
cd=BE(0xfade0c02,cdSize,0x20400,2,hashOff,88,3,npages,sigOff)+bytes([32,2,0,12])+BE(0,0,0,0)+struct.pack('>QQQQ',0,0,dataoff,1)+ident
assert len(cd)==88+len(ident)
cd+=sha(seal)+bytes(32)+sha((contents/'Info.plist').read_bytes())+b''.join(sha(image[i:i+4096]) for i in range(0,sigOff,4096))
assert len(cd)==cdSize
binary=contents/'MacOS/Tagdock';binary.write_bytes(image+BE(0xfade0cc0,sigSize,1,0,20)+cd);binary.chmod(0o755)
with zipfile.ZipFile('Tagdock-Mac.zip','w',zipfile.ZIP_DEFLATED) as z:
    for p in sorted(root.rglob('*')):
        if p.is_file():z.write(p,p.relative_to(root.parent))
