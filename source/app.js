'use strict';

const $ = id => document.getElementById(id);
let collator = new Intl.Collator('de-CH', { numeric: true, sensitivity: 'base' });
let number = new Intl.NumberFormat('de-CH');
let systemLanguage = globalThis.navigator?.language ?? 'en';
const rowNodes = new Map();
let tableLayout = '';
let columnOrder = [], lastFolder = '', preferenceQueue = Promise.resolve();
const defaults = ['title', 'artist', 'album', 'year', 'genre', 'rating', 'track', 'bpm', 'cover', 'albumArtist', 'comment', 'label', 'key', 'lock'];
const mainFields = ['title', 'artist', 'album', 'albumArtist', 'year', 'genre', 'rating', 'track', 'disc', 'bpm', 'key', 'label', 'comment'];
const wideFields = ['title', 'artist', 'album', 'albumArtist', 'label', 'comment', 'lyrics'];
const widths = { title: 225, artist: 160, album: 170, year: 102, genre: 110, track: 68, bpm: 64, cover: 70, rating: 151, file: 240, path: 285 };
const rows = new Map();
let fields = [], columns = [], visible = new Set(defaults);
let preferredColumns = new Set(defaults);
let customColumns = new Set();
let folder = null, selected = null, displayed = [];
let sort = { key: 'file', sign: 1 }, canChoose = false, importing = false, ending = false;
let loadingRows = false, bitrateScan = null, mp3Only = false;
let ratingImport = null;
let scanRequest = 0, pending = 0;
let writeQueue = Promise.resolve();
const failedDrafts = new Map();
const queuedDrafts = new Map();
const coverVersions = new Map();
let editableFields = new Set();
let gridCursor = null, gridEdit = null, tableDirty = false;

function getSetting(key, fallback) {
  try { return JSON.parse(localStorage.getItem(key)) ?? fallback; } catch { return fallback; }
}
function setSetting(key, value) {
  try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* preferences are optional */ }
  preferenceQueue = preferenceQueue.then(() => request('preferences', { key, value })).catch(showError);
}
function make(tag, text, className) {
  const el = document.createElement(tag);
  if (text !== undefined) el.textContent = text;
  if (className) el.className = className;
  return el;
}
function message(text, isError = false) {
  $('status').textContent = text;
  $('status').title = text;
  $('status').classList.toggle('warning', isError);
}
async function request(path, data = {}) {
  const response = await fetch(path, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data)
  });
  const result = await response.json();
  if (!response.ok) throw new Error(result.error || t('Die Anfrage ist fehlgeschlagen.'));
  return result;
}
function showError(error) { message(translateDiagnostic(error.message), true); }

function columnValue(row, key) {
  if (key === 'lock') return row.readOnly ? '1' : '';
  if (key === 'cover') return row.cover ? 'Ja' : '';
  if (key === 'file' || key === 'path') return row[key];
  if (key === 'fileFormat') return row.fileFormat || '';
  if (key === 'bitrate') return row.bitrate == null ? '' : row.bitrate + ' kbit/s';
  if (key.startsWith('extra:') && !editableFields.has(key)) {
    return (row.extra || []).filter(frame => 'extra:' + frame.label === key)
      .map(frame => frame.value ?? number.format(frame.size) + t(' Bytes')).join(' / ');
  }
  const value = draftValue(row, key);
  return key === 'title' && row.fileFormat && row.fileFormat !== 'MP3' && !value ? row.file : value;
}
function activeColumns() { const rank = new Map(columnOrder.map((key,index) => [key,index]));
  return columns.filter(([key]) => visible.has(key)).sort(([a],[b]) => (rank.get(a) ?? Infinity) - (rank.get(b) ?? Infinity)); }
function columnLabel(key, label) {
  return key.startsWith('extra:') ? label : t(label);
}

function setLanguage(choice) {
  uiLanguage = choice === 'system' ? (/^de(?:[-_]|$)/i.test(systemLanguage) ? 'de' : 'en') : choice;
  const locale = uiLanguage === 'de' ? 'de-CH' : 'en';
  collator = new Intl.Collator(locale, { numeric:true, sensitivity:'base' });
  number = new Intl.NumberFormat(locale);
  $('language-setting').value = choice;
  translateStatic();
  if (folder) {
    $('folder-name').textContent = folder.folder.split('/').filter(Boolean).pop() || '/';
    $('folder-path').textContent = folder.folder;
  }
  showRecent();
  if (gridEdit) finishCellEdit(gridEdit);
  rowNodes.clear();
  renderColumns();
  renderHeaders();
  renderTable(true);
  renderEditor();
}

function renderColumns() {
  $('column-options').replaceChildren(...columns.map(([key, label]) => {
    const item = make('label');
    const input = make('input');
    input.type = 'checkbox';
    input.checked = visible.has(key);
    input.addEventListener('change', () => {
      if (input.checked) visible.add(key);
      else if (visible.size > 1) visible.delete(key);
      else { input.checked = true; return; }
      if (input.checked) preferredColumns.add(key);
      else preferredColumns.delete(key);
      if (key === 'lock') setSetting('tagdock-hide-lock', !input.checked);
      setSetting('tagdock-columns', [...preferredColumns]);
      renderHeaders(); renderTable(true);
      if (key === 'bitrate' && input.checked) loadBitrates();
    });
    item.append(input, columnLabel(key, label));
    return item;
  }));
}
function renderHeaders() {
  const tr = make('tr');
  for (const [key, label] of activeColumns()) {
    const sorted = sort.key === key;
    const th = make('th');
    th.scope = 'col';
    if (sorted) th.setAttribute('aria-sort', sort.sign > 0 ? 'ascending' : 'descending');
    th.style.width = (widths[key] || 135) + 'px';
    const button = make('button', columnLabel(key,label) + (sorted ? (sort.sign > 0 ? ' ↑' : ' ↓') : ''));
    button.addEventListener('click', () => {
      sort = { key, sign: sorted ? -sort.sign : 1 };
      $('table-wrap').scrollTop = 0;
      renderHeaders(); renderTable(true);
    });
    th.dataset.key = key;
    button.draggable = true;
    button.addEventListener('dragstart', event => {
      event.dataTransfer.effectAllowed = 'move';
      event.dataTransfer.setData('text/tagdock-column', key);
    });
    th.addEventListener('dragover', event => { if (event.dataTransfer.types.includes('text/tagdock-column')) event.preventDefault(); });
    th.addEventListener('drop', event => {
      const from = event.dataTransfer.getData('text/tagdock-column');
      if (!visible.has(from) || from === key) return;
      event.preventDefault();
      const order = [...new Set([...columnOrder, ...columns.map(([k]) => k)])].filter(k => k !== from);
      const after = event.clientX > th.getBoundingClientRect().left + th.offsetWidth / 2;
      order.splice(order.indexOf(key) + Number(after), 0, from);
      columnOrder = order;
      setSetting('tagdock-order', order);
      renderHeaders(); renderTable(true);
    });
    const grip = make('span', undefined, 'resize-grip');
    grip.title = t('Spaltenbreite ziehen');
    grip.addEventListener('pointerdown', event => {
      if (event.button !== 0) return;
      event.preventDefault();
      grip.setPointerCapture(event.pointerId);
      const start = event.clientX, width = th.getBoundingClientRect().width;
      grip.onpointermove = move => {
        widths[key] = Math.max(48, Math.min(1600, Math.round(width + move.clientX - start)));
        th.style.width = widths[key] + 'px';
        sizeTable();
      };
      grip.onlostpointercapture = () => {
        grip.onpointermove = null;
        setSetting('tagdock-widths', {...widths});
      };
    });
    th.append(button, grip); tr.append(th);
  }
  $('headers').replaceChildren(tr);
  sizeTable();
}
function sizeTable() {
  $('headers').parentElement.style.width = activeColumns().reduce((sum, [key]) => sum + (widths[key] || 135), 0) + 'px';
}
function renderTable(force = false) {
  if (loadingRows) return;
  if (!force && $('rows').contains(document.activeElement)) {
    tableDirty = true;
    return;
  }
  if (gridEdit) finishCellEdit(gridEdit);
  tableDirty = false;
  const terms = $('search').value.toLocaleLowerCase('de-CH').trim().split(/\s+/).filter(Boolean);
  const visibleFormats = [...rows.values()].filter(row => !mp3Only || row.fileFormat === 'MP3');
  const filtered = visibleFormats.filter(row => {
    if (!terms.length) return true;
    const haystack = [row.path, ...fields.map(([key]) => draftValue(row, key)), ...(row.extra || []).map(frame => frame.value ?? '')].join(' ').toLocaleLowerCase('de-CH');
    return terms.every(term => haystack.includes(term));
  });
  if (!(sort.key === 'file' && sort.sign === 1)) {
    filtered.sort((a,b) => sort.sign * (sort.key === 'lock' ? Number(Boolean(b.readOnly)) - Number(Boolean(a.readOnly)) : collator.compare(columnValue(a, sort.key), columnValue(b, sort.key))) || a.id - b.id);
  } else {
    filtered.sort((a,b) => collator.compare(a.file,b.file) || a.id - b.id);
  }
  displayed = filtered;
  renderRows();
  $('no-results').hidden = !folder || Boolean(displayed.length) || rows.size < folder.total;
  $('count').textContent = folder ? number.format(visibleFormats.length) + ' / ' + number.format(folder.total) + t(' Audiodateien') : '';
}
function renderRows() {
  const active = activeColumns();
  const layout = JSON.stringify(active.map(([key]) => key));
  if (layout !== tableLayout) rowNodes.clear();
  tableLayout = layout;
  const frame = document.createDocumentFragment();
  for (const row of displayed) {
    let tr = rowNodes.get(row.id);
    if (!tr) {
      tr = make('tr');
      tr.dataset.id = row.id;
      for (const [key] of active) {
        const cell = make('td');
        cell.dataset.field = key;
        cell.tabIndex = -1;
        paintCell(cell, row, key);
        tr.append(cell);
      }
      rowNodes.set(row.id,tr);
    }
    tr.classList.toggle('selected', row.id === selected);
    tr.setAttribute('aria-selected', row.id === selected);
    frame.append(tr);
  }
  $('rows').replaceChildren(frame);
}
function draftKey(scan, id, field) { return scan + '/' + id + '/' + field; }

