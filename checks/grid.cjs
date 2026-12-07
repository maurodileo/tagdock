const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const path = require('node:path');

// Minimal DOM for exercising focus, event dispatch and DOM updates against the local MP3 backend.
let document;
class Element {
  constructor(tagName) {
    this.tagName = tagName.toUpperCase();
    this.children = [];
    this.parentElement = null;
    this.dataset = {};
    this.attributes = {};
    this.style = {};
    this.value = '';
    this.contents = '';
    this.listeners = {};
    this.className = '';
    this.classList = {
      contains: key => this.className.split(' ').includes(key),
      toggle: (key, force) => {
        const classes = new Set(this.className.split(' ').filter(Boolean));
        if (force ?? !classes.has(key)) classes.add(key);
        else classes.delete(key);
        this.className = [...classes].join(' ');
      },
      add: key => this.classList.toggle(key, true),
      remove: key => this.classList.toggle(key, false)
    };
  }
  get cells() { return this.children; }
  get firstElementChild() { return this.children[0]; }
  get textContent() { return this.contents + this.children.map(node => node.textContent).join(''); }
  set textContent(text) { this.replaceChildren(); this.contents = String(text); }
  get src() { return this.getAttribute('src'); }
  set src(value) { this.setAttribute('src', value); }
  append(...items) {
    for (const item of items) {
      if (typeof item === 'string') { this.contents += item; continue; }
      if (item.tagName === '#FRAGMENT') { this.append(...item.children); continue; }
      this.children.push(item);
      item.parentElement = this;
    }
  }
  replaceChildren(...items) {
    if (this.children.some(child => child.contains(document.activeElement))) document.activeElement.blur();
    for (const child of this.children) child.parentElement = null;
    this.children = [];
    this.contents = '';
    this.append(...items);
  }
  contains(el) { return Boolean(el && (el === this || this.children.some(child => child.contains(el)))); }
  addEventListener(type, cb) { (this.listeners[type] ||= []).push(cb); }
  emit(type, props = {}, bubbles = true) {
    const event = {target:this, preventDefault() { this.defaultPrevented = true; }, stopPropagation() { this.propagationStopped = true; }, ...props};
    const listeners = [this];
    if (bubbles) for (let node = this.parentElement; node; node = node.parentElement) listeners.push(node);
    for (const node of listeners) {
      for (const callback of node.listeners[type] || []) callback(event);
      if (event.propagationStopped) break;
    }
    return event;
  }
  dispatchEvent(event) { return !this.emit(event.type, {}, false).defaultPrevented; }
  focus() {
    if (document.activeElement === this) return;
    document.activeElement?.blur();
    document.activeElement = this;
  }
  blur() {
    if (document.activeElement !== this) return;
    document.activeElement = document.body;
    this.emit('blur', {}, false);
    this.emit('focusout');
  }
  setSelectionRange(start,end) { this.selectionStart=start; this.selectionEnd=end; }
  scrollIntoView() {}
  showModal() { this.open=true; }
  close() { this.open=false; }
  setAttribute(key, val) { this.attributes[key] = String(val); }
  getAttribute(key) { return this.attributes[key] ?? null; }
  removeAttribute(key) { delete this.attributes[key]; }
  closest(tag) { return this.tagName === tag.toUpperCase() ? this : this.parentElement?.closest(tag); }
  querySelector(selector) {
    const match = selector.match(/^tr\[data-id="(\d+)"\]$/);
    if (match) return this.children.find(child => String(child.dataset.id) === match[1]);
    throw Error('Unsupported selector ' + selector);
  }
}
const html = fs.readFileSync('source/index.html', 'utf8');
const root = new Element('document');
document = {
  body: new Element('body'),
  documentElement: new Element('html'),
  querySelectorAll: () => [],
  activeElement: null,
  createElement: tag => new Element(tag),
  createDocumentFragment: () => new Element('#fragment'),
  addEventListener: (...args) => root.addEventListener(...args),
  getElementById(id) {
    function find(node) {
      if (node.id === id) return node;
      for (const child of node.children) {
        const result = find(child);
        if (result) return result;
      }
    }
    return find(root);
  }
};
root.append(document.body);
for (const match of html.matchAll(/<([a-z][a-z0-9]*)\b[^>]*\bid="([^"]+)"/gi)) {
  const node = new Element(match[1]);
  node.id = match[2];
  document.body.append(node);
}
const $ = document.getElementById;
$('table-wrap').append($('headers'), $('rows'));
document.activeElement = document.body;
const url = new URL(process.argv[2]);
// Use one request per connection against the single-process loopback server.
function realFetch(resource, init = {}) {
  const headers = { ...init.headers, Origin: url.origin };
  if (init.body) headers['Content-Length'] = Buffer.byteLength(init.body);
  return new Promise((resolve, reject) => {
    const req = require('node:http').request(new URL(resource, url), {
      method: init.method || 'GET', headers, agent: false
    }, res => {
      const chunks = [];
      res.on('error', reject);
      res.on('data', chunk => chunks.push(chunk));
      res.on('end', () => resolve(new Response(Buffer.concat(chunks), {
        status: res.statusCode, headers: res.headers
      })));
    });
    req.on('error', reject);
    req.end(init.body);
  });
}
const context = vm.createContext({ Event, navigator:{language:'de-CH'}, window:{addEventListener(){}}, requestAnimationFrame:setTimeout, document, localStorage:{getItem:() => null, setItem() {}}, setTimeout, fetch:realFetch });
const run = code => vm.runInContext(code, context);