function draftValue(row, field) {
  const key = draftKey(folder?.scan, row.id, field);
  return queuedDrafts.get(key)?.value ?? failedDrafts.get(key) ?? row.values[field] ?? '';
}
function canEditCell(row, key) { return row && !row.readOnly && !row.lockedGrid?.[key] && !(row.protectedFile && (key.startsWith('extra:') || key === 'rating')) && editableFields.has(key); }
function coverURL(id) { return 'cover/' + folder.scan + '/' + id + '/' + (coverVersions.get(id) || 0); }

function paintRating(group, row, inTable) {
  const value = Number(draftValue(row, 'rating'));
  const label = value ? value + t(' von 5 Sternen') : t('Unbewertet');
  const writable = !row.readOnly && !row.protectedFile;
  group.classList.add('rating');
  group.setAttribute('role', 'group');
  group.setAttribute('aria-label', t('Bewertung: ') + label);
  if (!group.children.length) {
    for (let stars = 1; stars <= 6; stars++) {
      const score = stars % 6;
      const button = make('button', score ? '☆' : '×');
      button.type = 'button';
      if (inTable) button.tabIndex = -1;
      const title = score ? score + (score === 1 ? t(' Stern') : t(' Sterne')) : t('Bewertung entfernen');
      button.title = title;
      button.setAttribute('aria-label', title);
      button.addEventListener('click', event => {
        event.stopPropagation();
        if (ending) return;
        if (inTable) focusCell({id:row.id, key:'rating'});
        queueWrite(row.id, folder.scan, {field:'rating', value:String(score)});
      });
      group.append(button);
    }
  }
  for (let index = 0; index < group.children.length; index++) {
    const button = group.children[index];
    const score = (index + 1) % 6;
    const filled = score > 0 && score <= value;
    if (score) {
      button.textContent = '★';
      button.classList.toggle('rated', filled);
      button.classList.add('rating-star');
      button.setAttribute('aria-pressed', String(score === value));
    }
    button.disabled = !writable;
  }
}

function paintCell(cell, row, key) {
  if (gridEdit?.cell === cell) return;
  const value = columnValue(row, key);
  const failed = failedDrafts.has(draftKey(folder.scan, row.id, key));
  cell.classList.toggle('empty', !value);
  cell.classList.toggle('editable', Boolean(canEditCell(row, key)));
  cell.classList.toggle('save-error', failed);
  if (cell.classList.contains('editable')) {
    const label = columnLabel(key, columns.find(([field]) => field === key)?.[1]);
    cell.setAttribute('aria-label', label + ': ' + (value || t('Leer')));
  }
  if (key === 'lock') {
    cell.textContent = row.readOnly ? '🔒' : '';
    cell.title = translateDiagnostic(row.lockReason || row.error || '');
    cell.setAttribute('aria-label',row.readOnly ? t('Schreibgeschützt. ') + cell.title : t('Bearbeitbar'));
    return;
  }
  if (key === 'rating') {
    cell.classList.add('rating-cell');
    if (!cell.firstElementChild) cell.append(make('div'));
    paintRating(cell.firstElementChild, row, true);
    return;
  }
  if (key !== 'cover') {
    cell.title = value;
    cell.textContent = value.replace(/\r?\n/g, ' ') || '–';
    return;
  }
  cell.classList.add('cover-cell');
  cell.title = row.cover ? t('Eingebettetes Cover') : t('Kein Cover');
  if (row.cover) {
    const src = coverURL(row.id);
    if (cell.firstElementChild?.getAttribute('src') === src) return;
    const image = make('img');
    image.alt = 'Cover';
    image.loading = 'lazy';
    image.decoding = 'async';
    image.width = 26;
    image.height = 26;
    image.src = src;
    cell.replaceChildren(image);
  } else {
    cell.replaceChildren(make('span', '–'));
  }
}

function repaintRow(id, key) {
  const tr = rowNodes.get(id);
  if (!tr) return;
  const row = rows.get(id);
  for (const cell of tr.cells) {
    if (!key || cell.dataset.field === key) paintCell(cell, row, cell.dataset.field);
  }
}

function findCell(position) {
  const row = $('rows').querySelector('tr[data-id="' + position.id + '"]');
  if (!row) return null;
  return [...row.cells].find(cell => cell.dataset.field === position.key) || null;
}

function focusCell(position) {
  const cell = findCell(position);
  if (!cell) return null;
  gridCursor = position;
  cell.focus({ preventScroll:true });
  cell.scrollIntoView({ block:'nearest', inline:'nearest' });
  selectRow(position.id);
  return cell;
}

function beginCellEdit(position, initialText) {
  const cell = findCell(position);
  const row = rows.get(position.id);
  if (!cell || gridEdit?.cell === cell || !canEditCell(row, position.key) || ending) return;
  focusCell(position);
  if (position.key === 'rating') return;
  const multiline = position.key === 'comment' || position.key === 'lyrics';
  const input = make(multiline ? 'textarea' : 'input', undefined, 'cell-input');
  input.setAttribute('aria-label', columnLabel(position.key, columns.find(([key]) => key === position.key)[1]));
  input.value = draftValue(row, position.key);
  const original = input.value;
  if (initialText !== undefined) input.value = initialText;
  const edit = { ...position, cell, input, original, scan:folder.scan };
  gridEdit = edit;
  cell.classList.add('editing');
  cell.replaceChildren(input);
  input.addEventListener('blur', () => finishCellEdit(edit));
  input.focus({ preventScroll:true });
  if (initialText === undefined) input.setSelectionRange(0, input.value.length);
}

function finishCellEdit(edit, cancel = false) {
  if (gridEdit !== edit) return;
  gridEdit = null;
  edit.cell.classList.remove('editing');
  const row = rows.get(edit.id);
  const draft = draftKey(edit.scan, edit.id, edit.key);
  const value = edit.input.value;
  if (!cancel && (value !== edit.original || edit.clearRequested || failedDrafts.has(draft))) {
    queueWrite(edit.id, edit.scan, { field:edit.key, value });
  }
  paintCell(edit.cell, row, edit.key);
}

function moveCell(position, direction, editNext) {
  let rowIndex = displayed.findIndex(row => row.id === position.id);
  const keys = activeColumns().map(([key]) => key);
  let col = keys.indexOf(position.key);
  if (rowIndex < 0 || col < 0) return false;
  const tab = direction === 'Tab' || direction === 'ShiftTab';
  const step = direction === 'ArrowLeft' || direction === 'ArrowUp' || direction === 'ShiftTab' ? -1 : 1;
  if (tab && !keys.some(key => editableFields.has(key))) return false;
  if (tab || direction === 'ArrowLeft' || direction === 'ArrowRight') col += step;
  else rowIndex += step;
  if (!tab && (col < 0 || col >= keys.length)) return false;


  while (true) {
    if (col < 0 || col >= keys.length) {
      rowIndex += step;
      col = step > 0 ? 0 : keys.length - 1;
    }
    if (rowIndex < 0 || rowIndex >= displayed.length) return false;
    const row = displayed[rowIndex];
    if (row && (!tab || canEditCell(row, keys[col]))) {
      const target = { id:row.id, key:keys[col] };
      if (editNext && canEditCell(row, target.key)) beginCellEdit(target);
      else focusCell(target);
      return true;
    }
    col += step;
  }

}

function renderEditor() {
  const editor = $('editor');
  const row = rows.get(selected);
  if (!row) {
    editor.replaceChildren(make('p', t('Wähle eine Datei in der Tabelle.'), 'empty-editor'));
    return;
  }
  const title = make('p', row.file, 'selected-file');
  title.title = row.path;
  const artwork = make('div', undefined, 'artwork');
  const cover = make('div', undefined, 'cover');
  const actions = make('div', undefined, 'artwork-actions');
  const scan = folder.scan;
  if (!row.readOnly) {
    const picker = make('input');
    picker.type = 'file'; picker.accept = 'image/jpeg,image/png'; picker.hidden = true;
    const pick = make('button', t('Cover wählen …'));
    pick.addEventListener('click', () => picker.click());
    picker.addEventListener('change', () => {
      if (picker.files[0]) setCover(row.id, scan, picker.files[0]);
      picker.value = '';
    });
    const remove = make('button', t('Frontcover entfernen'));
    remove.id = 'remove-cover'; remove.hidden = !row.front;
    remove.addEventListener('click', () => queueWrite(row.id, scan, { field: 'cover' }));
    cover.title = t('JPEG oder PNG hierher ziehen');
    cover.addEventListener('dragover', event => { event.preventDefault(); cover.classList.add('dragging'); });
    cover.addEventListener('dragleave', () => cover.classList.remove('dragging'));
    cover.addEventListener('drop', event => {
      event.preventDefault(); cover.classList.remove('dragging');
      if (event.dataTransfer.files[0]) setCover(row.id, scan, event.dataTransfer.files[0]);
    });
    actions.append(pick, remove, picker);
  }
  cover.id = 'cover-preview';
  artwork.append(cover, actions);
  const list = make('div', undefined, 'field-grid');
  const fieldMap = new Map(columns);
  for (const key of mainFields) list.append(fieldInput(key, fieldMap.get(key), row, scan));
  const more = make('details', undefined, 'extra-list');
  more.append(make('summary', t('Weitere Tag-Felder')));
  const rest = make('div', undefined, 'field-grid');
  for (const [key,label] of fields) if (!mainFields.includes(key)) rest.append(fieldInput(key,label,row,scan));
  more.append(rest);
  const extras = make('div');
  extras.id = 'extra-frames';
  editor.replaceChildren(title, artwork);
  if (row.readOnly) editor.append(make('p', translateDiagnostic(row.lockReason || row.error || 'Diese Datei oder ID3-Version ist schreibgeschützt.'), 'warning'));
  if (row.upgradeAvailable) {
    const upgrade = make('button', t('Auf ID3v2.4 umstellen …'));
    upgrade.addEventListener('click', () => {
      if (importing || loadingRows || ending) return;
      upgradeTarget = {id:row.id, scan, stamp:row.stamp};
      $('upgrade-id3-file').textContent = row.file;
      $('upgrade-id3-dialog').showModal();
    });
    editor.append(upgrade);
  }
  editor.append(list, more, extras);
  updateArtwork(row);
  updateExtras(row);
}
let upgradeTarget;
$('upgrade-id3-cancel').addEventListener('click', () => $('upgrade-id3-dialog').close());
$('upgrade-id3-apply').addEventListener('click', async () => {
  $('upgrade-id3-dialog').close();
  const target = upgradeTarget;
  if (!target || folder?.scan !== target.scan || importing || loadingRows || ending) return;
  writeQueue = writeQueue.then(async () => {
    try {
      const result = await request('upgrade-id3', target);
      const {backup, omitted, ...row} = result;
      Object.assign(rows.get(target.id), row);
      repaintRow(target.id);
      if (selected === target.id) renderEditor();
      if (sort.key === 'lock') renderTable(true);
      const skipped = omitted.length ? t(' · Weggelassen: ') + omitted.join(', ') : '';
      message(t('Auf ID3v2.4 umgestellt') + skipped + t(' · Sicherung: ') + backup);
      $('status').title = $('status').textContent;
    } catch (error) { showError(error); }
  });
});