(async () => {
  run(fs.readFileSync('source/i18n.js', 'utf8'));
  run(fs.readFileSync('source/app.js', 'utf8'));
  for (let i=0; i<1000 && !run('fields.length'); i++) await new Promise(resolve => setTimeout(resolve, 10));
  assert.ok(run('fields.length'), $('status').textContent);
  for (let i=0; i<1000 && !$('rows').children.length; i++) await new Promise(resolve => setTimeout(resolve, 10));
  let releaseBatch, expectBatch;
  const waitingForBatch = new Promise(resolve => expectBatch = resolve);
  const batchGate = new Promise(resolve => releaseBatch = resolve);
  context.fetch = async (resource, init) => {
    if (resource === 'batch') {
      expectBatch();
      await batchGate;
    }
    return realFetch(resource, init);
  };
  const importing = run(`startImport({folder:${JSON.stringify(path.resolve(process.argv[3]))}})`);
  await waitingForBatch;
  assert.equal($('table-wrap').hidden, true);
  assert.equal($('loading').hidden, false);
  releaseBatch();
  await importing;
  context.fetch = realFetch;
  assert.ok($('rows').children.length, $('status').textContent);
  function cell(row, key) { return $('rows').children[row].children.find(td => td.dataset.field === key); }
  function click(el) {
    if (run('gridEdit') && el.classList.contains('editable')) el.focus();
    el.emit('click');
  }
  function press(key, modifiers) {
    return document.activeElement.emit('keydown', { key, ...modifiers });
  }
  function editing(key) {
    assert.equal(run('gridEdit.key'), key);
    return run('gridEdit.input');
  }
  assert.equal(cell(0,'genre').textContent, 'Techno');
  assert.equal($('table-wrap').hidden, false);
  assert.equal($('loading').hidden, true);
  $('settings-open').emit('click');
  assert.ok($('settings-dialog').open);
  $('language-setting').value = 'en';
  $('language-setting').emit('change');
  await run('preferenceQueue');
  assert.equal(document.documentElement.lang, 'en');
  assert.ok($('headers').firstElementChild.children.some(th => th.firstElementChild.textContent === 'Artist'));
  assert.equal((await run("request('config')")).preferences['tagdock-language'], 'en');
  run("systemLanguage = 'fr-CH'; setLanguage('system')");
  assert.equal(document.documentElement.lang, 'en');
  run("systemLanguage = 'de-CH'; setLanguage('system')");
  assert.equal(document.documentElement.lang, 'de-CH');
  $('settings-close').emit('click');
  $('help-open').emit('click');
  assert.ok($('help-dialog').open);
  assert.equal($('help-version').textContent, '1.0.3');
  const helpDialog = $('help-dialog');
  helpDialog.getBoundingClientRect = () => ({left:100,top:100,right:600,bottom:600});
  root.emit('pointerdown', {target:helpDialog,button:0,clientX:110,clientY:110});
  root.emit('click', {target:helpDialog,clientX:10,clientY:10});
  assert.ok(helpDialog.open, 'A drag from inside must keep the dialog open');
  root.emit('pointerdown', {target:helpDialog,button:0,clientX:10,clientY:10});
  root.emit('click', {target:helpDialog,clientX:10,clientY:10});
  assert.equal(helpDialog.open, false, 'Clicking the backdrop closes help');
  $('help-open').emit('click');
  $('help-close').emit('click');
  assert.equal(helpDialog.open, false);
  run("rows.set(9999,{id:9999,file:'Example.wav',path:'/music/Example.wav',fileFormat:'WAV',readOnly:true,values:{}});renderTable(true)");
  const wavTitle = run("findCell({id:9999,key:'title'})");
  assert.equal(wavTitle.textContent, 'Example.wav');
  $('mp3-only').checked = true;
  $('mp3-only').emit('change');
  await run('preferenceQueue');
  assert.equal(run("findCell({id:9999,key:'title'})"), null);
  assert.equal((await run("request('config')")).preferences['tagdock-mp3-only'], true);
  $('mp3-only').checked = false;
  $('mp3-only').emit('change');
  assert.equal(run("findCell({id:9999,key:'title'})").textContent, 'Example.wav');
  run('rows.delete(9999);renderTable(true)');
  context.fetch = (resource, init) => resource === 'update-check'
    ? Promise.resolve(new Response(JSON.stringify({version:'1.0.10',canInstall:1})))
    : realFetch(resource, init);
  await run("checkForUpdate()");
  assert.equal($('update-open').hidden, false);
  $('update-open').emit('click');
  assert.ok($('update-dialog').open);
  assert.ok($('update-version').textContent.endsWith('1.0.10'));
  assert.equal($('update-install').hidden, false);
  $('update-close').emit('click');
  context.fetch = realFetch;
  await run("checkForUpdate()");
  assert.equal($('update-open').hidden, true);
  const titleA = cell(0,'title');
  const albumA = cell(0,'album');
  const coverA = cell(0,'cover').firstElementChild;
  assert.equal(coverA.tagName,'IMG');
  const cover = await realFetch(coverA.src);
  assert.equal(cover.headers.get('Content-Type'),'image/png');

  const existingTitle = titleA.textContent;
  assert.ok(titleA.emit('mousedown',{button:0}).defaultPrevented);
  click(editing('title'));
  assert.equal(editing('title').value, existingTitle);
  assert.equal(editing('title').selectionStart, 0);
  assert.equal(editing('title').selectionEnd, existingTitle.length);
  editing('title').value = 'Titre – 東京';
  assert.ok(press('Tab').defaultPrevented);
  editing('artist').value = 'Neuer Interpret';
  press('ArrowRight');
  editing('album').value = 'Ignorieren';
  press('Escape');
  assert.equal(document.activeElement, albumA);
  press('Enter');
  editing('album').value = 'Neues Album';
  press('ArrowDown');
  editing('album').value = 'Album B';
  press('ArrowLeft');
  editing('artist').value = 'Interpret B';
  press('Enter');
  assert.equal(document.activeElement, cell(1,'artist'));
  press('ArrowUp');
  assert.equal(document.activeElement, cell(0,'artist'));
  assert.equal($('field-artist').value,'Neuer Interpret');

  click(cell(0,'year'));
  editing('year').value = '2026';
  document.activeElement.blur();
  await run('writeQueue');
  for (const [index, expected] of [[0, ['Titre – 東京','Neuer Interpret','Neues Album']], [1, ['Track B','Interpret B','Album B']]]) {
    assert.deepEqual(['title','artist','album'].map(key => cell(index,key).textContent), expected);
  }
  assert.equal(cell(0,'year').textContent,'2026');

  // Re-import to confirm the edits reached disk and Escape did not write.
  await run(`startImport({folder:${JSON.stringify(path.resolve(process.argv[3]))}})`);
  assert.equal(cell(0,'album').textContent,'Neues Album');
  assert.equal(cell(1,'album').textContent,'Album B');
  click(cell(0,'album'));
  editing('album').value = '';
  press('Enter');
  click(cell(1,'year'));
  editing('year').value = '1998';
  $('search').emit('pointerdown');
  await run('writeQueue');
  assert.equal(cell(0,'album').textContent,'–');
  assert.equal(cell(1,'year').textContent,'1998');

  click(cell(1,'title'));
  editing('title').value = 'invalid\0value';
  press('Enter');
  await run('writeQueue');
  assert.ok(cell(1,'title').classList.contains('save-error'));
  click(cell(1,'title'));
  assert.equal(editing('title').value, 'invalid\0value');
  editing('title').value = 'Retry succeeded';
  press('Enter');
  await run('writeQueue');
  assert.equal(cell(1,'title').textContent,'Retry succeeded');
  assert.ok(!cell(1,'title').classList.contains('save-error'));

  // Changing a sort field must not leave a stale row object for a later repaint.
  run("sort = {key:'album',sign:1}; renderTable(true)");
  const targetId = run("displayed.find(row => row.values.album === 'Album B').id");
  click(run(`findCell({id:${targetId},key:'album'})`));
  editing('album').value = '';
  press('Enter');
  await run('writeQueue');
  assert.equal(run(`columnValue(displayed.find(row => row.id===${targetId}),'album')`),'');
  assert.equal(run(`findCell({id:${targetId},key:'album'}).textContent`),'–');
  run("sort={key:'file',sign:1};renderTable(true)");
  $('clean-mode').value='remove';
  $('clean-open').emit('click');
  await new Promise(resolve=>setTimeout(resolve,0));
  assert.ok($('clean-dialog').open);
  assert.ok(run("bulkEntries.some(e=>e.key==='TXXX/Serato Marker' && e.group==='Gesperrt')"));
  assert.equal(run('bulkKeys.size'),0);
  run("showHits(bulkEntries.find(e=>e.key==='field/title'))");
  assert.ok($('hits-dialog').open);
  assert.ok($('hits-files').children.length);
  $('hits-filter').selectedIndex=1;
  $('hits-filter').emit('change');
  $('hits-apply').emit('click');
  assert.ok(run("bulkFilters.has('field/title') && bulkKeys.has('field/title')"));
  run("bulkKeys.clear();bulkFilters.clear();bulkEntries.push({key:'TXXX/test',group:'Exotisch',label:'test',tip:'Test',count:1,writable:1,clear:1});drawBulk()");
  $('clean-list').children[0].children[1].emit('click');
  assert.ok(run("bulkKeys.has('TXXX/test') && !bulkKeys.has('TXXX/Serato Marker')"));

  $('clean-close').emit('click');
  const extended = ['WOAF','WPUB','TORY','TOPE','TPE3','TRSN'];
  const prevColumns = run('[...visible]');
  for (const id of extended) {
    const key = 'extra:'+id;
    run(`visible.add(${JSON.stringify(key)});renderHeaders();renderTable(true)`);
    click(cell(0,key));
    const value = id.startsWith('W') ? 'https://example.org/track' : 'Originalwert';
    editing(key).value=value;
    press('Enter');
    await run('writeQueue');
    click(cell(0,key));
    assert.equal(editing(key).value,value);
    editing(key).value='ersetzt';
    press('Escape');
    assert.equal(cell(0,key).textContent,value);
    click(cell(0,key));
    editing(key).value='';
    document.activeElement.blur();
    await run('writeQueue');
    const detail=await run("request('details',{id:displayed[0].id,scan:folder.scan})");
    assert.ok(!detail.inventory.some(item=>item.key==='id/'+id));
    assert.equal(cell(0,key).textContent,'–');
  }
  run(`visible=new Set(${JSON.stringify(prevColumns)});renderHeaders();renderTable(true)`);
  run("visible.add('rating');renderHeaders();renderTable(true)");
  const rating = cell(0, 'rating').firstElementChild;
  rating.children[2].emit('click');
  await run('writeQueue');
  assert.deepEqual([...rating.children].slice(0, 5).map(button => button.classList.contains('rated')), [true,true,true,false,false]);
  await run(`startImport({folder:${JSON.stringify(path.resolve(process.argv[3]))}})`);
  const reloaded = cell(0, 'rating').firstElementChild;
  assert.equal(reloaded.children[2].getAttribute('aria-pressed'), 'true');
  reloaded.children[5].emit('click');
  await run('writeQueue');
  assert.ok([...reloaded.children].slice(0, 5).every(button => !button.classList.contains('rated')));
  const result = await run("request('details',{id:displayed[0].id,scan:folder.scan})");
  assert.equal(result.values.rating, '0');
  // Stage an XML-derived rating over an existing TagDock rating and write it to disk.
  const ratingRow = run('displayed[0]');
  const ratingPath = JSON.stringify(ratingRow.path);
  run(`ratingImport = {scan:folder.scan, running:false, stop:false, ...planRatingImport(
    new Map([[musicPath(${ratingPath}), '5']]), new Set())}`);
  assert.equal(run('ratingImport.changes.length'), 1);
  $('music-ratings-apply').emit('click');
  while (run('ratingImport.running')) await new Promise(resolve => setTimeout(resolve, 10));
  const persisted = await run("request('details',{id:displayed[0].id,scan:folder.scan})");
  assert.equal(persisted.values.rating, '5');
  assert.equal(persisted.ownRating, 1);
  await assert.rejects(run("request('write',{id:displayed[0].id,scan:folder.scan,field:'rating',value:'1',stamp:ratingImport.changes[0].stamp})"),
    /seit dem Einlesen geändert/);
  await run(`startImport({folder:${JSON.stringify(path.resolve(process.argv[3]))}})`);
  assert.equal(run('displayed[0].values.rating'), '5');
  assert.equal(run(`planRatingImport(new Map([[musicPath(${ratingPath}), '5']]), new Set()).changes.length`), 0);
  const originalCover = cell(0,'cover').firstElementChild;
  const coverData = fs.readFileSync('checks/cover.png').toString('base64');
  run(`queueWrite(displayed[0].id, folder.scan, {field:'cover', image:${JSON.stringify(coverData)}})`);
  await run('writeQueue');
  assert.notEqual(cell(0,'cover').firstElementChild.src, originalCover.src);

  assert.ok(run("defaults.includes('albumArtist') && defaults.includes('comment') && defaults.includes('label') && defaults.includes('bpm') && defaults.includes('key') && !defaults.includes('file')"));
  const head = $('headers').firstElementChild;
  const target = head.children.find(el => el.dataset.key === 'title');
  target.getBoundingClientRect = () => ({left:100,width:225});
  target.offsetWidth = 225;
  target.emit('drop',{clientX:101,dataTransfer:{getData:()=>'artist'}});
  assert.equal(run('activeColumns()[0][0]'),'artist');
  const th = $('headers').firstElementChild.children[0];
  th.getBoundingClientRect = () => ({width:160});
  const grip = th.children[1]; grip.setPointerCapture = () => {};
  grip.emit('pointerdown',{button:0,clientX:120,pointerId:1});
  grip.onpointermove({clientX:215}); grip.onlostpointercapture();
  await run('preferenceQueue');
  const cfg = await run("request('config')");
  assert.equal(cfg.preferences['tagdock-widths'].artist,255);
  assert.equal(cfg.preferences['tagdock-order'][0],'artist');
  assert.equal(cfg.preferences['tagdock-last-folder'],path.resolve(process.argv[3]));
  run(`
    visible = new Set(['title']);
    for (let i = 3; i < 3000; i++) rows.set(i, {id:i,file:'x'+i,path:'x'+i,values:{title:'Title '+i}});
    $('table-wrap').scrollTop = 149 * 35;
    renderTable(true);
  `);
  assert.equal(run('displayed.length'),3000);
  assert.equal($('rows').children.length,3000);
  click(run("findCell({id:149,key:'title'})"));
  press('Tab');
  assert.equal(run('gridEdit.id'),150);
  press('Tab',{shiftKey:true});
  assert.equal(run('gridEdit.id'),149);
  press('Escape');
  console.log('Grid edits, cover, resize, reorder, saved settings, last folder, continuous 3000-row list and keyboard navigation passed.');
})().catch(error => { console.error(error); process.exitCode = 1; });