function updateArtwork(row) {
  const cover = $('cover-preview');
  if (!cover) return;
  if (row.cover) {
    const img = make('img');
    img.src = coverURL(row.id);
    img.alt = t('Eingebettetes Cover');
    cover.removeAttribute('aria-label');
    cover.replaceChildren(img);
  } else {
    cover.textContent = '♫';
    cover.setAttribute('aria-label', t('Kein darstellbares Cover'));
  }
  if ($('remove-cover')) $('remove-cover').hidden = !row.front;
}
function updateExtras(row) {
  const holder = $('extra-frames');
  if (!holder) return;
  holder.replaceChildren();
  if (!row.extra?.length) return;
  const heading = make('details', undefined, 'extra-list');
  const entries = make('dl');
  for (const frame of row.extra) {
    entries.append(make('dt', frame.label), make('dd', frame.value ?? number.format(frame.size) + t(' Bytes')));
  }
  heading.append(make('summary', t('Zusätzliche ID3-Frames')), entries);
  holder.append(heading);
}
function fieldInput(key, label, row, scan) {
  label = columnLabel(key, label);
  if (key === 'rating') {
    const wrap = make('div', undefined, 'field wide');
    const group = make('div');
    group.id = 'field-rating';
    paintRating(group, row, false);
    wrap.append(make('span', label), group);
    return wrap;
  }
  const wrap = make('label', undefined, 'field' + (wideFields.includes(key) ? ' wide' : ''));
  const input = make(key === 'comment' || key === 'lyrics' ? 'textarea' : 'input');
  if (input.tagName === 'TEXTAREA') input.rows = key === 'lyrics' ? 4 : 2;
  input.id = 'field-' + key;
  const draft = draftKey(scan,row.id,key);
  input.value = draftValue(row, key);
  input.disabled = Boolean(row.readOnly);
  if (failedDrafts.has(draft)) input.setAttribute('aria-invalid','true');
  input.addEventListener('input', () => input.removeAttribute('aria-invalid'));
  const commit = () => {
    const value = input.value;
    if (value === draftValue(rows.get(row.id), key) && !failedDrafts.has(draft)) return;
    queueWrite(row.id, scan, { field:key, value });
  };
  input.addEventListener('blur', commit);
  input.addEventListener('keydown', event => {
    if (event.isComposing) return;
    if (event.key === 'Enter' && !event.shiftKey) {
      event.preventDefault(); input.blur(); $('table-wrap').focus({ preventScroll:true });
    } else if (event.key === 'Escape') {
      event.preventDefault();
      failedDrafts.delete(draft);
      input.value = draftValue(rows.get(row.id), key);
      input.removeAttribute('aria-invalid');
      repaintRow(row.id, key);
      input.blur(); $('table-wrap').focus({ preventScroll:true });
    }
  });
  wrap.append(make('span', label), input);
  return wrap;
}
function selectRow(id) {
  if (id === selected || !rows.has(id)) return;
  for (const [rowId,active] of [[selected,false],[id,true]]) {
    const tr = rowNodes.get(rowId);
    if (!tr) continue;
    tr.classList.toggle('selected', active);
    tr.setAttribute('aria-selected', active);
  }
  selected = id;
  renderEditor();
}
function setCover(id, scan, file) {
  if (file.size > 12 * 1024 * 1024) return showError(new Error('Cover darf maximal 12 MB gross sein.'));
  queueWrite(id, scan, { field:'cover' }, async () => {
    const url = URL.createObjectURL(file);
    try {
      const img = new Image();
      img.src = url;
      await img.decode();
    } catch {
      throw new Error('Das Cover konnte nicht als Bild geöffnet werden.');
    } finally { URL.revokeObjectURL(url); }
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result.split(',')[1]);
      reader.onerror = () => reject(new Error('Bild konnte nicht gelesen werden.'));
      reader.readAsDataURL(file);
    });
  });
}
function updateSidebarField(id, key) {
  if (selected !== id) return;
  const field = $('field-' + key);
  if (!field) return;
  if (key === 'rating') paintRating(field, rows.get(id), false);
  else if (field !== document.activeElement) field.value = draftValue(rows.get(id), key);
  if (failedDrafts.has(draftKey(folder.scan, id, key))) field.setAttribute('aria-invalid','true');
  else field.removeAttribute('aria-invalid');
}
function queueWrite(id, scan, change, readImage) {
  const draft = draftKey(scan,id,change.field);
  const isTag = change.field !== 'cover';
  if (isTag) {
    failedDrafts.delete(draft);
    queuedDrafts.set(draft,change);
    repaintRow(id, change.field);
    updateSidebarField(id, change.field);
  }
  pending++;
  message(t('Speichert …'));
  writeQueue = writeQueue.then(async () => {
    try {
      if (readImage) change.image = await readImage();
      const result = await request('write', { scan, id, ...change });
      Object.assign(rows.get(id), result);
      if (!isTag) coverVersions.set(id, (coverVersions.get(id) || 0) + 1);
      if (selected === id && folder?.scan === scan) {
        if (!isTag) updateArtwork(result);
        updateExtras(result);
      }
      message(t('Gespeichert · ') + result.file);
    } catch (error) {
      if (isTag && queuedDrafts.get(draft) === change) {
        failedDrafts.set(draft,change.value);
      }
      showError(error);
    } finally {
      if (isTag && queuedDrafts.get(draft) === change) queuedDrafts.delete(draft);
      pending--;
      repaintRow(id, change.field);
      if (isTag) updateSidebarField(id, change.field);
      if ($('search').value || sort.key === change.field) renderTable();
    }
  });
}
async function startImport(parameters) {
  if (importing || ending || ratingImport?.running) return;
  importing = true;
  $('open').disabled = true; $('open-empty').disabled = true;
  try {
    document.activeElement?.blur();
    await writeQueue;
    const wasIntro = $('intro').hidden;
    const wasTable = $('table-wrap').hidden;
    $('intro').hidden = true;
    $('table-wrap').hidden = true;
    $('loading-progress').textContent = t('Sucht Audiodateien …');
    $('loading').hidden = false;
    const data = await request('open', { ...parameters, recursive:$('recursive').checked }).finally(() => {
      $('intro').hidden = wasIntro;
      $('table-wrap').hidden = wasTable;
      $('loading').hidden = true;
    });
    if (!data.cancelled) {
      lastFolder = data.folder;
      setSetting('tagdock-last-folder', lastFolder);
      showRecent();
      await loadRows(data);
    }
  } catch (error) { showError(error); }
  finally {
    importing = false;
    $('open').disabled = ending; $('open-empty').disabled = ending;
  }
}
function registerCustomColumns(batch) {
  for (const row of batch) {
    for (const frame of row.extra || []) {
      if (customColumns.has(frame.label) || editableFields.has('extra:' + frame.label)) continue;
      customColumns.add(frame.label);
      const key = 'extra:' + frame.label;
      columns.push([key, frame.label]);
      if (preferredColumns.has(key)) visible.add(key);
    }
  }
}
async function loadRows(data) {
  const ticket = ++scanRequest;
  loadingRows = true;
  $('intro').hidden = true;
  $('table-wrap').hidden = true;
  $('loading').hidden = false;
  $('loading-progress').textContent = t('Liest Audiodateien …');
  $('count').textContent = '';
  rowNodes.clear();
  folder = data; selected = null; $('table-wrap').scrollTop = 0; rows.clear(); failedDrafts.clear();
  gridCursor = null; coverVersions.clear();
  customColumns.clear();
  columns = columns.filter(([key]) => !key.startsWith('extra:') || editableFields.has(key));
  visible = new Set(columns.map(([key]) => key).filter(key => preferredColumns.has(key)));
  if (!visible.size) visible.add('file');
  if (sort.key.startsWith('extra:')) sort = { key:'file', sign:1 };
  $('folder-name').textContent = data.folder.split('/').filter(Boolean).pop() || '/';
  $('folder-path').textContent = data.folder;
  $('folder-path').title = data.folder;
  renderEditor();
  message(t('Liest Tags …'));
  let from = 0;
  let unreadable = 0;
  try {
    while (from < data.total) {
      const batch = await request('batch', { scan:data.scan, from, bitrate:visible.has('bitrate') });
      if (ticket !== scanRequest) return;
      if (batch.next <= from || batch.next > data.total || batch.rows.length !== batch.next - from) {
        throw new Error(t('Der Ordner konnte nicht vollständig geladen werden.'));
      }
      for (const row of batch.rows) {
        rows.set(row.id, row);
        if (row.error) unreadable++;
      }
      registerCustomColumns(batch.rows);
      from = batch.next;
      $('loading-progress').textContent = number.format(from) + ' / ' + number.format(data.total) + t(' Audiodateien');
      await new Promise(resolve => setTimeout(resolve, 0));
      if (ticket !== scanRequest) return;
    }
    loadingRows = false;
    renderColumns();
    renderHeaders();
    renderTable(true);
    $('table-wrap').hidden = false;
    const status = data.total ? number.format(data.total) + t(' Audiodateien geladen') : t('Keine unterstützten Audiodateien in diesem Ordner');
    message(status + (unreadable ? ' · ' + number.format(unreadable) + t(' mit Lesefehler') : '') +
      (data.warnings?.length ? t(' · Einige Unterordner konnten nicht gelesen werden') : ''), Boolean(unreadable || data.warnings?.length));
  } catch (error) {
    if (ticket !== scanRequest) return;
    $('rows').replaceChildren();
    rows.clear();
    displayed = [];
    folder = null;
    $('intro').hidden = false;
    throw error;
  } finally {
    if (ticket === scanRequest) {
      loadingRows = false;
      $('loading').hidden = true;
    }
  }
}
function musicPath(path) {
  return path.normalize('NFC').replace(/^\/private\/(?=var\/|tmp\/|etc\/)/, '/');
}

function plistValue(dict, name) {
  const key = [...(dict?.children || [])].find(element => element.localName === 'key' && element.textContent === name);
  return key?.nextElementSibling;
}

function parseMusicRatings(xml) {
  const document = new DOMParser().parseFromString(xml, 'application/xml');
  const root = document.documentElement;
  const tracks = root.localName === 'plist' && plistValue(root.firstElementChild, 'Tracks');
  if (tracks?.localName !== 'dict') throw new Error(t('Bitte exportiere die Mediathek in Apple Music als XML und wähle diese Datei.'));
  const ratings = new Map();
  const ambiguous = new Set();
  for (const track of tracks.children) {
    if (track.localName !== 'dict') continue;
    const rating = plistValue(track, 'Rating');
    if (rating?.localName !== 'integer' || plistValue(track, 'Rating Computed')?.localName === 'true') continue;
    const value = Number(rating.textContent);
    const location = plistValue(track, 'Location');
    if (!Number.isInteger(value) || value < 0 || value > 100 || location?.localName !== 'string') continue;
    let path;
    try {
      const url = new URL(location.textContent);
      if (url.protocol !== 'file:' || (url.hostname && url.hostname !== 'localhost')) continue;
      path = musicPath(decodeURIComponent(url.pathname));
    } catch { continue; }
    const stars = String(value ? Math.max(1, Math.round(value / 20)) : 0);
    if (ambiguous.has(path)) continue;
    if (ratings.has(path) && ratings.get(path) !== stars) {
      ratings.delete(path);
      ambiguous.add(path);
    } else {
      ratings.set(path, stars);
    }
  }
  return {ratings, ambiguous};
}

function canImportRatings() {
  return folder && !importing && !loadingRows && !ending && !bulkRunning && !ratingImport?.running;
}

function planRatingImport(ratings, ambiguous) {
  const counts = new Map();
  for (const row of rows.values()) {
    const path = musicPath(row.path);
    counts.set(path, (counts.get(path) || 0) + 1);
  }
  const changes = [];
  let matched = 0, skipped = 0;
  for (const row of rows.values()) {
    const path = musicPath(row.path);
    if (ambiguous.has(path)) { skipped++; continue; }
    if (!ratings.has(path)) continue;
    matched++;
    const value = ratings.get(path);
    if (row.readOnly || row.protectedFile || !row.stamp || counts.get(path) !== 1) {
      skipped++;
    } else if (!row.ownRating || row.values.rating !== value) {
      changes.push({id:row.id, stamp:row.stamp, value});
    }
  }
  return {changes, matched, skipped};
}

$('music-ratings-open').addEventListener('click', () => {
  if (!canImportRatings()) return message(t('Bitte zuerst den Musikordner vollständig laden.'));
  $('settings-dialog').close();
  $('music-ratings-file').click();
});
$('music-ratings-file').addEventListener('change', async event => {
  const file = event.target.files[0];
  event.target.value = '';
  if (!file || !canImportRatings()) return;
  const scan = folder.scan;
  try {
    const {ratings, ambiguous} = parseMusicRatings(await file.text());
    if (!canImportRatings() || folder.scan !== scan) return;
    if (gridEdit) finishCellEdit(gridEdit);
    await writeQueue;
    if (!canImportRatings() || folder.scan !== scan) return;
    if (failedDrafts.size) return message(t('Bitte zuerst die markierten Speicherfehler prüfen.'), true);
    const {changes, matched, skipped} = planRatingImport(ratings, ambiguous);
    ratingImport = {scan, changes, running:false, stop:false};
    $('music-ratings-summary').textContent = number.format(matched) + t(' übereinstimmende Dateipfade · ') +
      number.format(changes.length) + t(' MP3-Bewertungen zum Schreiben · ') + number.format(skipped) + t(' übersprungen');
    $('music-ratings-errors').textContent = '';
    $('music-ratings-apply').hidden = !changes.length;
    $('music-ratings-apply').disabled = false;
    $('music-ratings-close').textContent = t('Schliessen');
    $('music-ratings-dialog').showModal();
  } catch (error) { showError(error); }
});

$('music-ratings-dialog').addEventListener('cancel', event => {
  if (ratingImport?.running) { event.preventDefault(); ratingImport.stop = true; }
});
$('music-ratings-close').addEventListener('click', () => {
  if (ratingImport?.running) ratingImport.stop = true;
  else $('music-ratings-dialog').close();
});
$('music-ratings-apply').addEventListener('click', async () => {
  if (!canImportRatings() || !ratingImport || ratingImport.scan !== folder.scan) return;
  const job = ratingImport;
  job.running = true;
  $('music-ratings-apply').disabled = true;
  $('music-ratings-close').textContent = t('Nach dieser Datei stoppen');
  const failures = [];
  let saved = 0;
  for (const change of job.changes) {
    if (job.stop) break;
    const row = rows.get(change.id);
    $('music-ratings-summary').textContent = t('Speichert ') + number.format(saved + failures.length + 1) +
      ' / ' + number.format(job.changes.length) + ' · ' + row.file;
    try {
      const result = await request('write', {scan:job.scan, field:'rating', ...change});
      Object.assign(row, result);
      repaintRow(row.id, 'rating');
      updateSidebarField(row.id, 'rating');
      if (selected === row.id) updateExtras(row);
      saved++;
    } catch (error) {
      failures.push(row.file + ' · ' + translateDiagnostic(error.message));
    }
  }
  job.running = false;
  if (sort.key === 'rating') renderTable(true);
  const remaining = job.changes.length - saved - failures.length;
  const summary = number.format(saved) + t(' MP3-Bewertungen gespeichert · ') +
    number.format(failures.length) + t(' Speicherfehler') + (remaining ? ' · ' + number.format(remaining) + t(' nicht bearbeitet') : '');
  $('music-ratings-summary').textContent = summary;
  $('music-ratings-errors').textContent = failures.join('\n');
  $('music-ratings-apply').hidden = true;
  $('music-ratings-close').textContent = t('Schliessen');
  message(summary, Boolean(failures.length));
});

async function loadBitrates() {
  const data = folder;
  if (!data || loadingRows || bitrateScan === data || [...rows.values()].every(row => Object.hasOwn(row, 'bitrate'))) return;
  bitrateScan = data;
  message(t('Liest Datenraten …'));
  try {
    for (let from = 0; from < data.total && folder === data && visible.has('bitrate');) {
      const batch = await request('audio-info', {scan:data.scan, from});
      if (folder !== data) return;
      if (batch.next <= from) throw new Error(t('Datenraten konnten nicht vollständig geladen werden.'));
      for (const info of batch.rows) {
        rows.get(info.id).bitrate = info.bitrate;
        repaintRow(info.id, 'bitrate');
      }
      from = batch.next;
    }
    if (folder === data && visible.has('bitrate')) {
      if (sort.key === 'bitrate') renderTable();
      message(t('Datenraten geladen'));
    }
  } catch (error) {
    if (folder === data) showError(error);
  } finally {
    if (bitrateScan === data) bitrateScan = null;
  }
}

function showRecent() {
  $('recent').hidden = !lastFolder;
  $('recent').title = lastFolder;
  $('recent').textContent = t('Erneut öffnen: ') + (lastFolder.split('/').filter(Boolean).pop() || '/');
}
$('recent').addEventListener('click', () => startImport({folder:lastFolder}));
function openFolder(event) {
  if (window.webkit?.messageHandlers?.chooseMusicFolder && !event.altKey) window.webkit.messageHandlers.chooseMusicFolder.postMessage({});
  else if (canChoose && !event.altKey) startImport({ choose:true });
  else $('folder-dialog').showModal();
}
$('open').addEventListener('click', openFolder);
$('open-empty').addEventListener('click', openFolder);
$('folder-form').addEventListener('submit', event => {
  event.preventDefault();
  $('folder-dialog').close();
  startImport({ folder:$('folder-input').value });
});
$('cancel-folder').addEventListener('click', () => $('folder-dialog').close());
$('search').addEventListener('input', () => { $('table-wrap').scrollTop = 0; renderTable(true); });
$('recursive').checked = getSetting('tagdock-recursive',true);
$('recursive').addEventListener('change', () => setSetting('tagdock-recursive',$('recursive').checked));
document.addEventListener('click', event => {
  if (event.target === $('column-backdrop') || !$('column-picker').contains(event.target)) {
    $('column-picker').open = false;
  }
});

function backdropDialog(event) {
  const dialog = event.target;
  if (dialog.tagName !== 'DIALOG' || !dialog.open) return null;
  const {left,right,top,bottom} = dialog.getBoundingClientRect();
  const outside = event.clientX < left || event.clientX >= right || event.clientY < top || event.clientY >= bottom;
  return outside ? dialog : null;
}

let backdropPress = null;
document.addEventListener('pointerdown', event => {
  backdropPress = event.button === 0 ? backdropDialog(event) : null;
}, true);
document.addEventListener('click', event => {
  const dialog = backdropDialog(event);
  // Require both events outside so a drag out of the dialog does not close it.
  if (dialog && dialog === backdropPress && dialog.dispatchEvent(new Event('cancel', {cancelable:true}))) {
    dialog.close();
  }
  backdropPress = null;
}, true);
document.addEventListener('pointerdown', event => {
  if (!gridEdit || gridEdit.cell.contains(event.target)) return;
  const nextCell = event.target.closest('td');
  finishCellEdit(gridEdit);
  if (nextCell && $('rows').contains(nextCell)) nextCell.focus({ preventScroll:true });
}, true);
// Take ownership of the first mouse press so the browser cannot collapse
// the new editor's selection when it places the caret for that click.
$('rows').addEventListener('mousedown', event => {
  if (event.button !== 0 || event.ctrlKey) return;
  const cell = event.target.closest('td');
  if (!cell?.dataset.field || gridEdit?.cell === cell) return;
  const position = { id:Number(cell.parentElement.dataset.id), key:cell.dataset.field };
  if (position.key === 'rating' || !canEditCell(rows.get(position.id), position.key)) return;
  event.preventDefault();
  beginCellEdit(position);
});
$('rows').addEventListener('click', event => {
  const cell = event.target.closest('td');
  if (!cell?.dataset.field || gridEdit?.cell === cell) return;
  const position = { id:Number(cell.parentElement.dataset.id), key:cell.dataset.field };
  if (canEditCell(rows.get(position.id), position.key)) beginCellEdit(position);
  else focusCell(position);
});
$('rows').addEventListener('focusout', () => {
  setTimeout(() => {
    if (tableDirty && !$('rows').contains(document.activeElement)) renderTable();
  }, 0);
});
$('table-wrap').addEventListener('keydown', event => {
  if (!displayed.length || event.isComposing || event.keyCode === 229 || event.metaKey || event.ctrlKey || event.altKey) return;
  const edit = gridEdit;
  if (edit && !edit.input.value && (event.key === 'Backspace' || event.key === 'Delete') &&
      edit.key.startsWith('extra:') && Object.hasOwn(rows.get(edit.id).values, edit.key)) {
    edit.clearRequested = true;
  }
  const cell = event.target.closest('td');
  if (event.target !== $('table-wrap') && !cell) return;
  const position = cell
    ? { id:Number(cell.parentElement.dataset.id), key:cell.dataset.field }
    : gridCursor && findCell(gridCursor) ? gridCursor : { id:displayed[0].id, key:activeColumns()[0][0] };
  if (!edit && position.key === 'rating' && canEditCell(rows.get(position.id), 'rating') &&
      /^[0-5]$|^Backspace$|^Delete$/.test(event.key)) {
    event.preventDefault();
    focusCell(position);
    queueWrite(position.id, folder.scan, {field:'rating', value:/^[0-5]$/.test(event.key) ? event.key : '0'});
  } else if (event.key === 'Enter') {
    if (edit && event.shiftKey && edit.input.tagName === 'TEXTAREA') return;
    event.preventDefault();
    if (edit) {
      finishCellEdit(edit);
      focusCell(position);
    } else if (canEditCell(rows.get(position.id), position.key)) beginCellEdit(position);
    else focusCell(position);
  } else if (event.key === 'Escape' && edit) {
    event.preventDefault();
    finishCellEdit(edit, true);
    focusCell(position);
  } else if (event.key === 'Tab' || event.key.startsWith('Arrow')) {
    if (event.shiftKey && event.key.startsWith('Arrow') && edit) return;
    if (!cell && event.key !== 'Tab') {
      event.preventDefault();
      focusCell(position);
      return;
    }
    const direction = event.key === 'Tab' && event.shiftKey ? 'ShiftTab' : event.key;
    if (!cell && !gridCursor && direction === 'Tab' && canEditCell(rows.get(position.id), position.key)) {
      event.preventDefault();
      beginCellEdit(position);
      return;
    }
    if (edit) {
      finishCellEdit(edit);
      focusCell(position);
    }
    if (moveCell(position, direction, Boolean(edit) || event.key === 'Tab') || event.key !== 'Tab') {
      event.preventDefault();
    }
  } else if (!edit && [...event.key].length === 1 && canEditCell(rows.get(position.id), position.key)) {
    event.preventDefault();
    beginCellEdit(position, event.key);
  }
});
async function quitTagdock() {
  if (ending || bulkRunning || ratingImport?.running) return;
  ending = true;
  scanRequest++;
  document.activeElement?.blur();
  await Promise.all([writeQueue, preferenceQueue]);
  if (failedDrafts.size) { ending = false; message(t('Speichern fehlgeschlagen. Bitte markierte Felder prüfen.'), true); return; }
  try {
    await request('quit');
    $('quit').disabled = true; $('open').disabled = true; $('open-empty').disabled = true;
    $('editor').replaceChildren(make('p',t('Tagdock wurde beendet.'),'empty-editor'));
    message(t('Beendet. Du kannst dieses Fenster schliessen.'));
  } catch (error) { ending = false; showError(error); }
}
$('quit').addEventListener('click', quitTagdock);
$('setup-mcp').addEventListener('click', async () => {
  if (!folder || importing || loadingRows) return message(t('Öffne zuerst den Musikordner, den du freigeben möchtest.'));
  $('settings-dialog').close();
  $('mcp-folder').textContent = folder.folder;
  $('mcp-dialog').showModal();
});
$('mcp-cancel').addEventListener('click', () => $('mcp-dialog').close());
$('mcp-connect').addEventListener('click', async () => {
  $('mcp-dialog').close();
  try {
    await request('setup-mcp', {scan:folder.scan});
    message(t('TagDock eingetragen. Beende ChatGPT mit ⌘Q und öffne es erneut.'));
  } catch (error) { showError(error); }
});
let availableUpdate;
async function checkForUpdate() {
  try {
    availableUpdate = await request('update-check');
    $('update-open').hidden = !availableUpdate.version;
  } catch {
    $('update-open').hidden = true;
  }
}
$('update-open').addEventListener('click', () => {
  if (!availableUpdate?.version || ending) return;
  $('update-version').textContent = t('Neue Version verfügbar: ') + availableUpdate.version;
  $('update-status').textContent = availableUpdate.canInstall ? '' :
    t('Dieses Update kannst du über GitHub herunterladen.');
  $('update-install').hidden = !availableUpdate.canInstall;
  $('update-dialog').showModal();
});
$('update-close').addEventListener('click', () => $('update-dialog').close());
$('update-download').addEventListener('click', () => request('open-help-link', {link:'updates'}).catch(error => {
  $('update-status').textContent = translateDiagnostic(error.message);
}));
$('update-dialog').addEventListener('cancel', event => {
  if (ending) event.preventDefault();
});
$('update-install').addEventListener('click', async () => {
  if (!availableUpdate?.canInstall || ending || importing || loadingRows || bulkRunning || ratingImport?.running) {
    $('update-status').textContent = t('Warte, bis der laufende Vorgang abgeschlossen ist.');
    return;
  }
  ending = true;
  const buttons = ['update-install','update-close','update-download'].map($);
  for (const button of buttons) button.disabled = true;
  try {
    document.activeElement?.blur();
    await Promise.all([writeQueue, preferenceQueue]);
    if (failedDrafts.size) throw new Error(t('Bitte zuerst die markierten Speicherfehler prüfen.'));
    $('update-status').textContent = t('Update wird heruntergeladen und geprüft …');
    await request('update-install', {version:availableUpdate.version});
    $('update-status').textContent = t('TagDock wird neu gestartet …');
  } catch (error) {
    ending = false;
    for (const button of buttons) button.disabled = false;
    $('update-status').textContent = translateDiagnostic(error.message);
  }
});
for (const name of ['settings', 'help']) {
  $(name + '-open').addEventListener('click', () => $(name + '-dialog').showModal());
  $(name + '-close').addEventListener('click', () => $(name + '-dialog').close());
}
$('language-setting').addEventListener('change', event => {
  const choice = event.target.value;
  setLanguage(choice);
  setSetting('tagdock-language',choice);
});
$('mp3-only').addEventListener('change', event => {
  mp3Only = event.target.checked;
  setSetting('tagdock-mp3-only', mp3Only);
  if (mp3Only && selected !== null && rows.get(selected)?.fileFormat !== 'MP3') {
    selected = null;
    gridCursor = null;
    renderEditor();
  }
  renderTable(true);
});
for (const link of ['github', 'website']) {
  $('help-' + link).addEventListener('click', async event => {
    if (!window.webkit?.messageHandlers?.chooseMusicFolder) return;
    event.preventDefault();
    try { await request('open-help-link', {link}); } catch (error) { showError(error); }
  });
}
renderEditor();
request('config').then(config => {
  $('setup-mcp').disabled = !config.canSetupMcp;
  $('mcp-unavailable').hidden = Boolean(config.canSetupMcp);
  $('help-version').textContent = config.version;
  systemLanguage = config.systemLanguage || systemLanguage;
  const prefs = config.preferences || {};
  mp3Only = prefs['tagdock-mp3-only'] ?? getSetting('tagdock-mp3-only', false);
  $('mp3-only').checked = mp3Only;
  columnOrder = prefs['tagdock-order'] || [];
  Object.assign(widths, prefs['tagdock-widths'] || {});
  lastFolder = prefs['tagdock-last-folder'] || '';
  showRecent();
  fields = config.fields;
  const gridColumns = config.gridIds.map(id => ['extra:' + id,id]);
  editableFields = new Set([...fields,...gridColumns].map(([key]) => key));
  editableFields.add('rating');
  canChoose = config.canChoose;
  columns = [...fields, ['rating', 'Bewertung'], ...gridColumns, ['lock','Schreibgeschützt'], ['cover','Cover'], ['fileFormat','Dateiformat'], ['bitrate','Datenrate'], ['file','Dateiname'], ['path','Pfad']];
  $('recursive').checked = config.preferences?.['tagdock-recursive'] ?? $('recursive').checked;
  const saved = config.preferences?.['tagdock-columns'] ?? getSetting('tagdock-columns', defaults);
  if (Array.isArray(saved)) {
    const valid = saved.filter(key => columns.some(([available]) => available === key));
    preferredColumns = new Set(saved);
    if (valid.length) visible = new Set(valid);
  }
  if (!prefs['tagdock-hide-lock']) { preferredColumns.add('lock'); visible.add('lock'); }
  else { preferredColumns.delete('lock'); visible.delete('lock'); }
  const savedLanguage = prefs['tagdock-language'] ?? getSetting('tagdock-language','system');
  setLanguage(['de','en'].includes(savedLanguage) ? savedLanguage : 'system');
  if (config.current) loadRows(config.current).catch(showError);
  if (config.canCheckUpdates) checkForUpdate();
}).catch(showError);

let bulkRunning = false;
let stopBulk = false;
let reviewBulk = false;
let bulkEntries = [];
const bulkKeys = new Set();
const bulkFilters = new Map();
const bulkLocked = group => group === 'Serato' || group === 'Gesperrt';
let hitEntry, hitRows, hitValues;
function inventoryLabel(entry) {
  return entry.key.startsWith('field/') ? t(entry.label) : entry.label;
}
function inventoryTip(entry) {
  if (uiLanguage === 'en' && entry.tip.startsWith('Im ID3-Standard definiertes Feld')) {
    return 'Standard ID3 field for ' + inventoryLabel(entry) + '.';
  }
  return t(entry.tip);
}

function showHitFiles() {
  const index = $('hits-filter').selectedIndex - 1;
  const value = hitValues[index];
  const items = [];
  for (const [row,entry] of hitRows) {
    if (index >= 0 && !entry.values.includes(value)) continue;
    const line = make('div');
    line.append(make('strong',row.path.slice(folder.folder.length).replace(/^\//,'')),
      make('span',entry.values.map(text => text || t('«leer»')).join(' · ')));
    items.push(line);
  }
  $('hits-files').replaceChildren(...items);
}
function showHits(entry) {
  hitEntry = entry;
  hitRows = [];
  for (const row of rows.values()) {
    const found = row.inventory?.find(item => item.key === entry.key);
    if (found) hitRows.push([row,found]);
  }
  hitValues = [...new Set(hitRows.flatMap(([,item]) => item.values))].sort(collator.compare);
  $('hits-title').textContent = inventoryLabel(entry) + ' · ' + number.format(hitRows.length) + ' MP3';
  $('hits-tip').textContent = inventoryTip(entry);
  const options = [make('option',t('Alle Werte')), ...hitValues.map(v => make('option',v || t('«leer»')))];
  $('hits-filter').replaceChildren(...options);
  $('hits-filter').selectedIndex = bulkFilters.has(entry.key) ? hitValues.indexOf(bulkFilters.get(entry.key))+1 : 0;
  $('hits-apply').hidden = bulkLocked(entry.group) || !entry.writable || ($('clean-mode').value === 'clear' && !entry.clear);
  showHitFiles();
  $('hits-dialog').showModal();
}
$('hits-filter').addEventListener('change',showHitFiles);
$('hits-close').addEventListener('click',() => $('hits-dialog').close());
$('hits-apply').addEventListener('click',() => {
  const index = $('hits-filter').selectedIndex - 1;
  if (index >= 0) bulkFilters.set(hitEntry.key,hitValues[index]);
  else bulkFilters.delete(hitEntry.key);
  bulkKeys.add(hitEntry.key);
  $('hits-dialog').close();
  drawBulk();
});

function affectedRows() {
  return [...rows.values()].filter(row => !row.readOnly && !row.protectedFile &&
    row.inventory?.some(item => bulkKeys.has(item.key) && (!bulkFilters.has(item.key) || item.values.includes(bulkFilters.get(item.key)))));
}
function updateBulkSummary() {
  const count = affectedRows().length;
  $('clean-go').disabled = !count;
  $('clean-go').textContent = t('Auswahl prüfen');
  $('clean-summary').textContent = number.format(bulkKeys.size) + t(' Felder ausgewählt · ') + number.format(count) + t(' bearbeitbare MP3s');
}
function drawBulk() {
  const blocks = [];
  const clear = $('clean-mode').value === 'clear';
  for (const group of ['Exotisch','Standard','Serato','Gesperrt']) {
    const items = bulkEntries.filter(entry => entry.group === group);
    if (!items.length) continue;
    const section = make('section');
    section.append(make('h3',t(group)));
    if (group === 'Exotisch') {
      const all = make('button',t('Alle exotischen Felder auswählen'));
      all.addEventListener('click', () => {
        for (const entry of items) {
          if (!entry.writable || (clear && !entry.clear)) continue;
          bulkKeys.add(entry.key);
          bulkFilters.delete(entry.key);
        }
        drawBulk();
      });
      section.append(all);
    }
    for (const entry of items) {
      const line = make('div',undefined,'clean-item');
      const label = make('label'), box = make('input');
      box.type = 'checkbox';
      box.disabled = bulkLocked(group) || (clear && !entry.clear) || !entry.writable;
      box.checked = !box.disabled && bulkKeys.has(entry.key);
      if (box.disabled) { bulkKeys.delete(entry.key); bulkFilters.delete(entry.key); }
      box.addEventListener('change', () => {
        if (box.checked) bulkKeys.add(entry.key);
        else { bulkKeys.delete(entry.key); bulkFilters.delete(entry.key); }
        updateBulkSummary();
      });
      const name = make('span',inventoryLabel(entry));
      name.append(make('small',entry.key + (entry.sample?.trim() ? ' · ' + entry.sample : '')));
      label.title = inventoryTip(entry);
      if (bulkFilters.has(entry.key)) name.append(make('small',t('Nur Wert «') + bulkFilters.get(entry.key) + t('»')));
      label.append(box,name);
      const hits = make('button',number.format(entry.count) + ' MP3');
      hits.title = t('Betroffene Dateien und Werte anzeigen');
      hits.addEventListener('click',() => showHits(entry));
      line.append(label,hits);
      section.append(line);
    }
    blocks.push(section);
  }
  $('clean-list').replaceChildren(...blocks);
  updateBulkSummary();
}
$('clean-open').addEventListener('click', async () => {
  if (!folder || importing || rows.size !== folder.total) return message(t('Bitte zuerst den Musikordner vollständig laden.'));
  $('settings-dialog').close();
  await writeQueue;
  if (failedDrafts.size) return message(t('Bitte zuerst die markierten Speicherfehler prüfen.'),true);
  const entries = new Map();
  let skipped = 0;
  let mp3Count = 0;
  for (const row of rows.values()) {
    if (row.fileFormat !== 'MP3') continue;
    mp3Count++;
    const writable = !row.readOnly && !row.protectedFile;
    if (!writable) skipped++;
    for (const item of row.inventory || []) {
      let entry = entries.get(item.key);
      if (!entry) { entry = {...item,count:0,writable:0}; entries.set(item.key,entry); }
      entry.count++;
      if (writable) entry.writable++;
      if (bulkLocked(item.group)) entry.group = item.group;
      if (!entry.sample?.trim() && item.sample) entry.sample = item.sample;
    }
  }
  bulkEntries = [...entries.values()].sort((a,b) => collator.compare(a.label,b.label));
  bulkKeys.clear(); bulkFilters.clear(); reviewBulk = false;
  $('clean-scope').textContent = folder.folder + ' · ' + number.format(mp3Count) + ' MP3s · ' + number.format(skipped) + t(' geschützt oder unlesbar');
  $('clean-list').hidden = false;
  $('clean-mode').disabled = false;
  $('clean-report').hidden = true;
  $('clean-go').hidden = false;
  $('clean-close').textContent = t('Schliessen');
  drawBulk();
  $('clean-dialog').showModal();
});
$('clean-mode').addEventListener('change', drawBulk);
$('clean-dialog').addEventListener('cancel', event => {
  if (bulkRunning) { event.preventDefault(); stopBulk = true; }
});
$('clean-close').addEventListener('click', () => {
  if (bulkRunning) { stopBulk = true; return; }
  if (reviewBulk) {
    reviewBulk = false;
    $('clean-list').hidden = false;
    $('clean-mode').disabled = false;
    $('clean-close').textContent = t('Schliessen');
    $('clean-report').hidden = true;
    drawBulk(); return;
  }
  $('clean-dialog').close();
});
$('clean-go').addEventListener('click', async () => {
  if (bulkRunning || !bulkKeys.size) return;
  const targets = affectedRows();
  const mode = $('clean-mode').value;
  const report = $('clean-report');
  if (!reviewBulk) {
    reviewBulk = true;
    $('clean-list').hidden = true;
    $('clean-mode').disabled = true;
    $('clean-close').textContent = t('Zurück');
    $('clean-go').textContent = mode === 'clear' ? t('Inhalte jetzt leeren') : t('Felder jetzt entfernen');
    report.hidden = false;
    report.textContent = bulkEntries.filter(item => bulkKeys.has(item.key)).map(item => inventoryLabel(item) + ' (' + item.key + ')' + (bulkFilters.has(item.key) ? t(' · nur «') + bulkFilters.get(item.key) + t('»') : '')).join('\n');
    $('clean-summary').textContent = number.format(targets.length) + t(' MP3s betroffen. Vor dem Ersetzen jeder Datei wird eine vollständige Kopie unter «Tagdock-Sicherungen» im geöffneten Musikordner geprüft.');
    return;
  }
  bulkRunning = true; stopBulk = false; reviewBulk = false;
  $('clean-go').disabled = true;
  $('clean-close').textContent = t('Nach dieser Datei stoppen');
  const failures = [];
  let changed = 0, processed = 0, backup;
  try {
    ({backup} = await request('cleanup-start',{scan:folder.scan,mode,keys:[...bulkKeys],filters:Object.fromEntries(bulkFilters)}));
    for (const row of targets) {
      if (stopBulk) break;
      $('clean-summary').textContent = number.format(processed+1) + ' / ' + number.format(targets.length) + ' · ' + row.file;
      try {
        const result = await request('cleanup-file',{scan:folder.scan,id:row.id,stamp:row.stamp,backup});
        changed += result.changed;
      } catch (error) {
        failures.push(row.path + ' · ' + translateDiagnostic(error.message));
        // A storage failure may affect every following file.
        if (/Sicherung|Kopieren|Schreibfehler|Speicherplatz/i.test(error.message)) stopBulk = true;
      }
      processed++;
    }
  } catch (error) { failures.push(translateDiagnostic(error.message)); }
  finally {
    try { await loadRows(folder); } catch (error) { failures.push(translateDiagnostic(error.message)); }
    bulkRunning = false;
    $('clean-close').textContent = t('Schliessen');
    $('clean-go').hidden = true;
    $('clean-summary').textContent = number.format(changed) + t(' geändert · ') + number.format(processed) + t(' von ') + number.format(targets.length) + t(' geprüft · ') + number.format(failures.length) + t(' Meldungen');
    report.textContent = [backup ? t('Sicherung: ') + backup : '',...failures].filter(Boolean).join('\n');
  }
});
