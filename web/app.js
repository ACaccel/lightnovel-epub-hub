// ---------- helpers ----------

const $ = (sel, root = document) => root.querySelector(sel);

const PROP_ATTRS = new Set(['checked', 'disabled', 'value', 'hidden', 'textContent']);

// Builds DOM with textContent only, so server-provided text is never parsed as HTML.
function h(tag, attrs, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') e.className = v;
    // Through the CSSOM, so a strict style-src (no inline attributes) still applies it.
    else if (k === 'style') e.style.cssText = v;
    else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else if (PROP_ATTRS.has(k)) e[k] = v;
    else e.setAttribute(k, v === true ? '' : v);
  }
  for (const kid of kids.flat(Infinity)) {
    if (kid == null || kid === false) continue;
    e.append(kid.nodeType ? kid : document.createTextNode(String(kid)));
  }
  return e;
}

function clear(el, ...kids) {
  el.replaceChildren();
  for (const kid of kids.flat(Infinity)) if (kid != null && kid !== false) el.append(kid);
}

function debounce(fn, ms) {
  let t;
  const run = (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); };
  run.cancel = () => clearTimeout(t);
  return run;
}

const pad = (n) => String(n).padStart(2, '0');

function fmtDate(iso) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

function fmtSize(n) {
  if (n >= 1073741824) return (n / 1073741824).toFixed(1) + ' GB';
  if (n >= 1048576) return (n / 1048576).toFixed(1) + ' MB';
  if (n >= 1024) return Math.round(n / 1024) + ' KB';
  return n + ' B';
}

// Clock-style duration: 9:42, 1:48:05.
function fmtClock(sec) {
  sec = Math.max(0, Math.round(sec));
  const hh = Math.floor(sec / 3600), mm = Math.floor((sec % 3600) / 60), ss = sec % 60;
  return hh ? `${hh}:${pad(mm)}:${pad(ss)}` : `${mm}:${pad(ss)}`;
}

// Today shows the time only, this year drops the year.
function fmtWhen(iso) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  const now = new Date();
  const time = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  if (d.toDateString() === now.toDateString()) return time;
  if (d.getFullYear() === now.getFullYear()) return `${d.getMonth() + 1}/${d.getDate()} ${time}`;
  return fmtDate(iso);
}

// Line icons (24px grid, stroke), drawn with currentColor.
const ICONS = {
  clock: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 7v5l3 2',
  hourglass: 'M6 2h12M6 22h12M7 2v3.5a5 5 0 0 0 2 4L12 12l3-2.5a5 5 0 0 0 2-4V2M7 22v-3.5a5 5 0 0 1 2-4L12 12l3 2.5a5 5 0 0 1 2 4V22',
  book: 'M2 4h6a4 4 0 0 1 4 4v13a3 3 0 0 0-3-3H2zM22 4h-6a4 4 0 0 0-4 4v13a3 3 0 0 1 3-3h7z',
  disk: 'M22 12H2M5.5 5.1 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.5-6.9A2 2 0 0 0 16.8 4H7.2a2 2 0 0 0-1.7 1.1zM6 16h.01',
  calendar: 'M8 2v4M16 2v4M3 10h18M5 4h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2z',
  download: 'M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4M7 10l5 5 5-5M12 15V3',
  folder: 'M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z',
  log: 'M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8zM14 2v6h6M16 13H8M16 17H8',
  trash: 'M3 6h18M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2',
  done: 'M22 11.1V12a10 10 0 1 1-5.9-9.1M22 4 12 14l-3-3',
  failed: 'M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20zM15 9l-6 6M9 9l6 6',
  cancelled: 'M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20zM4.9 4.9l14.2 14.2',
  alert: 'M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0zM12 9v4M12 17h.01',
  retry: 'M1 4v6h6M3.5 15a9 9 0 1 0 2.1-9.4L1 10',
  close: 'M18 6 6 18M6 6l12 12',
  pause: 'M6 4h4v16H6zM14 4h4v16h-4z',
  play: 'M6 3l14 9-14 9z',
  chapters: 'M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01',
  grid: 'M3 3h7v7H3zM14 3h7v7h-7zM14 14h7v7h-7zM3 14h7v7H3z',
  filter: 'M22 3H2l8 9.5V19l4 2v-8.5z',
  sort: 'M3 6h13M3 12h9M3 18h5M19 8v12M16 17l3 3 3-3',
};
const SVG_NS = 'http://www.w3.org/2000/svg';
function icon(name) {
  const svg = document.createElementNS(SVG_NS, 'svg');
  for (const [k, v] of Object.entries({ viewBox: '0 0 24 24', class: `ic ic-${name}`, fill: 'none', stroke: 'currentColor',
    'stroke-width': '2', 'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true' })) svg.setAttribute(k, v);
  const path = document.createElementNS(SVG_NS, 'path');
  path.setAttribute('d', ICONS[name]);
  svg.append(path);
  return svg;
}
// An icon with a short value; the title says what it is.
const metaItem = (name, text, title) => h('span', { class: 'mi', title }, icon(name), text);

function fmtWords(n) {
  if (!n) return '';
  return n >= 10000 ? `${(n / 10000).toFixed(1).replace(/\.0$/, '')} 萬字` : `${n} 字`;
}

function lsGet(k) { try { return localStorage.getItem(k); } catch { return null; } }
function lsSet(k, v) { try { localStorage.setItem(k, v); } catch { /* storage unavailable */ } }

// ---------- api / toast ----------

// Links from server data may come from upstream sites; only web addresses are
// followed, so a javascript: or data: URL never becomes a link.
function safeHttpUrl(value) {
  if (typeof value !== 'string') return null;
  try {
    const u = new URL(value, location.href);
    return u.protocol === 'http:' || u.protocol === 'https:' ? u.href : null;
  } catch { return null; }
}

// An error stays until dismissed, since a failure can be missed in a few
// seconds; other messages leave on their own.
function toast(msg, kind, link) {
  const isError = kind === 'error';
  const el = h('div', { class: 'toast' + (isError ? ' error' : ''), role: isError ? 'alert' : 'status' }, msg);
  if (link) el.append(h('a', { href: link.href }, link.text));
  if (isError) el.append(h('button', { type: 'button', class: 'toast-close', 'aria-label': '關閉訊息', onclick: () => el.remove() }, '×'));
  $('#toasts').append(el);
  if (!isError) setTimeout(() => el.remove(), 4000);
}

// Asks before an action the user may not mean, in the page's own dialog:
// the browser's confirm() looks like a warning from a web site and is titled
// with the server's address. Resolves true only for the OK button.
function ask({ title, body = '', ok = '確定', danger = false }) {
  const dlg = $('#dlg-confirm');
  $('#confirm-title').textContent = title;
  const text = $('#confirm-body');
  text.textContent = body;
  text.hidden = !body;
  const btn = $('#btn-confirm-ok');
  btn.textContent = ok;
  btn.className = danger ? 'btn danger' : 'btn primary';
  dlg.returnValue = '';
  return new Promise((resolve) => {
    dlg.addEventListener('close', () => resolve(dlg.returnValue === 'ok'), { once: true });
    dlg.showModal();
    // Enter confirms a harmless action; a destructive one starts on 取消.
    if (!danger) btn.focus();
  });
}

async function api(path, { method = 'GET', body, quiet = false, text = false } = {}) {
  let res;
  try {
    res = await fetch(path, {
      method,
      headers: body !== undefined ? { 'Content-Type': 'application/json' } : undefined,
      body: body !== undefined ? JSON.stringify(body) : undefined,
    });
  } catch {
    const err = new Error('無法連線到伺服器');
    if (!quiet) toast(err.message, 'error');
    throw err;
  }
  const isJson = (res.headers.get('content-type') || '').includes('json');
  const data = text ? await res.text() : isJson ? await res.json().catch(() => null) : await res.text();
  if (!res.ok) {
    const err = new Error(data?.error || `操作失敗（${res.status}）`);
    if (!quiet) toast(err.message, 'error');
    throw err;
  }
  return data;
}

// ---------- state ----------

const state = {
  tab: 'search',
  q: '',
  bookId: null,
  status: null,
  results: null,
  searching: false,
  indexingShown: false,
  jobs: [],
  library: null,
  follows: null,
  libFilter: '',
  libScript: lsGet('lang') === 'cn' ? 'original' : 'tw',
  followOpen: new Set(),
  followCheck: null,
  followPoll: null,
  libSource: 'all',
  libEdition: 'all',
  libSel: new Set(),
  libOpen: new Set(),
  libSort: lsGet('libSort') || 'recent',
  libView: lsGet('libView') === 'list' ? 'list' : 'grid',
  // Covers per row in the grid; the default fits the screen.
  libCols: Number(lsGet('libCols')) || Math.max(3, Math.min(8, Math.round(window.innerWidth / 190))),
  // Script of this browser: 'tw' (default) or 'cn'.
  lang: lsGet('lang') === 'cn' ? 'cn' : 'tw',
  searchSource: 'all',
};

const settings = () => state.status?.settings || { defaultMerge: false };

// Short source names for chips; full names come from /api/status.
const SOURCE_SHORT = { bilinovel: '嗶哩', wenku8: '輕庫' };
const sourceShort = (s) => SOURCE_SHORT[s] || s;
const bookHref = (source, id) => `#/book/${encodeURIComponent(source)}/${encodeURIComponent(id)}`;
const sourceChip = (s, label) => h('span', { class: 'chip src', 'data-src': s, title: label || '' }, sourceShort(s));

// ---------- routing ----------

const TABS = ['search', 'jobs', 'library', 'follows'];


function parseHash() {
  const raw = location.hash.replace(/^#\/?/, '');
  const [path, query = ''] = raw.split('?');
  const parts = path.split('/');
  const params = new URLSearchParams(query);
  if (parts[0] === 'book' && parts[1]) {
    // Links from before multiple sources were bilinovel ids only.
    const [source, id] = parts[2] ? [parts[1], parts[2]] : ['bilinovel', parts[1]];
    try {
      return { book: `${decodeURIComponent(source)}/${decodeURIComponent(id)}` };
    } catch {
      // A truncated or hand-edited link must not stop the page from starting.
      return { tab: 'search', q: '' };
    }
  }
  return { tab: TABS.includes(parts[0]) ? parts[0] : 'search', q: params.get('q') || '' };
}

function tabHash(tab = state.tab) {
  return tab === 'search' && state.q ? `#/search?q=${encodeURIComponent(state.q)}` : `#/${tab}`;
}

function applyRoute() {
  const r = parseHash();
  if (r.book) {
    state.bookId = r.book;
  } else {
    state.bookId = null;
    state.tab = r.tab;
    if (r.tab === 'search' && r.q !== state.q) {
      state.q = r.q;
      $('#q').value = r.q;
      runSearch(r.q);
    }
  }
  renderTabs();
  syncPanel();
}

function renderTabs() {
  for (const a of document.querySelectorAll('.tabs a')) {
    const on = a.dataset.tab === state.tab;
    if (a.dataset.tab === 'search') a.setAttribute('href', tabHash('search'));
    a.classList.toggle('active', on);
    if (on) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current');
  }
  for (const v of document.querySelectorAll('[data-view]')) v.hidden = v.dataset.view !== state.tab;
  if (state.tab === 'jobs') renderJobs(true);
  if (state.tab === 'library') loadLibrary();
  if (state.tab === 'follows') loadFollows();
  if (state.tab === 'search') renderSearch();
}

// ---------- status / banner ----------

async function loadStatus() {
  try {
    state.status = await api('/api/status', { quiet: true });
  } catch { return; }
  renderStatus();
}

// A source's first pass over its catalog: until it ends, search misses the
// books not reached yet. Later passes only refresh a complete catalog.
const firstIndexing = (ix) => ix.state === 'building' && !ix.lastUpdated;

// What to tell the user while a first pass runs, or null.
function indexingNote() {
  const building = Object.values(state.status?.indexes || {}).some(firstIndexing);
  return building ? '首次建立書目需要數小時，期間搜尋結果不完整；找不到的書可以直接貼上書籍網址。' : null;
}

function renderStatus() {
  const s = state.status;
  if (!s) return;
  const badge = (id, n) => { const b = $(id); b.hidden = !n; b.textContent = n || ''; };
  badge('#badge-jobs', s.counts?.activeJobs);
  badge('#badge-follows', s.counts?.followUpdates);

  // One line per source whose index is being built or failed.
  const line = $('#index-line');
  const notes = [];
  let warn = false;
  for (const ix of Object.values(s.indexes || {})) {
    if (ix.state === 'building' || ix.state === 'updating') {
      // wenku8 is indexed by probing ids one by one, so its end is unknown
      // until enough ids in a row are missing; listing pages have a total.
      const byId = ix.pagesTotal > 1000;
      const what = firstIndexing(ix) ? '首次建立書目' : '書目更新中';
      notes.push(byId
        ? `${ix.label}${what}：已檢查 ${ix.pagesDone.toLocaleString()} 個書號，收錄 ${ix.bookCount.toLocaleString()} 本`
        : `${ix.label}${what}：${ix.pagesDone}/${ix.pagesTotal} 頁，收錄 ${ix.bookCount.toLocaleString()} 本`);
    } else if (ix.state === 'error') {
      warn = true;
      notes.push(`${ix.label}書目更新失敗${ix.error ? '：' + ix.error : ''}，目前收錄 ${ix.bookCount || 0} 本`);
    }
  }
  const first = indexingNote();
  if (first) notes.push(first);
  line.classList.toggle('warn', warn);
  line.hidden = !notes.length;
  line.textContent = notes.join('　');
  // The search view explains an incomplete catalog too.
  if (state.tab === 'search' && !!first !== state.indexingShown) renderSearch();

  renderHealth(s);
  renderLibraryLocation(s);
  renderAppUpdate(s);

  // One line per engine that is behind its upstream; a dismissed notice comes
  // back when any engine gets a newer version.
  const behind = Object.entries(s.upstream?.engines || {}).filter(([, e]) => e.updateAvailable && e.latest);
  const behindKey = behind.map(([id, e]) => `${id}@${e.latest}`).join(',');
  const banner = $('#banner');
  if (behind.length && lsGet('dismissedUpdate') !== behindKey) {
    banner.hidden = false;
    clear(banner,
      h('span', {}, behind.map(([id, e]) =>
        `${e.name || id} 有新版本 ${e.latest}（目前 ${e.current}）。在伺服器執行 scripts/update.sh ${id} ${e.latest} 更新。`).join('')),
      h('button', { type: 'button', 'aria-label': '關閉提示', onclick: () => { lsSet('dismissedUpdate', behindKey); banner.hidden = true; updateTopHeight(); } }, '×'));
  } else {
    banner.hidden = true;
  }
  updateTopHeight();
}

// Sources the server found failing (daily check or repeated failures). A
// dismissed warning comes back when another source fails or one fails again.
function renderHealth(s) {
  const failing = Object.entries(s.health || {}).filter(([, v]) => v && v.ok === false);
  const el = $('#health-banner');
  const key = failing.map(([src, v]) => `${src}@${v.since}`).join(',');
  if (!failing.length || lsGet('dismissedHealth') === key) {
    el.hidden = true;
    return;
  }
  const shorten = (t) => (t.length > 120 ? t.slice(0, 120) + '…' : t);
  const lines = failing.map(([src, v]) => `${s.sources?.[src] || src}目前可能無法使用` +
    (v.since ? `（${fmtWhen(v.since)} 起）` : '') + `：${shorten(v.reason || '原因不明')}`);
  el.hidden = false;
  clear(el,
    h('span', {}, lines.join('；') + '。搜尋本機書目不受影響，下載和探查可能失敗；恢復後這則提示會自動消失。'),
    h('button', { type: 'button', 'aria-label': '關閉提示', onclick: () => { lsSet('dismissedHealth', key); el.hidden = true; updateTopHeight(); } }, '×'));
}

// The Windows build: its reader catalog serves this computer only, so it is
// not offered, and its library folder can be moved.
function renderLibraryLocation(s) {
  $('#opds-sec').hidden = !!s.bundle;
  // The server cannot tell which address other devices reach it by (in
  // Docker it sees only the container's). The deployment may state it;
  // otherwise the host part is left to fill in and there is nothing to copy.
  $('#opds-lan').hidden = !s.readerPort;
  if (s.readerPort) {
    const root = s.readerUrl || `http://主機位址:${s.readerPort}`;
    $('#opds-lan-url').textContent = `${root}/opds/${state.lang === 'cn' ? 'cn' : 'tw'}`;
    $('#btn-opds-lan-copy').hidden = !s.readerUrl;
    $('#opds-lan-note').textContent = '同一個區域網路上的閱讀器請改用下面的網址，它只提供書目和檔案下載。' +
      (s.readerUrl ? '' : '把「主機位址」換成這台主機的區域網路 IP；設定 OPDS_URL 後這裡會顯示完整網址。');
  }
  $('#library-sec').hidden = !s.library;
  const lib = s.library;
  const el = $('#library-banner');
  el.hidden = !lib || lib.available;
  if (!el.hidden) {
    clear(el, h('span', {}, `書庫位置 ${lib.dir} 無法使用，可能是外接硬碟沒有接上。接上後，等待中的下載會自動繼續；也可以在設定裡更改書庫位置。`));
  }
  if (lib && $('#dlg-settings').open) drawLibraryLocation();
}

function updateTopHeight() {
  document.documentElement.style.setProperty('--top-h', $('#top').offsetHeight + 'px');
}

// ---------- search ----------

let searchSeq = 0;

async function runSearch(q, { openFirst = false } = {}) {
  q = q.trim();
  const seq = ++searchSeq;
  if (!q) {
    state.results = null;
    state.searching = false;
    renderSearch();
    return;
  }
  state.searching = true;
  renderSearch();
  try {
    const res = await api('/api/search?q=' + encodeURIComponent(q), { quiet: true });
    if (seq !== searchSeq) return;
    state.searching = false;
    if (res.type === 'book') {
      state.results = null;
      renderSearch();
      location.hash = bookHref(res.source, res.id);
      return;
    }
    state.results = res.items || [];
    renderSearch();
    if (openFirst && state.results.length) location.hash = resultHref(state.results[0]);
  } catch (e) {
    if (seq !== searchSeq) return;
    state.searching = false;
    state.results = null;
    renderSearch(e.message);
  }
}

function coverImg(book, cls = 'cover') {
  const img = h('img', { class: cls, src: book.cover, alt: '', loading: 'lazy', width: 60, height: 80 });
  img.addEventListener('error', () => img.removeAttribute('src'), { once: true });
  return img;
}

// A result opens in the filtered source, else bilinovel when it has the
// work (richer metadata); the book page shows every source either way.
function resultHref(b) {
  const pick = state.searchSource !== 'all' && b.sources?.find((x) => x.source === state.searchSource);
  const src = pick || b.sources?.find((x) => x.source === 'bilinovel') || b.sources?.[0] || b;
  return bookHref(src.source, src.id);
}

const searchSources = () => Object.keys(state.status?.sources || SOURCE_SHORT);

const resultKey = (b) => resultHref(b).replace('#/book/', '');

function renderSearch(error) {
  const view = $('#view-search');
  const indexing = indexingNote();
  state.indexingShown = !!indexing;
  if (error) return clear(view, h('div', { class: 'empty' }, error));
  if (state.searching && !state.results) return clear(view, h('div', { class: 'empty' }, '搜尋中…'));
  if (state.results == null) {
    return clear(view, h('div', { class: 'empty' },
      h('p', {}, '輸入書名或作者即可搜尋。'),
      h('p', { class: 'small' }, '也可以直接貼上書籍網址。'),
      indexing ? h('p', { class: 'small indexing-note' }, indexing) : null));
  }
  const only = state.searchSource;
  const shown = only === 'all' ? state.results : state.results.filter((b) => b.sources?.some((x) => x.source === only));
  const filter = h('div', { class: 'seg search-src', role: 'group', 'aria-label': '搜尋來源' },
    [['all', '全部'], ...searchSources().map((x) => [x, sourceShort(x)])].map(([key, label]) => h('button', {
      type: 'button', class: only === key ? 'on' : '', 'aria-pressed': String(only === key), 'data-src': key === 'all' ? null : key,
      onclick: () => { state.searchSource = key; renderSearch(); },
    }, label)));
  if (!shown.length) return clear(view, state.results.length ? filter : null, h('div', { class: 'empty' },
    h('p', {}, '找不到符合的書'),
    indexing ? h('p', { class: 'small indexing-note' }, indexing) : null));
  clear(view, filter, h('ul', { class: 'results' }, shown.map((b) => h('li', {},
    h('a', { class: 'card book-card' + (decodeURIComponent(resultKey(b)) === state.bookId ? ' active' : ''), href: resultHref(b) },
      coverImg(b),
      h('div', { class: 'info' },
        h('div', { class: 't' }, b.title),
        h('div', { class: 'meta' }, [b.author, fmtWords(b.words)].filter(Boolean).join(' · ')),
        h('div', { class: 'chips' },
          statusBadges(b.status),
          (b.sources || []).map((x) => h('span', { class: 'chip src' + (x.blocked ? ' blocked' : ''), 'data-src': x.source, title: x.blocked ? `${x.label}（已因版權下架）` : x.label }, sourceShort(x.source))),
          (b.tags || []).slice(0, 3).map((t) => h('span', { class: 'chip' }, t)))))))));
}

// Serial status and site badges (e.g. 已動畫化) are facts about the book, not
// genre tags, so they get their own solid style.
function statusBadges(status, extra = []) {
  const kind = { '完結': 'done', '連載': 'ongoing' }[status];
  return [
    status ? h('span', { class: 'state-tag ' + (kind || 'extra') }, status) : null,
    extra.map((b) => h('span', { class: 'state-tag extra' }, b)),
  ];
}

// ---------- book panel ----------

let bk = null; // current book session
let lastFocus = null;

const panel = $('#panel');

function syncPanel() {
  const id = state.bookId;
  if (!id) {
    if (!panel.hidden) {
      panel.hidden = true;
      document.body.classList.remove('has-panel');
      document.body.style.overflow = '';
      if (bk) clearTimeout(bk.probeTimer);
      bk = null;
      if (lastFocus && document.contains(lastFocus)) lastFocus.focus();
      lastFocus = null;
      if (state.tab === 'search') renderSearch();
      markOpenTile();
    }
    return;
  }
  if (bk && bk.id === id) return;
  if (panel.hidden) lastFocus = document.activeElement;
  if (bk) { clearTimeout(bk.probeTimer); clearTimeout(bk.pendingTimer); }
  bk = { id, data: null, selected: new Set(), choice: new Map(), userPicked: new Set(), touched: false, opts: null, error: null,
    introOpen: false, linkOpen: false, view: 'all', probe: null, probeTimer: null, pendingTimer: null, pendingTries: 0, redraw: null,
    filesEl: null, filesOpen: false };
  panel.hidden = false;
  document.body.classList.add('has-panel');
  document.body.style.overflow = window.matchMedia('(min-width: 900px)').matches ? '' : 'hidden';
  updateTopHeight();
  loadBook();
  // The panel lists the work's downloaded files from the library.
  if (!state.library) loadLibrary(true);
  if (state.tab === 'search') renderSearch();
  markOpenTile();
}

function closePanel() {
  location.hash = tabHash();
}

const fetchBook = (session) => {
  const [source, id] = session.id.split('/');
  return api(`/api/books/${encodeURIComponent(source)}/${encodeURIComponent(id)}`, { quiet: true });
};

async function loadBook() {
  const session = bk;
  clearTimeout(session.pendingTimer);
  session.pendingTries = 0;
  renderPanel();
  panel.focus({ preventScroll: true });
  try {
    const data = await fetchBook(session);
    if (bk !== session) return;
    session.data = data;
    const s = settings();
    session.opts = { merge: s.defaultMerge, traditional: state.lang !== 'cn' };
    session.choice = new Map(data.rows.map((r) => [r.key, r.recommended?.source || r.preferred]));
    applyDefaultSelection();
    pollProbe(session, true);
    refetchPending(session);
  } catch (e) {
    if (bk !== session) return;
    session.error = e.message;
  }
  renderPanel();
}

// The server answers without a source it is still looking up (marked pending)
// rather than hold the page; ask again until it arrives. Repeated requests
// share the server's one lookup, so they add no requests to the site.
const PENDING_RETRY_MS = 3000;
const PENDING_MAX_TRIES = 60;

function refetchPending(session) {
  clearTimeout(session.pendingTimer);
  if (!session.data?.sources.some((x) => x.pending) || session.pendingTries >= PENDING_MAX_TRIES) return;
  session.pendingTimer = setTimeout(async () => {
    if (bk !== session) return;
    session.pendingTries++;
    try {
      const data = await fetchBook(session);
      if (bk !== session) return;
      adoptBookUpdate(session, data);
    } catch { /* keep what is shown and try again */ }
    refetchPending(session);
  }, PENDING_RETRY_MS);
}

const pendingSources = (data) => data.sources.filter((x) => x.pending).map((x) => x.source).join();

// Takes a newer answer for the open book once a pending source has settled,
// keeping what the user already picked. Rebuilding the panel for nothing new
// would throw away input in progress.
function adoptBookUpdate(session, data) {
  if (pendingSources(data) === pendingSources(session.data)) return;
  session.data = data;
  for (const row of data.rows) {
    const mine = session.choice.get(row.key);
    if (!session.userPicked.has(row.key) || !row.cells[mine]) {
      session.userPicked.delete(row.key);
      session.choice.set(row.key, row.recommended?.source || row.preferred);
    }
  }
  if (session.touched) {
    const keys = new Set(data.rows.filter(rowAvailable).map((r) => r.key));
    session.selected = new Set([...session.selected].filter((k) => keys.has(k)));
  } else {
    applyDefaultSelection();
  }
  // Rows are rebuilt, so a probe still running fills them again on its next poll.
  renderPanel();
}

function targetVariant() { return bk.opts.traditional ? 'tw' : 'original'; }

// The cell a row downloads from: the user's pick, else the preferred source.
function chosenCell(row) {
  const src = bk.choice.get(row.key);
  return [src, row.cells[src]];
}

// A row counts as downloaded when any source's copy of it is.
const rowDownloaded = (row, v) => Object.values(row.cells).some((c) => c.downloaded?.[v]);

// Withdrawn copies hold only the site's copyright notice; a row with nothing
// else cannot be downloaded at all.
const rowAvailable = (row) => Object.values(row.cells).some((c) => !c.blocked);

function applyDefaultSelection() {
  const v = targetVariant();
  bk.selected = new Set(bk.data.rows
    .filter((r) => rowAvailable(r) && (!rowDownloaded(r, v) || chosenCell(r)[1].updated))
    .map((r) => r.key));
}

function panelHead() {
  return h('div', { class: 'panel-head' },
    h('button', { type: 'button', class: 'icon-btn', 'aria-label': '關閉書籍面板', title: '關閉 (Esc)', onclick: closePanel },
      h('span', { 'aria-hidden': 'true', style: 'font-size:26px;line-height:1' }, '×')));
}

// Library entries of the open book's work: every source the site lookup or
// the library itself links to it, in both scripts.
function workLibraryBooks() {
  if (!bk || !state.library) return [];
  const [source, id] = bk.id.split('/');
  const refs = new Set([`${source}:${id}`]);
  for (const x of bk.data?.sources || []) if (x.id) refs.add(`${x.source}:${x.id}`);
  const linked = (b) => (b.refs || []).some((r) => refs.has(r));
  for (const b of state.library) if (linked(b)) for (const r of b.refs) refs.add(r);
  return state.library.filter(linked);
}

// Few enough that the book's information stays within reach.
const PANEL_FILES = 3;

// Downloaded files come from the library, not the sites, so they show before
// the site lookup finishes and stay usable when a site is down.
function panelFiles() {
  const books = workLibraryBooks();
  const files = books.flatMap((b) => b.files).sort((a, c) => c.createdAt.localeCompare(a.createdAt));
  if (!files.length) return h('section', { class: 'panel-files', hidden: true });
  const ids = files.map((f) => f.id);
  const size = files.reduce((n, f) => n + (f.size || 0), 0);
  const shown = bk.filesOpen ? files : files.slice(0, PANEL_FILES);
  const bothScripts = new Set(files.map((f) => f.variant)).size > 1;
  const title = bk.data?.title || books[0].bookTitle;
  return h('section', { class: 'panel-files' },
    h('div', { class: 'sec-head' },
      h('h3', {}, `已下載 ${files.length} 個檔案 · ${fmtSize(size)}`),
      files.length > 1 ? (opensInPlace()
        ? h('button', { type: 'button', class: 'btn link small', title: '在檔案總管中顯示', onclick: () => shellFile('reveal', files[0]) }, '開啟資料夾')
        : h('a', { class: 'btn link small', href: `/api/library/zip?ids=${ids.join(',')}`, download: '' }, '打包 ZIP')) : null,
      h('button', { type: 'button', class: 'btn link small danger', onclick: () => deleteFiles(ids, `刪除「${title}」的 ${ids.length} 個檔案？`) }, '全部刪除')),
    shown.map((f) => libFileRow(f, { scriptChip: bothScripts })),
    files.length > shown.length ? h('button', { type: 'button', class: 'btn link small more-files',
      onclick: () => { bk.filesOpen = true; drawPanelFiles(); } }, `顯示其餘 ${files.length - shown.length} 個檔案`) : null);
}

function drawPanelFiles() {
  if (!bk?.filesEl) return;
  const el = panelFiles();
  bk.filesEl.replaceWith(el);
  bk.filesEl = el;
}

// Outlines the library cover of the book open in the panel.
function markOpenTile() {
  const keys = new Set(workLibraryBooks().map((b) => b.key));
  for (const el of document.querySelectorAll('.lib.tile[data-key]')) el.classList.toggle('current', keys.has(el.dataset.key));
}

function renderPanel() {
  if (!bk) return;
  if (bk.error) {
    bk.filesEl = panelFiles();
    return clear(panel, panelHead(), h('div', { class: 'panel-body' }, h('div', { class: 'err-box' },
      h('p', {}, bk.error),
      h('button', { class: 'btn', type: 'button', onclick: () => { bk.error = null; loadBook(); } }, '重試')),
      bk.filesEl));
  }
  if (!bk.data) {
    // The library already knows the title and cover of a downloaded book.
    const known = workLibraryBooks()[0];
    bk.filesEl = panelFiles();
    return clear(panel, panelHead(), h('div', { class: 'panel-body', 'aria-busy': 'true' },
      known
        ? h('div', { class: 'book-head' },
            coverImg(known, 'cover'),
            h('div', { style: 'min-width:0' },
              h('h2', {}, known.bookTitle),
              known.author ? h('div', { class: 'muted small' }, known.author) : null))
        : h('div', { class: 'book-head' },
            h('div', { class: 'skel', style: 'width:90px;height:120px' }),
            h('div', { style: 'flex:1' },
              h('div', { class: 'skel', style: 'height:22px;width:80%;margin-bottom:10px' }),
              h('div', { class: 'skel', style: 'height:14px;width:50%' }))),
      bk.filesEl,
      h('div', { class: 'skel', style: 'height:60px;margin-bottom:14px' }),
      [1, 2, 3, 4].map(() => h('div', { class: 'skel', style: 'height:38px;margin-bottom:6px' })),
      h('p', { class: 'muted small' }, '正在從站台取得書籍資料…')));
  }

  const d = bk.data;
  const srcs = d.sources.map((x) => x.source);
  bk.filesEl = panelFiles();
  const sourceInfo = Object.fromEntries(d.sources.map((x) => [x.source, x]));
  const countEl = h('span', { class: 'muted small' });
  const dlBtn = h('button', { type: 'button', class: 'btn primary' });
  const mergeInput = h('input', { type: 'checkbox' });
  const mergeLabel = h('label', { class: 'switch' }, mergeInput, h('span', {}, '合併成單一檔案'));
  const volsBox = h('div', { class: 'vols-box' });
  const progEl = h('div', { class: 'probe-prog' });

  const refresh = () => {
    const n = bk.selected.size;
    countEl.textContent = `已選 ${n} / ${d.rows.length} 卷`;
    dlBtn.textContent = `下載 ${n} 卷`;
    dlBtn.disabled = n === 0;
    mergeInput.disabled = n < 2;
    mergeInput.checked = n >= 2 && bk.opts.merge;
  };
  const select = (pred) => { bk.touched = true; bk.selected = new Set(d.rows.filter((r) => rowAvailable(r) && pred(r)).map((r) => r.key)); drawVols(); refresh(); };
  const toggleRow = (row, on) => {
    if (on && !rowAvailable(row)) return;
    bk.touched = true;
    if (on) bk.selected.add(row.key); else bk.selected.delete(row.key);
    drawVols();
    refresh();
  };
  const pick = (row, src) => {
    if (row.cells[src]?.blocked) return;
    bk.choice.set(row.key, src);
    bk.userPicked.add(row.key);
    bk.selected.add(row.key);
    drawVols();
    refresh();
  };

  // One source's copy of a volume: chapters, probe findings and state.
  const cellChips = (src, c, row) => {
    const p = c.probe;
    const v = targetVariant();
    // A recommendation only means something when there is a choice.
    const rec = row.recommended?.source === src && Object.keys(row.cells).length > 1 && !c.blocked;
    const dl = c.downloaded || {};
    return [
      probeChips(p, c),
      dl[v] ? h('span', { class: 'chip ok' }, '已下載') : (dl.tw || dl.original) ? h('span', { class: 'chip ok' }, dl.tw ? '已下載繁體' : '已下載简体') : null,
      c.updated ? h('span', { class: 'chip warn' }, '有更新') : null,
      c.blocked ? h('span', { class: 'chip danger' }, '已下架') : null,
      rec ? h('button', { type: 'button', class: 'chip star', title: row.recommended.reason || '', onclick: (e) => {
        if (row.recommended.reason) { e.stopPropagation(); toast(row.recommended.reason); }
      } }, '建議') : null,
    ];
  };
  // Volume names without the book title most of them start with.
  const shortName = (c) => {
    const name = c.label || c.name;
    for (const t of [d.title, d.rawTitle]) {
      if (t && name.startsWith(t) && name.length > t.length) return name.slice(t.length).trim();
    }
    return name;
  };
  const cellHead = (c) => h('div', { class: 'cell-head' }, h('span', { class: 'vn' }, shortName(c)), h('span', { class: 'cc' }, `${c.chapterCount} 章`));

  // Manual pairing of volumes the automatic rules got wrong.
  const linkVolumes = async (body, done) => {
    try {
      await api(`/api/books/${encodeURIComponent(d.source)}/${encodeURIComponent(d.id)}/volume-link`, { method: 'POST', body });
      toast(done);
      bk.data = null; loadBook();
    } catch { /* toasted */ }
  };
  const firstCell = (row) => { const [src, c] = Object.entries(row.cells)[0]; return { source: src, name: c.name }; };
  const pairSelect = (row, x) => {
    const loners = d.rows.filter((r) => r !== row && r.cells[x] && Object.keys(r.cells).length === 1);
    if (!loners.length) return h('div', { class: 'cell none', 'data-src': x }, '沒有可配對的分卷');
    const sel = h('select', { class: 'pair-pick', 'aria-label': `配對${sourceShort(x)}的分卷` },
      h('option', { value: '' }, '對應到…'),
      loners.map((r) => h('option', { value: r.cells[x].name }, shortName(r.cells[x]))));
    sel.addEventListener('change', () => {
      if (sel.value) linkVolumes({ a: firstCell(row), b: { source: x, name: sel.value }, linked: true }, '已配對');
    });
    return h('div', { class: 'cell none edit', 'data-src': x }, sel);
  };
  const splitButton = (row) => {
    const [[sa, ca], [sb, cb]] = Object.entries(row.cells);
    return h('button', { type: 'button', class: 'icon-btn split-btn', title: '拆開這一列', 'aria-label': '拆開這一列',
      onclick: () => linkVolumes({ a: { source: sa, name: ca.name }, b: { source: sb, name: cb.name }, linked: false }, '已拆開') }, '✕');
  };
  const linkBar = () => h('div', { class: 'link-edit-bar' },
    h('span', { class: 'muted small' }, '在空白格選擇要配對的分卷，或按 ✕ 拆開配錯的一列。'),
    h('span', { class: 'spacer' }),
    d.volumeLinks ? h('button', { type: 'button', class: 'btn small', onclick: async () => {
      if (await ask({ title: `清除 ${d.volumeLinks} 筆手動對應？`, body: '這部作品的分卷會回到自動對應。', ok: '清除' })) {
        linkVolumes({ clear: true }, '已還原自動對應');
      }
    } }, `還原自動（${d.volumeLinks}）`) : null,
    h('button', { type: 'button', class: 'btn small primary', onclick: () => { bk.linkEdit = false; renderPanel(); } }, '完成'));

  const allView = () => h('div', { class: 'cmp-table' + (bk.linkEdit ? ' editing' : ''), style: `--cols:${srcs.length}` },
    bk.linkEdit ? linkBar() : null,
    h('div', { class: 'cmp-head' }, h('span'), srcs.map((x) => h('span', { class: 'src-name', 'data-src': x }, sourceShort(x)))),
    d.rows.map((row) => {
      if (bk.linkEdit) {
        const paired = Object.keys(row.cells).length > 1;
        return h('div', { class: 'cmp-row' + (row.manual ? ' manual' : '') },
          h('div', { class: 'cmp-check' }, paired ? splitButton(row) : null),
          srcs.map((x) => {
            const c = row.cells[x];
            if (!c) return pairSelect(row, x);
            return h('div', { class: 'cell', 'data-src': x }, cellHead(c), row.manual ? h('div', { class: 'cell-chips' }, h('span', { class: 'chip' }, '手動對應')) : null);
          }));
      }
      const available = rowAvailable(row);
      const cb = h('input', { type: 'checkbox', checked: bk.selected.has(row.key), disabled: !available,
        'aria-label': available ? '選取這一卷' : '這一卷已下架，無法下載', onchange: () => toggleRow(row, cb.checked) });
      const chosen = bk.choice.get(row.key);
      return h('div', { class: 'cmp-row' + (bk.selected.has(row.key) ? ' on' : '') + (available ? '' : ' gone') },
        h('label', { class: 'cmp-check', title: available ? null : '所有來源都已下架' }, cb),
        srcs.map((x) => {
          const c = row.cells[x];
          if (!c) return h('div', { class: 'cell none', 'data-src': x }, '—');
          if (c.blocked) {
            return h('div', { class: 'cell gone', 'data-src': x, title: '已下架，只剩版權公告，無法下載' },
              cellHead(c), h('div', { class: 'cell-chips' }, cellChips(x, c, row)));
          }
          return h('button', {
            type: 'button', class: 'cell' + (x === chosen ? ' pick' : ''), 'data-src': x, 'aria-pressed': String(x === chosen),
            'aria-label': `從${sourceShort(x)}下載「${c.label || c.name}」`, onclick: () => pick(row, x),
          }, cellHead(c), h('div', { class: 'cell-chips' }, cellChips(x, c, row)));
        }));
    }));

  // A single source's own volume list, in the site's order.
  const sourceView = (src) => {
    const rows = d.rows.filter((r) => r.cells[src]).sort((a, b) => a.cells[src].index - b.cells[src].index);
    return h('ul', { class: 'vols' }, rows.map((row) => {
      const c = row.cells[src];
      const on = bk.selected.has(row.key) && bk.choice.get(row.key) === src;
      const cb = h('input', { type: 'checkbox', checked: on, disabled: !!c.blocked, onchange: () => {
        if (cb.checked) { bk.choice.set(row.key, src); bk.userPicked.add(row.key); }
        toggleRow(row, cb.checked);
      } });
      return h('li', {}, h('label', {}, cb, h('span', { class: 'name' }, shortName(c), h('span', { class: 'count' }, `  ${c.chapterCount} 章`)), cellChips(src, c, row)));
    }));
  };

  const drawVols = () => clear(volsBox, bk.view === 'all' || !srcs.includes(bk.view) ? allView() : sourceView(bk.view));
  const drawProgress = () => {
    const p = bk.probe;
    if (!p?.total) return clear(progEl);
    const pct = Math.round((p.done / p.total) * 100);
    clear(progEl, p.running
      ? [h('span', {}, `品質探查 ${p.done} / ${p.total} 卷`), h('span', { class: 'prog-bar' }, h('i', { style: `width:${pct}%` })),
        h('span', {}, p.pausedSeconds ? `網站限制請求頻率，約 ${fmtEta(p.pausedSeconds)}後繼續` : p.etaSeconds ? `約 ${fmtEta(p.etaSeconds)}` : '')]
      : h('span', {}, p.done < p.total ? `已探查 ${p.done} / ${p.total} 卷（已暫停，重新開啟書籍可繼續）` : `已探查 ${p.done} / ${p.total} 卷`));
  };
  bk.redraw = () => { drawVols(); drawProgress(); refresh(); };

  const viewSeg = h('div', { class: 'seg', role: 'group', 'aria-label': '顯示來源' },
    [['all', '全部'], ...srcs.map((x) => [x, `${sourceShort(x)} ${sourceInfo[x].pending ? '…' : d.rows.filter((r) => r.cells[x]).length}`])].map(([key, label]) =>
      h('button', { type: 'button', class: bk.view === key ? 'on' : '', 'aria-pressed': String(bk.view === key), 'data-src': key === 'all' ? null : key,
        onclick: () => { bk.view = key; renderPanel(); } }, label)));

  const scriptSeg = h('div', { class: 'seg', role: 'group', 'aria-label': '下載的繁簡' },
    [[true, '繁體'], [false, '简体']].map(([tw, label]) => h('button', {
      type: 'button', class: bk.opts.traditional === tw ? 'on' : '', 'aria-pressed': String(bk.opts.traditional === tw),
      onclick: () => { bk.opts.traditional = tw; if (!bk.touched) applyDefaultSelection(); renderPanel(); },
    }, label)));
  mergeInput.addEventListener('change', () => { bk.opts.merge = mergeInput.checked; });

  // One job per source: an engine downloads from one site only.
  dlBtn.addEventListener('click', async () => {
    const bySource = new Map();
    for (const row of d.rows) {
      if (!bk.selected.has(row.key)) continue;
      const [src, cell] = chosenCell(row);
      if (!bySource.has(src)) bySource.set(src, []);
      bySource.get(src).push(cell.name);
    }
    // Closing the panel during a request drops `bk`, so take what every
    // source's job needs before the first one.
    const session = bk;
    const { merge, traditional } = session.opts;
    dlBtn.disabled = true;
    try {
      for (const [src, volumes] of bySource) {
        await api('/api/jobs', { method: 'POST', body: {
          source: src, bookId: sourceInfo[src].id, bookTitle: d.rawTitle, volumes,
          merge: merge && volumes.length > 1, traditional,
        } });
      }
      const note = bySource.size > 1 && merge ? '（不同來源的卷會各自合併）' : '';
      toast(`已加入下載佇列${note}`, 'ok', { href: '#/jobs', text: '查看' });
    } catch { /* toast already shown */ }
    // Also after a failure: the sources before it are queued.
    pollSoon();
    if (bk === session) refresh();
  });

  // Every source of the work, with manual corrections of the match.
  const linkInput = h('input', { type: 'url', placeholder: '貼上另一個來源的書籍網址', 'aria-label': '另一個來源的書籍網址' });
  const linkBook = async (body) => {
    try {
      await api(`/api/books/${encodeURIComponent(d.source)}/${encodeURIComponent(d.id)}/link`, { method: 'POST', body });
      bk.data = null; bk.linkOpen = false; loadBook();
    } catch { /* toasted */ }
  };
  // Corrections of the automatic cross-source match stay folded away.
  const sourcesBox = h('div', { class: 'sources-box' },
    d.sources.map((x) => h('span', { class: 'src-item', 'data-src': x.source },
      safeHttpUrl(x.url) ? h('a', { class: 'ext', href: safeHttpUrl(x.url), target: '_blank', rel: 'noopener', title: `在新分頁開啟${x.label}` }, x.label, ' ↗') : x.label,
      x.blocked ? h('span', { class: 'chip danger' }, '已下架') : null,
      x.error ? h('span', { class: 'chip warn', title: x.error }, '讀取失敗') : null,
      x.pending ? h('span', { class: 'chip', title: '這個來源回應較慢，讀到後會自動補上' }, '讀取中') : null)),
    h('button', { type: 'button', class: 'btn link small muted', 'aria-expanded': String(bk.linkOpen), onclick: () => { bk.linkOpen = !bk.linkOpen; renderPanel(); } },
      d.sources.length > 1 ? '對應有誤？' : '其他來源也有這本？'),
    bk.linkOpen ? h('div', { class: 'link-box' },
      h('p', { class: 'muted small' }, d.sources.length > 1
        ? '系統依書名和作者自動找出其他來源的同一本書。對錯了可以解除，或貼上正確的書籍網址。'
        : '系統沒找到其他來源的同一本書。可以貼上它在另一個網站的書籍網址。'),
      d.sources.slice(1).map((x) => h('button', { type: 'button', class: 'btn small',
        onclick: async () => {
          if (await ask({ title: `解除和「${x.label}」的對應？`, body: '之後可以貼上正確的書籍網址重新連結。', ok: '解除' })) {
            linkBook({ otherSource: x.source, otherId: x.id, linked: false });
          }
        } },
        `${sourceShort(x.source)}的不是這本`)),
      h('form', { class: 'link-form', onsubmit: (e) => { e.preventDefault(); if (linkInput.value.trim()) linkBook({ url: linkInput.value.trim(), linked: true }); } },
        linkInput, h('button', { type: 'submit', class: 'btn small' }, '連結'))) : null);

  // Following is per work: every source of it is followed together.
  const follows = d.follows || {};
  const followed = Object.keys(follows).length > 0;
  const followCb = h('input', { type: 'checkbox', checked: followed });
  const autoCb = h('input', { type: 'checkbox', checked: Object.values(follows).some((f) => f.autoDownload) });
  const saveFollow = async () => {
    // As for downloads: the panel may close before every source is saved.
    const follow = followCb.checked;
    const options = { autoDownload: autoCb.checked, traditional: bk.opts.traditional, bookTitle: d.rawTitle };
    try {
      const next = {};
      for (const x of d.sources) {
        if (!x.id) continue;
        const url = `/api/follows/${encodeURIComponent(x.source)}/${encodeURIComponent(x.id)}`;
        if (follow) {
          next[x.source] = await api(url, { method: 'PUT', body: options });
        } else if (follows[x.source]) {
          await api(url, { method: 'DELETE' });
        }
      }
      d.follows = next;
    } catch {
      followCb.checked = followed;
      autoCb.checked = Object.values(follows).some((f) => f.autoDownload);
    }
    loadStatus();
  };
  // Auto-download implies following; unfollowing also stops auto-download.
  followCb.addEventListener('change', () => { if (!followCb.checked) autoCb.checked = false; saveFollow(); });
  autoCb.addEventListener('change', () => { if (autoCb.checked) followCb.checked = true; saveFollow(); });

  const intro = h('p', { class: 'intro' + (bk.introOpen ? '' : ' clamp') }, d.intro || '');
  const introBtn = h('button', { type: 'button', class: 'btn link small', onclick: () => {
    bk.introOpen = !bk.introOpen;
    intro.classList.toggle('clamp', !bk.introOpen);
    introBtn.textContent = bk.introOpen ? '收合' : '展開簡介';
  } }, bk.introOpen ? '收合' : '展開簡介');

  clear(panel, panelHead(), h('div', { class: 'panel-body' },
    h('div', { class: 'book-head' },
      coverImg(d, 'cover'),
      h('div', { style: 'min-width:0' },
        h('h2', {}, d.title),
        h('div', { class: 'muted small', style: 'margin-bottom:6px' }, [d.author, d.publisher].filter(Boolean).join(' · ')),
        h('div', { class: 'chips' },
          statusBadges(d.status, d.badges),
          (d.tags || []).map((t) => h('span', { class: 'chip' }, t))))),
    bk.filesEl,
    d.intro ? [intro, introBtn] : null,
    sourcesBox,
    h('div', { class: 'follow-box' },
      h('label', { class: 'switch' }, followCb, h('span', {}, '追蹤作品')),
      h('label', { class: 'switch sub' }, autoCb, h('span', {}, '自動下載新卷'))),
    h('div', { class: 'sec-head' },
      srcs.length > 1 ? viewSeg : h('h3', {}, '分卷'), countEl,
      h('button', { type: 'button', class: 'btn link small', onclick: () => select(() => true) }, '全選'),
      h('button', { type: 'button', class: 'btn link small', onclick: () => {
        const v = targetVariant();
        select((r) => !rowDownloaded(r, v));
      } }, '只選未下載'),
      h('button', { type: 'button', class: 'btn link small', onclick: () => select(() => false) }, '清除'),
      srcs.length > 1 && !bk.linkEdit ? h('button', { type: 'button', class: 'btn link small', title: '分卷配錯或沒配上時手動修正',
        onclick: () => { bk.linkEdit = true; bk.view = 'all'; renderPanel(); } }, '調整對應') : null),
    progEl,
    volsBox,
    // Options live in the sticky bar so they stay visible next to the button
    // even when the volume list is long.
    h('div', { class: 'dl-bar' },
      h('div', { class: 'options' }, scriptSeg, mergeLabel),
      dlBtn)));
  bk.redraw();
  markOpenTile();
}

const fmtEta = (sec) => sec >= 90 ? `${Math.round(sec / 60)} 分鐘` : `${Math.max(5, Math.round(sec / 5) * 5)} 秒`;

// Probe findings for one source's copy of a volume (lib/probe).
function probeChips(p, c) {
  if (!p) {
    return [
      qualityChips(c.quality),
      c.hasIllustrations === false ? h('span', { class: 'chip', title: '目錄裡沒有插圖章節，這卷多半沒有插圖（常見於網譯 web 版）' }, '無插圖') : null,
    ];
  }
  if (p.pending && !p.editions?.length && p.illustrations == null) return h('span', { class: 'chip wait' }, '探查中…');
  const editions = (p.editions || []).filter((e) => EDITIONS[e]);
  const groups = p.groups?.length ? `轉自 ${p.groups.join('、')}` : '';
  return [
    editions.length
      ? editions.map((e) => h('span', { class: `chip ${EDITIONS[e].cls}${p.inferred || p.editionInferred ? ' inferred' : ''}`,
          title: [p.inferred ? '依同書其他卷推測' : p.editionInferred ? '推定：沒有寫明版本，依網友譯者或轉載署名判斷' : '', EDITIONS[e].tip, groups].filter(Boolean).join('；') },
          (p.inferred ? '推測' : '') + EDITIONS[e].label))
      : p.error ? null : h('span', { class: 'chip', title: '沒有找到轉載署名' }, '版本不明'),
    p.illustrations != null
      ? h('span', { class: 'chip', title: p.illustrationsPartial ? '只數了插圖章節的第一頁' : '' }, `插圖 ${p.illustrations}${p.illustrationsPartial ? '+' : ''}`)
      : c.hasIllustrations === false ? h('span', { class: 'chip' }, '無插圖') : null,
    p.imagesDead > 0 ? h('span', { class: 'chip danger', title: '抽查的插圖連結已失效' }, `壞圖 ${p.imagesDead}`) : null,
    p.short ? h('span', { class: 'chip', title: '抽查的第一個正文頁字數很少；可能只是短序章，也可能是缺章或佔位頁' }, '首章很短') : null,
    // The cell shows withdrawal itself (cellChips).
    p.blocked && !c.blocked ? h('span', { class: 'chip danger' }, '已下架') : null,
    p.error ? h('span', { class: 'chip warn', title: p.error }, '探查失敗') : null,
    p.pending ? h('span', { class: 'chip wait' }, '確認中…') : null,
  ];
}

// Starts probing the open book and polls until it settles; the server pauses
// a book's probing when its page stops polling.
async function pollProbe(session, start) {
  if (bk !== session || !session.data) return;
  const [source, id] = session.id.split('/');
  const url = `/api/books/${encodeURIComponent(source)}/${encodeURIComponent(id)}/probe`;
  let res;
  try {
    res = await api(url, { method: start ? 'POST' : 'GET', quiet: true });
  } catch {
    session.probeTimer = setTimeout(() => pollProbe(session, false), 10000);
    return;
  }
  if (bk !== session) return;
  // The server forgot the work (restart or deploy) while it was probing:
  // ask once to start again.
  if (!start && !res.running && !res.total && session.probe?.running && !session.probeRestarted) {
    session.probeRestarted = true;
    return pollProbe(session, true);
  }
  session.probe = res;
  for (const row of session.data.rows) {
    for (const [src, cell] of Object.entries(row.cells)) {
      // The response covers every volume the server knows anything about;
      // a missing one has nothing to show (and is no longer queued).
      const p = res.cells?.[src]?.[cell.name];
      cell.probe = p || null;
      // A probe can find a single volume withdrawn.
      if (p?.blocked) cell.blocked = true;
    }
    if (!rowAvailable(row)) session.selected.delete(row.key);
    const rec = res.recommended?.[row.key];
    if (rec) {
      row.recommended = rec;
      const mine = row.cells[session.choice.get(row.key)];
      if ((!session.userPicked.has(row.key) || mine?.blocked) && row.cells[rec.source]) session.choice.set(row.key, rec.source);
    }
  }
  session.redraw?.();
  if (res.running) session.probeTimer = setTimeout(() => pollProbe(session, false), 2500);
}

// ---------- jobs ----------

let jobTimer = null;
let jobSig = '';
let lastDoneIds = '';

const isActive = (j) => j.status === 'queued' || j.status === 'running' || j.status === 'paused';

async function loadJobs() {
  try {
    const res = await api('/api/jobs', { quiet: true });
    state.jobs = res.jobs || [];
    state.queuePaused = !!res.queuePaused;
  } catch { return; }
  renderJobs();
}

// A hidden tab does not poll; it refreshes once when it becomes visible again.
function schedulePoll() {
  clearTimeout(jobTimer);
  if (document.hidden) return;
  const fast = state.jobs.some((j) => j.status === 'running' || (j.status === 'queued' && !state.queuePaused));
  jobTimer = setTimeout(async () => {
    await Promise.all([loadJobs(), loadStatus()]);
    if (state.tab === 'follows') loadFollows(true);
    schedulePoll();
  }, fast ? 1500 : 10000);
}

// After a change to the queue: the timer pending from an idle queue is slow,
// so read the list now and schedule again from what it holds.
async function pollSoon() {
  await loadJobs();
  schedulePoll();
}

// A library entry is one folder per work and may mix sources, so match by file id.
function jobFiles(job) {
  if (!state.library || !job.downloadIds?.length) return [];
  return state.library.flatMap((b) => b.files).filter((f) => job.downloadIds.includes(f.id));
}

function renderJobs(force) {
  // Polling must not rebuild the list under a card being dragged.
  if (state.tab !== 'jobs' || queueDrag) return;
  const doneIds = state.jobs.filter((j) => j.status === 'done').map((j) => j.id).join(',');
  const sig = JSON.stringify([state.jobs.map((j) => [j.id, j.status, j.progressDone, j.progressTotal, j.currentLabel, j.message]), state.library?.length, doneIds, state.queuePaused]);
  if (!force && sig === jobSig) return;
  jobSig = sig;
  const view = $('#view-jobs');
  if (doneIds && doneIds !== lastDoneIds) {
    lastDoneIds = doneIds;
    loadLibrary(true);
  }
  if (!state.jobs.length) return clear(view, h('div', { class: 'empty' }, '目前沒有下載任務'));
  const active = state.jobs.filter(isActive);
  const ended = state.jobs.filter((j) => !isActive(j));
  clear(view,
    active.length ? [activeHead(active), h('ul', { class: 'list queue' }, active.map((j) => activeJob(j, active)))] : null,
    ended.length ? [endedHead(ended), h('ul', { class: 'card ended' }, ended.map(endedJob))] : null);
  tickElapsed();
}

// ---------- queue reordering ----------

let queueDrag = null;

const queuedItems = (list) => [...list.querySelectorAll('li[data-queued]')];
const queueIds = (list) => queuedItems(list).map((li) => Number(li.dataset.job));

function dragHandle() {
  const btn = h('button', { type: 'button', class: 'drag-handle', title: '拖曳調整順序（也可用上下鍵）', 'aria-label': '調整順序' },
    h('span', { 'aria-hidden': 'true' }, '⠿'));
  btn.addEventListener('pointerdown', startQueueDrag);
  btn.addEventListener('keydown', (e) => {
    if (e.key !== 'ArrowUp' && e.key !== 'ArrowDown') return;
    e.preventDefault();
    const li = btn.closest('li');
    const items = queuedItems(li.parentElement);
    const i = items.indexOf(li);
    const to = items[e.key === 'ArrowUp' ? i - 1 : i + 1];
    if (!to) return;
    const before = queueIds(li.parentElement);
    e.key === 'ArrowUp' ? to.before(li) : to.after(li);
    btn.focus();
    saveQueueOrder(li.parentElement, before);
  });
  return btn;
}

function startQueueDrag(e) {
  if (e.button !== 0) return;
  e.preventDefault();
  const handle = e.currentTarget;
  const li = handle.closest('li');
  const list = li.parentElement;
  handle.setPointerCapture(e.pointerId);
  queueDrag = { li, list, startY: e.pageY, before: queueIds(list) };
  li.classList.add('dragging');

  const move = (ev) => {
    const d = queueDrag;
    // Scroll when the finger nears the top or bottom edge.
    if (ev.clientY < 70) window.scrollBy(0, -12);
    else if (ev.clientY > window.innerHeight - 70) window.scrollBy(0, 12);
    const center = li.getBoundingClientRect().top + li.offsetHeight / 2 + (ev.pageY - d.startY) - currentShift(li);
    const items = queuedItems(list);
    const i = items.indexOf(li);
    const prev = items[i - 1], next = items[i + 1];
    const top = li.offsetTop;
    if (prev && center < mid(prev)) prev.before(li);
    else if (next && center > mid(next)) next.after(li);
    // Keep the card under the pointer after it moved in the DOM.
    d.startY += li.offsetTop - top;
    li.style.transform = `translateY(${ev.pageY - d.startY}px)`;
  };
  const end = () => {
    handle.removeEventListener('pointermove', move);
    handle.removeEventListener('pointerup', end);
    handle.removeEventListener('pointercancel', end);
    li.classList.remove('dragging');
    li.style.transform = '';
    const { before } = queueDrag;
    queueDrag = null;
    saveQueueOrder(list, before);
  };
  handle.addEventListener('pointermove', move);
  handle.addEventListener('pointerup', end);
  handle.addEventListener('pointercancel', end);
}

const currentShift = (li) => new DOMMatrixReadOnly(getComputedStyle(li).transform).m42;
const mid = (el) => el.getBoundingClientRect().top + el.offsetHeight / 2;

async function saveQueueOrder(list, before) {
  const ids = queueIds(list);
  if (ids.join() === before.join()) return renderJobs(true);
  // Mirror the new order locally so the next poll does not flash the old one.
  const rank = new Map(ids.map((id, i) => [id, i]));
  const queued = state.jobs.filter((j) => j.status === 'queued').sort((a, c) => rank.get(a.id) - rank.get(c.id));
  let k = 0;
  state.jobs = state.jobs.map((j) => (j.status === 'queued' ? queued[k++] : j));
  try {
    await api('/api/jobs/reorder', { method: 'POST', body: { ids } });
  } catch { /* toasted; the reload below restores the server order */ }
  loadJobs();
}

async function jobPost(url, body, okText) {
  try {
    const res = await api(url, { method: 'POST', body });
    if (okText) toast(okText(res), 'ok');
    pollSoon(); loadStatus();
  } catch { /* toasted */ }
}

// Pausing all holds the whole queue; resuming all also resumes jobs paused
// one by one.
function activeHead(active) {
  const anyPaused = state.queuePaused || active.some((j) => j.status === 'paused');
  const allPaused = state.queuePaused || active.every((j) => j.status === 'paused');
  return [h('div', { class: 'sec-title' },
    h('h2', {}, `進行中 ${active.length}`),
    anyPaused ? h('button', { type: 'button', class: 'btn small', onclick: () => jobPost('/api/jobs/resume-all', undefined, () => '下載已繼續') },
      icon('play'), ' 全部繼續') : null,
    !allPaused ? h('button', { type: 'button', class: 'btn small', title: '停止目前的下載，之後的任務也先不開始',
      onclick: () => jobPost('/api/jobs/pause-all', undefined, () => '下載已全部暫停') }, icon('pause'), ' 全部暫停') : null,
    active.length > 1 ? h('button', { type: 'button', class: 'btn small danger', onclick: async () => {
      if (await ask({ title: `取消全部 ${active.length} 個任務？`, ok: '全部取消', danger: true })) {
        jobPost('/api/jobs/cancel-all', undefined, (r) => `已取消 ${r.cancelled} 個任務`);
      }
    } }, '全部取消') : null),
  state.queuePaused ? h('p', { class: 'queue-paused' }, icon('pause'), ' 下載已全部暫停，新加入的任務會排隊等待。') : null];
}

function endedHead(ended) {
  const done = ended.filter((j) => j.status === 'done').length;
  const bad = ended.length - done;
  // Only clears records; downloaded files stay in the library.
  const clearBtn = (label, statuses) => h('button', { type: 'button', class: 'btn small', title: '只清除記錄，檔案留在書庫',
    onclick: () => jobPost('/api/jobs/clear', { statuses }, (r) => `已清除 ${r.deleted} 筆記錄`) }, label);
  return h('div', { class: 'sec-title' },
    h('h2', {}, `已結束 ${ended.length}`),
    done && bad ? clearBtn('清除失敗', ['failed', 'cancelled']) : null,
    clearBtn('全部清除', ['done', 'failed', 'cancelled']));
}

// Volume names usually repeat the book title ("魔女之旅 1"); show only the rest.
function shortVolume(title, name) {
  const rest = name.startsWith(title) ? name.slice(title.length).replace(/^[\s:：·\-—]+/, '') : name;
  if (!rest) return '全一卷';
  if (/^\d+$/.test(rest)) return `第 ${rest} 卷`;
  return rest;
}

// Volume number or short name, without the 第…卷 wording.
function volumeTag(title, name) {
  const rest = shortVolume(title, name);
  return rest.replace(/^第 (\d+) 卷$/, '$1');
}

// "27 卷 · 1 – 25" for many volumes, the names themselves for one or two.
function volumeMeta(j) {
  const vols = j.volumes.map((v) => volumeTag(j.bookTitle, v));
  const text = vols.length <= 2 ? vols.join('、') : `${vols.length} 卷 · ${vols[0]} – ${vols[vols.length - 1]}`;
  return metaItem('book', text, j.volumes.map((v) => shortVolume(j.bookTitle, v)).join('、'));
}

function jobTags(j) {
  return [
    sourceChip(j.source, j.sourceLabel),
    j.traditional ? null : h('span', { class: 'chip' }, '简'),
    j.merge ? h('span', { class: 'chip' }, '合併') : null,
    j.origin === 'follow' ? h('span', { class: 'chip' }, '自動') : null,
  ];
}

const bookLink = (j) => h('a', { class: 'title', href: bookHref(j.source, j.bookId), title: '開啟書籍' }, j.bookTitle);

function activeJob(j, active) {
  const pct = j.progressTotal ? Math.min(100, Math.round((j.progressDone / j.progressTotal) * 100)) : 0;
  const queued = active.filter((x) => x.status === 'queued');
  const movable = j.status === 'queued' && queued.length > 1;
  const cancel = h('button', { type: 'button', class: 'btn small ghost icon-only', title: '取消', 'aria-label': '取消',
    onclick: () => jobPost(`/api/jobs/${j.id}/cancel`) }, icon('close'));
  const toggle = j.status === 'paused'
    ? h('button', { type: 'button', class: 'btn small ghost icon-only js-resume', title: '繼續', 'aria-label': '繼續',
      onclick: () => jobPost(`/api/jobs/${j.id}/resume`) }, icon('play'))
    : h('button', { type: 'button', class: 'btn small ghost icon-only js-pause', title: j.status === 'running' ? '暫停（這一卷之後會重新下載）' : '暫停', 'aria-label': '暫停',
      onclick: () => jobPost(`/api/jobs/${j.id}/pause`) }, icon('pause'));
  const head = h('div', { class: 'row-top' }, movable ? dragHandle() : null,
    j.status === 'queued' ? h('span', { class: 'qpos', title: `排隊第 ${queued.indexOf(j) + 1} 位` }, `#${queued.indexOf(j) + 1}`) : null,
    j.status === 'paused' ? h('span', { class: 'qpos', title: '已暫停' }, icon('pause')) : null,
    bookLink(j), jobTags(j), h('span', { class: 'spacer' }), toggle, cancel);
  if (j.status === 'queued') {
    return h('li', { class: 'card row queued', 'data-job': j.id, 'data-queued': '' }, head, h('div', { class: 'meta' }, volumeMeta(j)));
  }
  if (j.status === 'paused') {
    return h('li', { class: 'card row paused', 'data-job': j.id }, head,
      h('div', { class: 'meta' }, volumeMeta(j),
        j.progressTotal ? metaItem('chapters', `${j.progressDone} / ${j.progressTotal}`, '已完成的分卷章數 / 總章數') : null,
        h('span', { class: 'mi' }, '已暫停')));
  }
  // Position of the volume being packed, e.g. 10 / 27.
  const at = j.currentLabel ? j.volumes.indexOf(j.currentLabel) : -1;
  const current = at >= 0 && j.volumes.length > 1
    ? metaItem('book', `${at + 1} / ${j.volumes.length}`, `正在下載 ${shortVolume(j.bookTitle, j.currentLabel)}`)
    : j.currentLabel ? metaItem('book', volumeTag(j.bookTitle, j.currentLabel), '正在下載') : volumeMeta(j);
  return h('li', { class: 'card row running', 'data-job': j.id }, head,
    h('div', { class: 'prog-line' },
      h('div', { class: 'progress' + (j.progressTotal ? '' : ' indet'), role: 'progressbar', 'aria-valuemin': 0, 'aria-valuemax': 100, 'aria-valuenow': pct }, h('i', { style: `width:${pct}%` })),
      h('span', { class: 'pct' }, j.progressTotal ? `${pct}%` : '')),
    h('div', { class: 'meta' },
      current,
      j.progressTotal ? metaItem('chapters', `${j.progressDone} / ${j.progressTotal}`, '已下載章數 / 總章數') : h('span', { class: 'mi' }, '準備中'),
      h('span', { class: 'js-elapsed', 'data-start': j.startedAt || '', 'data-done': j.progressDone, 'data-base': j.progressBase || 0, 'data-total': j.progressTotal },
        h('span', { class: 'mi', title: '已用時間' }, icon('clock'), h('span', { class: 't-el' })),
        h('span', { class: 'mi', title: '預估剩餘時間' }, icon('hourglass'), h('span', { class: 't-eta' })))));
}

const STATUS_TITLE = { done: '已完成', failed: '失敗', cancelled: '已取消' };

function endedJob(j) {
  const files = jobFiles(j);
  const size = files.reduce((n, f) => n + (f.size || 0), 0);
  const failed = j.status === 'failed' || j.status === 'cancelled';
  const took = j.status === 'done' && j.startedAt && j.finishedAt ? (new Date(j.finishedAt) - new Date(j.startedAt)) / 1000 : 0;

  let main = null;
  if (j.status === 'done' && files.length && opensInPlace()) {
    main = files.length === 1
      ? h('button', { type: 'button', class: 'btn small primary', title: '開啟檔案', onclick: () => shellFile('open', files[0]) }, icon('book'))
      : h('button', { type: 'button', class: 'btn small primary', title: `在檔案總管中顯示（${files.length} 個檔案）`, onclick: () => shellFile('reveal', files[0]) },
        icon('folder'), ` ${files.length}`);
  } else if (j.status === 'done' && files.length) {
    const href = files.length === 1 ? safeHttpUrl(files[0].url) : `/api/library/zip?ids=${files.map((f) => f.id).join(',')}`;
    main = h('a', { class: 'btn small primary', href, download: '', title: files.length === 1 ? '下載檔案' : `打包下載 ${files.length} 個檔案` },
      icon('download'), files.length > 1 ? ` ${files.length}` : '');
  } else if (failed) {
    main = h('button', { type: 'button', class: 'btn small primary', title: '只重新下載還沒完成的分卷',
      onclick: () => jobPost(`/api/jobs/${j.id}/retry`, undefined, () => '已重新加入下載佇列') }, icon('retry'), ' 重試');
  }
  const note = j.status === 'failed'
    ? h('div', { class: 'msg' }, icon('alert'), ` ${j.message || '未知錯誤'}`)
    : j.status === 'done' && !files.length ? h('div', { class: 'sub' }, '檔案已從書庫刪除')
    : j.status === 'done' && j.missingImages > 0 ? h('div', { class: 'msg warn', title: '站方圖片已失效' }, icon('alert'), ` 缺 ${j.missingImages} 張插圖`)
    : null;

  return h('li', { class: 'ended-row' },
    h('div', { class: 'ended-main' },
      h('div', { class: 'ended-title' },
        h('span', { class: `st st-${j.status}`, title: STATUS_TITLE[j.status] || j.status, role: 'img', 'aria-label': STATUS_TITLE[j.status] || j.status }, icon(STATUS_TITLE[j.status] ? j.status : 'alert')),
        bookLink(j), jobTags(j)),
      h('div', { class: 'meta' },
        volumeMeta(j),
        size ? metaItem('disk', fmtSize(size), '檔案大小') : null,
        metaItem('calendar', fmtWhen(j.finishedAt || j.createdAt), fmtDate(j.finishedAt || j.createdAt)),
        took ? metaItem('clock', fmtClock(took), '下載耗時') : null),
      note),
    h('div', { class: 'ended-actions' },
      main,
      h('button', { type: 'button', class: 'btn small ghost icon-only', title: '下載記錄', 'aria-label': '下載記錄', onclick: () => showLog(j) }, icon('log')),
      h('button', { type: 'button', class: 'btn small ghost icon-only', 'aria-label': '刪除記錄', title: '刪除記錄（檔案留在書庫）', onclick: async () => {
        try { await api(`/api/jobs/${j.id}`, { method: 'DELETE' }); loadJobs(); } catch { /* toasted */ }
      } }, icon('trash'))));
}

// Remaining-time estimate per job id, taken when the chapter count last changed.
// Progress only moves when a chapter completes, so recomputing every second would
// make the estimate grow between chapters; instead it counts down until the next one.
const etaMarks = new Map();

// Elapsed/ETA text is refreshed every second without rebuilding rows (keeps clicks reliable).
function tickElapsed() {
  const now = Date.now();
  const seen = new Set();
  for (const el of document.querySelectorAll('.js-elapsed')) {
    const start = new Date(el.dataset.start).getTime();
    const [elT, etaT] = [el.querySelector('.t-el'), el.querySelector('.t-eta')];
    el.hidden = Number.isNaN(start);
    if (Number.isNaN(start)) continue;
    const id = el.closest('[data-job]')?.dataset.job;
    seen.add(id);
    const elapsed = (now - start) / 1000;
    const done = Number(el.dataset.done), total = Number(el.dataset.total);
    // Chapters stored before a restart do not count towards the speed.
    const ran = done - Number(el.dataset.base || 0);
    elT.textContent = fmtClock(elapsed);
    let eta = '';
    if (ran > 0 && total > done) {
      let mark = etaMarks.get(id);
      if (!mark || mark.done !== done || mark.total !== total) {
        mark = { done, total, at: now, sec: (elapsed / ran) * (total - done) };
        etaMarks.set(id, mark);
      }
      eta = fmtClock(mark.sec - (now - mark.at) / 1000);
    }
    etaT.textContent = eta;
    etaT.parentElement.hidden = !eta;
  }
  for (const id of etaMarks.keys()) if (!seen.has(id)) etaMarks.delete(id);
}
let tickTimer = null;
function startTicker() {
  if (!tickTimer) tickTimer = setInterval(tickElapsed, 1000);
}
function stopTicker() {
  clearInterval(tickTimer);
  tickTimer = null;
}

async function showLog(job) {
  const dlg = $('#dlg-log');
  $('#log-text').textContent = '載入中…';
  dlg.showModal();
  try {
    const text = await api(`/api/jobs/${job.id}/log`, { quiet: true, text: true });
    $('#log-text').textContent = text || '（沒有記錄）';
  } catch (e) {
    $('#log-text').textContent = e.message;
  }
}

// ---------- library ----------

async function loadLibrary(silent) {
  try {
    const [res, fol] = await Promise.all([
      api('/api/library', { quiet: true }),
      state.follows ? null : api('/api/follows', { quiet: true }).catch(() => null),
    ]);
    state.library = res.books || [];
    if (fol) state.follows = fol.follows || [];
  } catch (e) {
    if (!silent && state.tab === 'library') clear($('#view-library'), h('div', { class: 'empty' }, e.message));
    return;
  }
  renderLibrary();
  drawPanelFiles();
  if (state.tab === 'jobs') renderJobs();
}

const LIB_SORTS = [
  ['recent', '最近下載'],
  ['oldest', '最早下載'],
  ['title', '書名'],
  ['author', '作者'],
  ['files', '檔案數'],
  ['size', '容量'],
];
const zhCollator = new Intl.Collator('zh-Hant-TW', { numeric: true });

// Books arrive with files newest first.
function sortBooks(books, key) {
  const latest = (b) => b.files[0].createdAt;
  const earliest = (b) => b.files[b.files.length - 1].createdAt;
  const size = (b) => b.files.reduce((n, f) => n + (f.size || 0), 0);
  const byTitle = (a, c) => zhCollator.compare(a.bookTitle, c.bookTitle);
  const cmp = {
    recent: (a, c) => latest(c).localeCompare(latest(a)),
    oldest: (a, c) => earliest(a).localeCompare(earliest(c)),
    title: byTitle,
    // Books without a known author go last.
    author: (a, c) => (!a.author - !c.author) || zhCollator.compare(a.author || '', c.author || '') || byTitle(a, c),
    files: (a, c) => c.files.length - a.files.length || byTitle(a, c),
    size: (a, c) => size(c) - size(a),
  }[key] || ((a, c) => latest(c).localeCompare(latest(a)));
  return books.sort(cmp);
}

function renderLibrary() {
  if (state.tab !== 'library') return;
  const view = $('#view-library');
  const script = state.libScript;
  const all = (state.library || [])
    .map((b) => ({ ...b, files: [...b.files].sort((a, c) => c.createdAt.localeCompare(a.createdAt)) }))
    .filter((b) => b.files.length);
  const books = sortBooks(all.filter((b) => b.script === script), state.libSort);
  // Books that exist only in the other script can be converted on request.
  const covered = new Set(books.flatMap((b) => b.refs || []));
  const others = all.filter((b) => b.script !== script && !(b.refs || []).some((r) => covered.has(r)));
  const allIds = new Set(books.flatMap((b) => b.files.map((f) => f.id)));
  for (const id of state.libSel) if (!allIds.has(id)) state.libSel.delete(id);
  const scriptSeg = h('div', { class: 'seg', role: 'group', 'aria-label': '書庫繁簡' },
    LIB_SCRIPTS.map(([key, label]) => h('button', {
      type: 'button', class: script === key ? 'on' : '', 'aria-pressed': String(script === key),
      onclick: () => { state.libScript = key; renderLibrary(); },
    }, label)));
  const othersBox = others.length ? h('section', { class: 'lib-others' },
    h('h3', {}, `只有${scriptName(otherScript(script))}版的書`),
    h('ul', { class: 'list' }, others.map((b) => h('li', { class: 'card row lib-other' },
      h('span', { class: 't' }, b.bookTitle),
      h('span', { class: 'muted small' }, `${b.files.length} 個檔案`),
      h('button', { type: 'button', class: 'btn small', onclick: (e) => convertBook(b, script, e.currentTarget) },
        `產生${scriptName(script)}版`))))) : null;
  if (!books.length) {
    return clear(view, h('div', { class: 'toolbar wrap' }, scriptSeg),
      h('div', { class: 'empty' }, all.length ? `${scriptName(script)}書庫是空的。` : '書庫是空的。下載完成的檔案會出現在這裡。'),
      othersBox);
  }

  const grid = state.libView === 'grid';
  const list = h('div', { class: grid ? 'lib-grid' + (state.libCols >= 8 ? ' dense' : '') : 'list', style: grid ? `--cols:${state.libCols}` : null });
  const selBar = h('div', { class: 'sel-bar' });
  const selectAll = h('button', { type: 'button', class: 'btn small' });
  let visible = [];

  const visibleFiles = () => visible.flatMap((b) => b.files);
  const renderSel = () => {
    const ids = [...state.libSel];
    const files = books.flatMap((b) => b.files).filter((f) => state.libSel.has(f.id));
    const allShown = visibleFiles().length > 0 && visibleFiles().every((f) => state.libSel.has(f.id));
    selectAll.textContent = allShown ? '取消全選' : '全選';
    selBar.hidden = ids.length === 0;
    if (!ids.length) return clear(selBar);
    const size = files.reduce((n, f) => n + (f.size || 0), 0);
    const href = ids.length === 1 ? safeHttpUrl(files[0].url) : `/api/library/zip?ids=${ids.join(',')}`;
    clear(selBar,
      h('span', { class: 'sel-count' }, `已選 ${ids.length} 個檔案 · ${fmtSize(size)}`),
      h('span', { class: 'spacer' }),
      h('button', { type: 'button', class: 'btn small', onclick: () => { state.libSel.clear(); renderList(); } }, '取消選取'),
      h('button', { type: 'button', class: 'btn small danger', onclick: () => deleteFiles(ids, `刪除選取的 ${ids.length} 個檔案？`) }, '刪除'),
      ids.length === 1 && opensInPlace()
        ? h('button', { type: 'button', class: 'btn small primary', onclick: () => shellFile('open', files[0]) }, '開啟')
        : h('a', { class: 'btn small primary', href, download: '' }, ids.length === 1 ? '下載' : '打包下載 (ZIP)'));
  };

  const renderList = () => {
    const q = state.libFilter.trim().toLowerCase();
    const { libSource: src, libEdition: ed } = state;
    const keep = (f) => (src === 'all' || f.source === src)
      && (ed === 'all' || fileEditions(f).includes(ed));
    visible = books
      .filter((b) => !q || b.bookTitle.toLowerCase().includes(q))
      .map((b) => ({ ...b, files: b.files.filter(keep) }))
      .filter((b) => b.files.length);
    const autoOpen = !!q || visible.length === 1;
    // A single match opens in the list; a grid tile has nothing to open.
    clear(list, visible.length ? visible.map((b) => libBook(b, autoOpen && !grid, renderList, grid)) : h('div', { class: 'empty' }, '沒有符合的檔案'));
    markOpenTile();
    renderSel();
  };

  selectAll.addEventListener('click', () => {
    const files = visibleFiles();
    const allShown = files.every((f) => state.libSel.has(f.id));
    for (const f of files) allShown ? state.libSel.delete(f.id) : state.libSel.add(f.id);
    renderList();
  });

  const filterInput = h('input', { type: 'search', placeholder: '篩選書名', 'aria-label': '篩選書名', value: state.libFilter });
  filterInput.addEventListener('input', () => { state.libFilter = filterInput.value; renderList(); });
  // Every source with an engine, plus any that only old files still name.
  const sourceLabels = new Map(Object.entries(state.status?.sources || {}));
  for (const f of books.flatMap((b) => b.files)) if (!sourceLabels.has(f.source)) sourceLabels.set(f.source, f.sourceLabel || f.source);
  const pick = (label, key, options) => {
    const sel = h('select', { class: 'sort-sel', 'aria-label': label },
      options.map(([value, text]) => h('option', { value, selected: state[key] === value }, text)));
    sel.addEventListener('change', () => { state[key] = sel.value; renderList(); });
    return sel;
  };
  const sourceSel = pick('來源', 'libSource', [['all', '全部來源'], ...sourceLabels]);
  const editionSel = pick('譯本', 'libEdition', [['all', '全部譯本'], ...Object.entries(EDITIONS).map(([k, e]) => [k, e.label]), ['unknown', '版本不明']]);
  const sortSel = h('select', { class: 'sort-sel', 'aria-label': '排序方式' },
    LIB_SORTS.map(([key, label]) => h('option', { value: key, selected: state.libSort === key }, label)));
  sortSel.addEventListener('change', () => { state.libSort = sortSel.value; lsSet('libSort', state.libSort); renderLibrary(); });
  const viewSeg = h('div', { class: 'seg', role: 'group', 'aria-label': '呈現方式' },
    [['list', '清單'], ['grid', '封面']].map(([key, label]) => h('button', {
      type: 'button', class: state.libView === key ? 'on' : '', 'aria-pressed': String(state.libView === key),
      onclick: () => { state.libView = key; lsSet('libView', key); renderLibrary(); },
    }, label)));
  const colsInput = h('input', { type: 'range', min: 2, max: 10, step: 1, value: state.libCols, 'aria-label': '每列封面數' });
  const colsOut = h('span', { class: 'cols-val' }, String(state.libCols));
  colsInput.addEventListener('input', () => {
    state.libCols = Number(colsInput.value);
    colsOut.textContent = colsInput.value;
    list.style.setProperty('--cols', colsInput.value);
    list.classList.toggle('dense', state.libCols >= 8);
    lsSet('libCols', colsInput.value);
  });
  const colsCtl = grid ? h('label', { class: 'cols-ctl', title: '每列封面數：少則封面大，多則封面小' }, icon('grid'), colsInput, colsOut) : null;
  const total = books.reduce((n, b) => n + b.files.length, 0);
  const totalSize = books.reduce((n, b) => n + b.files.reduce((m, f) => m + (f.size || 0), 0), 0);

  // Scope and search, then filters, then order and display, then actions.
  clear(view,
    h('div', { class: 'lib-toolbar' },
      h('div', { class: 'tb-group tb-scope' }, scriptSeg, filterInput),
      h('div', { class: 'tb-group', role: 'group', 'aria-label': '篩選' }, icon('filter'), sourceSel, editionSel),
      h('div', { class: 'tb-group', role: 'group', 'aria-label': '排序與顯示' }, icon('sort'), sortSel, viewSeg, colsCtl),
      h('div', { class: 'tb-group tb-actions' }, selectAll)),
    h('p', { class: 'muted small lib-sum' }, `${books.length} 本書 · ${total} 個檔案 · ${fmtSize(totalSize)}`),
    list, othersBox, selBar);
  renderList();
}

const LIB_SCRIPTS = [['tw', '繁體書庫'], ['original', '简体书库']];
const scriptName = (v) => (v === 'tw' ? '繁體' : '简体');
const otherScript = (v) => (v === 'tw' ? 'original' : 'tw');

async function convertBook(b, script, btn) {
  btn.disabled = true;
  btn.textContent = '轉換中…';
  try {
    const res = await api('/api/library/convert', { method: 'POST', body: { ids: b.files.map((f) => f.id), variant: script } });
    toast(`已產生 ${res.created} 個${scriptName(script)}檔案`, 'ok');
    loadLibrary();
  } catch {
    btn.disabled = false;
    btn.textContent = `產生${scriptName(script)}版`;
  }
}

async function deleteFiles(ids, question) {
  if (!await ask({ title: question, body: '檔案會從書庫刪除，無法復原。', ok: '刪除', danger: true })) return;
  try {
    const res = await api('/api/library/delete', { method: 'POST', body: { ids } });
    for (const id of ids) state.libSel.delete(id);
    toast(`已刪除 ${res.deleted} 個檔案`, 'ok');
    loadLibrary();
  } catch { /* toasted */ }
}

// Volume count, sources, the edition most files are in, and missing images.
// The edition chip is marked "+" when files differ; its tooltip counts each.
function tileMeta(b) {
  const volumes = new Set(b.files.flatMap((f) => f.volumes)).size;
  const sources = [...new Set(b.files.map((f) => f.source))];
  const counts = {};
  for (const f of b.files) for (const e of fileEditions(f)) counts[e] = (counts[e] || 0) + 1;
  // Ties go to the better edition, in the order EDITIONS lists them.
  const order = Object.keys(EDITIONS);
  const main = order.filter((e) => counts[e]).sort((x, y) => counts[y] - counts[x])[0];
  const mixed = Object.keys(counts).length > 1;
  const inferred = b.files.filter((f) => f.quality?.editionInferred).length;
  const edTip = [...order, 'unknown'].filter((e) => counts[e])
    .map((e) => `${EDITIONS[e]?.label || '版本不明'} ${counts[e]} 個檔案`).join('、')
    + (inferred ? `；其中 ${inferred} 個檔案的譯本是推定` : '');
  const missing = b.files.reduce((n, f) => n + (f.quality?.missingImages || 0), 0);
  return h('span', { class: 'tile-meta' },
    h('span', { title: `${b.files.length} 個檔案` }, `${volumes} 卷`),
    sources.map((x) => h('span', { class: 'sdot', 'data-src': x, title: sourceShort(x) })),
    main ? h('span', { class: `chip ${EDITIONS[main].cls} tile-ed`, title: mixed ? `譯本不一：${edTip}` : `所有檔案的譯本${inferred ? `；其中 ${inferred} 個檔案是推定` : ''}` },
      EDITIONS[main].label + (mixed ? '+' : '')) : null,
    missing ? h('span', { class: 'chip danger', title: `共缺 ${missing} 張插圖` }, '缺圖') : null);
}

// New volumes of a followed work, as a badge on its cover.
function newVolumesBadge(b) {
  const refs = new Set(b.refs || []);
  const n = (state.follows || []).filter((f) => refs.has(`${f.source}:${f.bookId}`))
    .reduce((sum, f) => sum + (f.newVolumes?.length || 0), 0);
  return n ? h('span', { class: 'tile-new', title: `追蹤中，有 ${n} 卷還沒下載` }, `+${n}`) : null;
}

// The Windows app window opens library files where they are, since the
// library sits on the same computer and a download would only copy them.
// A browser, including the app's fallback, downloads them.
const opensInPlace = () => !!(appHost && state.status?.library);

function libraryFilePath(f) {
  const dir = state.status.library.dir.replace(/[\\/]+$/, '');
  return `${dir}\\${f.path.split('/').join('\\')}`;
}

function shellFile(action, f) {
  if (!state.status.library.available) {
    toast('書庫位置無法使用，請先接上它所在的磁碟', 'error');
    return;
  }
  appHost.postMessage(`shell:${action}:${libraryFilePath(f)}`);
}

// One downloaded file: name and facts, then save and delete. [pick] is the
// selection checkbox, which only the library list has.
function libFileRow(f, { pick = null, scriptChip = false } = {}) {
  const name = h('div', { class: 'f-name' },
    f.merged ? '合併檔　' : '', f.volumes.join('、'),
    h('div', { class: 'f-meta' }, [fmtSize(f.size), fmtDate(f.createdAt), f.quality ? `插圖 ${f.quality.images} 張` : ''].filter(Boolean).join(' · ')));
  return h('div', { class: 'file' },
    pick ? h('label', { class: 'f-pick' }, pick, name) : name,
    sourceChip(f.source, f.sourceLabel),
    scriptChip ? h('span', { class: 'chip' }, f.variant === 'tw' ? '繁體' : '简体') : null,
    qualityChips(f.quality),
    opensInPlace() ? [
      h('button', { type: 'button', class: 'btn small primary f-dl', onclick: () => shellFile('open', f) }, '開啟'),
      h('button', { type: 'button', class: 'btn small', title: '在檔案總管中顯示', onclick: () => shellFile('reveal', f) }, '資料夾'),
    ] : h('a', { class: 'btn small primary f-dl', href: safeHttpUrl(f.url), download: '' }, '下載'),
    h('button', { type: 'button', class: 'btn small danger', onclick: () => deleteFiles([f.id], `刪除「${f.volumes.join('、')}」的${f.variant === 'tw' ? '' : '简体'}檔案？`) }, '刪除'));
}

function libBook(b, autoOpen, rerender, tile = false) {
  const ids = b.files.map((f) => f.id);
  const picked = ids.filter((id) => state.libSel.has(id)).length;
  const bookCb = h('input', { type: 'checkbox', 'aria-label': `選取「${b.bookTitle}」的全部檔案`, checked: picked === ids.length });
  bookCb.indeterminate = picked > 0 && picked < ids.length;
  bookCb.addEventListener('change', () => {
    for (const id of ids) bookCb.checked ? state.libSel.add(id) : state.libSel.delete(id);
    rerender();
  });
  // A cover opens the book panel, which lists the files; the grid itself never
  // expands, so opening a book does not move the other covers. The checkbox
  // sits outside the link because a link cannot contain controls.
  if (tile) {
    return h('div', { class: 'lib tile', 'data-key': b.key },
      h('a', { class: 'tile-link', href: bookHref(b.source, b.bookId), title: '開啟書籍' },
        h('div', { class: 'tile-cover' }, coverImg(b, ''), newVolumesBadge(b)),
        h('div', { class: 'tile-text' },
          h('span', { class: 't' }, b.bookTitle),
          b.author ? h('span', { class: 'tile-author' }, b.author) : null,
          tileMeta(b))),
      bookCb);
  }
  const size = b.files.reduce((n, f) => n + (f.size || 0), 0);
  const sizeChip = h('span', { class: 'chip lib-size' }, `${b.files.length} 個檔案 · ${fmtSize(size)}`);
  const bookSources = [...new Map(b.files.map((f) => [f.source, f.sourceLabel])).entries()].map(([src, label]) => sourceChip(src, label));
  const actions = [
    h('a', { class: 'btn small', href: bookHref(b.source, b.bookId) }, '開啟書籍'),
    h('button', { type: 'button', class: 'btn small danger', onclick: () => deleteFiles(ids, `刪除「${b.bookTitle}」的 ${ids.length} 個檔案？`) }, '刪除這本'),
  ];
  // The title opens the book; a link inside <summary> does not toggle it, so
  // the rest of the summary still expands the file list.
  const titleLink = h('a', { class: 't', href: bookHref(b.source, b.bookId), title: '開啟書籍' }, b.bookTitle);
  const details = h('details', { class: 'lib', open: autoOpen || state.libOpen.has(b.key) },
    h('summary', {}, bookCb, titleLink, bookSources, sizeChip, actions),
    b.files.map((f) => {
      const cb = h('input', { type: 'checkbox', 'aria-label': '選取', checked: state.libSel.has(f.id) });
      cb.addEventListener('change', () => { cb.checked ? state.libSel.add(f.id) : state.libSel.delete(f.id); rerender(); });
      return libFileRow(f, { pick: cb });
    }));
  details.addEventListener('toggle', () => { details.open ? state.libOpen.add(b.key) : state.libOpen.delete(b.key); });
  return details;
}

// Edition labels from the repost credit (lib/epub/quality.dart codes).
const EDITIONS = {
  tw: { label: '台版', cls: 'accent', tip: '台灣代理出版社的正式譯本' },
  fan: { label: '網譯', cls: 'warn', tip: '網友翻譯的文庫版' },
  web: { label: 'web 版', cls: 'warn', tip: '網友翻譯的網路連載版，內容和文庫版不同，通常沒有插圖' },
};

// Edition codes of a file for filtering; 'unknown' when no credit was found
// or the file has not been analysed yet.
function fileEditions(f) {
  const known = (f.quality?.editions || []).filter((e) => EDITIONS[e]);
  return known.length ? known : ['unknown'];
}

function qualityChips(q) {
  if (!q) return null;
  const from = q.sources.length ? `轉自 ${q.sources.join('、')}；` : '';
  const tip = `${from}插圖 ${q.images} 張`;
  return [
    ...q.editions.filter((e) => EDITIONS[e]).map((e) =>
      h('span', { class: `chip ${EDITIONS[e].cls}${q.editionInferred ? ' inferred' : ''}`,
        title: `${q.editionInferred ? '推定：檔案沒有寫明版本，依網友譯者或轉載署名判斷。' : ''}${EDITIONS[e].tip}。${tip}` }, EDITIONS[e].label)),
    q.editions.some((e) => EDITIONS[e])
      ? null
      : h('span', { class: 'chip', title: `沒有找到轉載署名，無法判斷是台版、網譯或 web 版。${tip}` }, '版本不明'),
    q.missingImages > 0
      ? h('span', { class: 'chip danger', title: '站方圖片已失效，重新下載通常也補不回來' }, `缺 ${q.missingImages} 張圖`)
      : null,
  ];
}

// ---------- follows ----------

async function loadFollows(silent) {
  try {
    const res = await api('/api/follows', { quiet: true });
    state.follows = res.follows || [];
    state.followCheck = res.checking ? { done: res.checkDone || 0, total: res.checkTotal || 0 } : null;
  } catch (e) {
    if (!silent && state.tab === 'follows') clear($('#view-follows'), h('div', { class: 'empty' }, e.message));
    return;
  }
  renderFollows();
  // Rows update one by one while a check runs, so keep reading until it ends.
  clearTimeout(state.followPoll);
  if (state.followCheck && state.tab === 'follows') state.followPoll = setTimeout(() => loadFollows(true), 2000);
}

function fmtAgo(iso) {
  const t = new Date(iso).getTime();
  if (Number.isNaN(t)) return '';
  const min = Math.round((Date.now() - t) / 60000);
  if (min < 1) return '剛剛';
  if (min < 60) return `${min} 分鐘前`;
  if (min < 24 * 60) return `${Math.round(min / 60)} 小時前`;
  return `${Math.round(min / 1440)} 天前`;
}

// Follows are stored per source; the page shows one entry per work.
function followWorks() {
  const works = new Map();
  for (const f of state.follows) {
    const w = works.get(f.rawTitle) || { title: f.bookTitle, raw: f.rawTitle, rows: [] };
    w.rows.push(f);
    works.set(f.rawTitle, w);
  }
  return [...works.values()].map((w) => ({
    ...w,
    first: w.rows[0],
    newVolumes: [...new Set(w.rows.flatMap((f) => f.newVolumes || []))],
    changedVolumes: [...new Set(w.rows.flatMap((f) => f.changedVolumes || []))],
    hasUpdate: w.rows.some((f) => f.hasUpdate),
    error: w.rows.map((f) => f.error).find(Boolean),
    autoDownload: w.rows.every((f) => f.autoDownload),
    checkedAt: w.rows.map((f) => f.lastCheckedAt).filter(Boolean).sort().pop(),
  }));
}

const followUrl = (f, tail = '') => `/api/follows/${encodeURIComponent(f.source)}/${encodeURIComponent(f.bookId)}${tail}`;

async function followAction(w, run) {
  try { await Promise.all(w.rows.map(run)); } catch { /* toasted */ }
  loadFollows(); loadStatus();
}

function followRow(w) {
  const open = state.followOpen.has(w.raw);
  const vols = [...w.newVolumes.map((v) => ['new', v]), ...w.changedVolumes.map((v) => ['changed', v])];
  const auto = h('input', { type: 'checkbox', class: 'toggle', checked: w.autoDownload, 'aria-label': '自動下載新卷',
    onchange: () => followAction(w, (f) => api(followUrl(f), { method: 'PUT', body: { autoDownload: auto.checked, traditional: f.traditional, bookTitle: f.rawTitle } })) });
  const menu = h('details', { class: 'menu' },
    h('summary', { class: 'btn small ghost icon-only', title: '更多', 'aria-label': '更多操作' }, '⋯'),
    h('div', { class: 'menu-pop' },
      w.hasUpdate ? h('button', { type: 'button', onclick: () => followAction(w, (f) => f.hasUpdate && api(followUrl(f, '/ack'), { method: 'POST' })) }, '標為已讀') : null,
      h('button', { type: 'button', class: 'danger', onclick: async () => {
        if (await ask({ title: `停止追蹤「${w.title}」？`, body: '已下載的檔案會留在書庫。', ok: '停止追蹤', danger: true })) {
          followAction(w, (f) => api(followUrl(f), { method: 'DELETE' }));
        }
      } }, '停止追蹤')));
  const toggle = () => { open ? state.followOpen.delete(w.raw) : state.followOpen.add(w.raw); renderFollows(); };
  return [
    h('div', { class: 'fw-row' + (open ? ' open' : '') },
      h('div', { class: 'fw-work' },
        vols.length ? h('button', { type: 'button', class: 'fw-exp', 'aria-expanded': String(open), 'aria-label': open ? '收起卷名' : '展開卷名', onclick: toggle }, open ? '▾' : '▸') : h('span', { class: 'fw-exp' }),
        coverImg(w.first, 'fw-cover'),
        h('a', { class: 'fw-title', href: bookHref(w.first.source, w.first.bookId) }, w.title)),
      h('div', { class: 'fw-src' }, w.rows.map((f) => h('span', { class: 'sdot', 'data-src': f.source, title: f.sourceLabel }))),
      h('div', { class: 'fw-new' },
        w.newVolumes.length ? h('button', { type: 'button', class: 'chip new', onclick: toggle, title: '展開卷名' }, `+${w.newVolumes.length} 卷`) : null,
        w.changedVolumes.length ? h('button', { type: 'button', class: 'chip warn', onclick: toggle, title: '內容有更新的卷' }, `改 ${w.changedVolumes.length}`) : null,
        w.error ? h('span', { class: 'chip danger', title: w.error }, '檢查失敗') : null,
        !vols.length && !w.error ? h('span', { class: 'muted' }, '—') : null),
      h('div', { class: 'fw-checked muted', title: w.checkedAt ? fmtDate(w.checkedAt) : '' }, w.checkedAt ? fmtAgo(w.checkedAt) : '尚未檢查'),
      h('label', { class: 'fw-auto', title: '有新卷時自動下載' }, auto),
      h('div', { class: 'fw-act' },
        w.hasUpdate ? h('a', { class: 'btn small primary', href: bookHref(w.first.source, w.first.bookId) }, '前往下載') : null,
        menu)),
    open && vols.length ? h('div', { class: 'fw-vols' }, vols.map(([kind, v]) =>
      h('span', { class: 'chip' + (kind === 'changed' ? ' warn' : ''), title: kind === 'changed' ? '內容有更新' : '還沒下載' }, shortVolume(w.title, v)))) : null,
  ];
}

function renderFollows() {
  if (state.tab !== 'follows') return;
  const view = $('#view-follows');
  const run = state.followCheck;
  const check = h('button', { type: 'button', class: 'btn small', disabled: !!run, onclick: async (e) => {
    // currentTarget is gone once the handler awaits.
    const btn = e.currentTarget;
    btn.disabled = true;
    try { await api('/api/follows/check', { method: 'POST' }); loadFollows(true); } catch { btn.disabled = false; }
  } }, icon('retry'), run ? ' 檢查中' : ' 立即檢查');
  const note = run
    ? h('div', { class: 'probe-prog follow-prog' }, h('span', {}, `檢查中 ${run.done} / ${run.total} 本`),
      h('span', { class: 'prog-bar' }, h('i', { style: `width:${run.total ? Math.round((run.done / run.total) * 100) : 0}%` })))
    : h('span', { class: 'muted small' }, '每天自動檢查一次所有來源。');
  const bar = h('div', { class: 'toolbar' }, note, h('span', { class: 'spacer' }), check);
  if (!state.follows.length) {
    return clear(view, bar, h('div', { class: 'empty' }, '還沒有追蹤任何作品。在書籍頁勾選「追蹤作品」即可加入。'));
  }
  const works = followWorks().sort((a, b) => zhCollator.compare(a.title, b.title));
  const groups = [
    ['有新卷', works.filter((w) => w.hasUpdate)],
    ['檢查失敗', works.filter((w) => !w.hasUpdate && w.error)],
    ['已是最新', works.filter((w) => !w.hasUpdate && !w.error)],
  ].filter(([, list]) => list.length);
  clear(view, bar, h('div', { class: 'fw-table' },
    h('div', { class: 'fw-row fw-head' },
      h('div', { class: 'fw-work' }, '作品'), h('div', { class: 'fw-src' }, '來源'), h('div', { class: 'fw-new' }, '新卷'),
      h('div', { class: 'fw-checked' }, '上次檢查'), h('div', { class: 'fw-auto' }, '自動下載'), h('div', { class: 'fw-act' })),
    groups.map(([label, list]) => [h('div', { class: 'fw-group' }, `${label} · ${list.length}`), list.map(followRow)])));
}

// ---------- settings ----------

function initSettings() {
  const dlg = $('#dlg-settings');
  const map = { '#set-merge': 'defaultMerge' };
  $('#btn-settings').addEventListener('click', () => {
    const s = settings();
    for (const [sel, key] of Object.entries(map)) $(sel).checked = !!s[key];
    dlg.showModal();
    loadTransfer();
    if (state.status?.library) drawLibraryLocation();
    if (state.status?.appUpdate) loadAppUpdate();
  });
  for (const [sel, key] of Object.entries(map)) {
    $(sel).addEventListener('change', async (e) => {
      try {
        const res = await api('/api/settings', { method: 'PUT', body: { [key]: e.target.checked } });
        if (state.status) state.status.settings = res;
        toast('已儲存');
      } catch { e.target.checked = !e.target.checked; }
    });
  }
  // Phones hide the header site links, so the settings dialog also opens the resources.
  for (const btn of document.querySelectorAll('[data-open-resources]')) {
    btn.addEventListener('click', () => {
      dlg.close();
      $('#dlg-resources').showModal();
    });
  }
  for (const d of document.querySelectorAll('dialog')) {
    d.addEventListener('click', (e) => { if (e.target === d) d.close(); });
  }
}

// ---------- export / import ----------

// Moves the data to another installation: the database always, library
// files when ticked. An import is uploaded, summarised, and applied only
// after confirmation; the replaced data can be restored once.

async function loadTransfer() {
  try {
    state.transfer = await api('/api/import', { quiet: true });
  } catch { return; }
  drawTransfer();
}

function drawTransfer() {
  const t = state.transfer;
  if (!t) return;
  $('#export-size').textContent = t.library.count
    ? `（${t.library.count.toLocaleString()} 個檔案，${fmtSize(t.library.bytes)}）`
    : '（書庫是空的）';
  $('#import-pending').hidden = !t.staged;
  const undo = $('#import-undo');
  undo.hidden = !t.undo;
  if (t.undo) undo.firstElementChild.textContent = `已在 ${fmtWhen(t.undo.at)} 匯入。`;
}

// XMLHttpRequest, because fetch reports no upload progress and a library
// export can be gigabytes.
function uploadImport(file) {
  const bar = $('#import-progress');
  bar.hidden = false;
  bar.removeAttribute('value');
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open('POST', '/api/import');
    xhr.setRequestHeader('Content-Type', 'application/zip');
    xhr.responseType = 'json';
    xhr.upload.onprogress = (e) => { if (e.lengthComputable) bar.value = e.loaded / e.total; };
    xhr.onload = () => {
      bar.hidden = true;
      if (xhr.status === 200) resolve(xhr.response);
      else reject(new Error(xhr.response?.error || `上傳失敗（${xhr.status}）`));
    };
    xhr.onerror = () => { bar.hidden = true; reject(new Error('無法連線到伺服器')); };
    xhr.send(file);
  });
}

const IMPORT_ROWS = [
  ['follows', '追蹤'],
  ['downloads', '下載紀錄'],
  ['links', '手動對應'],
  ['books', '書目'],
];

function showImport(summary) {
  $('#import-made').textContent = summary.createdAt ? `匯出於 ${fmtWhen(summary.createdAt)}` : '';
  $('#import-rows').replaceChildren(...IMPORT_ROWS.map(([key, label]) => h('tr', null,
    h('td', null, label),
    h('td', null, (summary.current[key] ?? 0).toLocaleString()),
    h('td', null, (summary.counts[key] ?? 0).toLocaleString()))));
  const notes = [];
  const f = summary.files;
  if (f) {
    notes.push(h('li', null, `書庫檔案 ${f.count.toLocaleString()} 個（${fmtSize(f.bytes)}），加入目前的書庫` +
      (f.existing ? `；其中 ${f.existing.toLocaleString()} 個已經存在，會保留現有的檔案` : '') + '。'));
  } else {
    notes.push(h('li', null, '這個匯出檔不含書庫檔案，請另外複製書庫資料夾。'));
  }
  notes.push(h('li', null, '目前的追蹤、對應、設定和下載紀錄會被取代。套用前會自動保存一份，可以還原。'));
  if (summary.queued) notes.push(h('li', { class: 'warn' }, `佇列中等待的 ${summary.queued} 個下載工作也會被取代。`));
  $('#import-notes').replaceChildren(...notes);
  $('#dlg-settings').close();
  $('#dlg-import').showModal();
}

// The Windows app shows this page in WebView2. Its window preferences live in
// the app, not the server, so they travel over postMessage, and the section
// stays hidden in a browser. The app also opens files and picks folders.
const appHost = window.chrome?.webview || null;
const shellReplies = { pickedFolder: null };

function initAppWindow() {
  if (!appHost) return;
  const box = $('#set-close-to-tray');
  const login = $('#set-start-at-login');
  appHost.addEventListener('message', (e) => {
    const shell = e.data?.shell;
    if (!shell) return;
    if ('closeExits' in shell) {
      box.checked = !shell.closeExits;
      $('#app-window').hidden = false;
    }
    if ('startAtLogin' in shell) login.checked = shell.startAtLogin;
    if ('pickedFolder' in shell) shellReplies.pickedFolder?.(shell.pickedFolder);
    if (shell.error) toast(shell.error, 'error');
  });
  box.addEventListener('change', () => {
    appHost.postMessage(`shell:closeExits:${box.checked ? 0 : 1}`);
    toast('已儲存');
  });
  // The window answers with the registry's actual state, which a failed
  // change leaves as it was.
  login.addEventListener('change', () => {
    appHost.postMessage(`shell:startAtLogin:${login.checked ? 1 : 0}`);
    toast('已儲存');
  });
  appHost.postMessage('shell:get');
}

// ---------- app update (Windows app window) ----------

// The server finds, downloads and checks the latest release; once it is
// staged, "重新啟動並更新" has the app window quit and install it. Only the
// app window gets `appUpdate` in the status.

function renderAppUpdate(s) {
  const u = s.appUpdate;
  const el = $('#update-banner');
  if (u?.updatedFrom && lsGet('shownUpdate') !== u.current) {
    lsSet('shownUpdate', u.current);
    toast(`已更新到 v${u.current}（原本是 v${u.updatedFrom}）`, 'ok');
  }
  if (!u?.available || u.state === 'applying' || lsGet('dismissedAppUpdate') === u.latest) {
    el.hidden = true;
    return;
  }
  el.hidden = false;
  clear(el,
    h('span', {}, `有新版本 v${u.latest}（目前 v${u.current}）。`,
      h('button', { type: 'button', class: 'btn link small', id: 'btn-update-open', onclick: openUpdate }, '查看並更新')),
    h('button', { type: 'button', 'aria-label': '關閉提示', onclick: () => { lsSet('dismissedAppUpdate', u.latest); el.hidden = true; updateTopHeight(); } }, '×'));
}

async function loadAppUpdate() {
  try {
    state.appUpdate = await api('/api/app-update', { quiet: true });
  } catch { return; }
  drawAppUpdate();
}

function drawAppUpdate() {
  const u = state.appUpdate;
  if (!u) return;
  $('#app-update-sec').hidden = false;
  $('#app-version').textContent = `v${u.current}`;
  $('#set-app-auto').checked = u.auto;
  $('#app-update-line').textContent = u.available
    ? `有新版本 v${u.latest}`
    : u.checkedAt ? `已是最新版本（${fmtWhen(u.checkedAt)} 檢查）` : '';
  if ($('#dlg-update').open) drawUpdateDialog();
}

function initAppUpdate() {
  $('#btn-app-check').addEventListener('click', async (e) => {
    e.target.disabled = true;
    try {
      state.appUpdate = await api('/api/app-update/check', { method: 'POST' });
      drawAppUpdate();
      loadStatus();
      if (state.appUpdate.available) openUpdate();
      else toast('已是最新版本', 'ok');
    } catch { /* toasted */ }
    e.target.disabled = false;
  });
  $('#set-app-auto').addEventListener('change', async (e) => {
    try {
      state.appUpdate = await api('/api/app-update/auto', { method: 'POST', body: { enabled: e.target.checked } });
      toast('已儲存');
    } catch { e.target.checked = !e.target.checked; }
  });
  $('#btn-update-go').addEventListener('click', async () => {
    const u = state.appUpdate;
    const step = u.state === 'ready' ? 'apply' : 'download';
    try {
      state.appUpdate = await api(`/api/app-update/${step}`, { method: 'POST' });
    } catch { return; }
    drawUpdateDialog();
    pollUpdate();
  });
  $('#dlg-update').addEventListener('close', () => clearTimeout(updateTimer));
}

let updateTimer = null;

// Follows the download while the dialog is open.
function pollUpdate() {
  clearTimeout(updateTimer);
  if (!$('#dlg-update').open || state.appUpdate?.state !== 'downloading') return;
  updateTimer = setTimeout(async () => {
    await loadAppUpdate();
    pollUpdate();
  }, 500);
}

async function openUpdate() {
  $('#dlg-settings').close();
  await loadAppUpdate();
  if (!state.appUpdate) return;
  $('#dlg-update').showModal();
  drawUpdateDialog();
  pollUpdate();
}

function drawUpdateDialog() {
  const u = state.appUpdate;
  const go = $('#btn-update-go');
  const msg = $('#update-msg');
  const bar = $('#update-progress');
  $('#update-title').textContent = u.available ? `更新到 v${u.latest}` : '已是最新版本';
  $('#update-sub').textContent = `目前版本 v${u.current}`;
  $('#update-notes').textContent = u.notes || '';
  const page = $('#update-page');
  const pageUrl = safeHttpUrl(u.pageUrl);
  page.hidden = !pageUrl;
  if (pageUrl) page.href = pageUrl;
  else page.removeAttribute('href');

  let note = '';
  let warn = !!u.error;
  bar.hidden = u.state !== 'downloading';
  if (u.state === 'downloading') {
    if (u.total) bar.value = u.received / u.total; else bar.removeAttribute('value');
    note = `下載中… ${fmtSize(u.received)}${u.total ? ` / ${fmtSize(u.total)}` : ''}`;
  } else if (u.state === 'applying') {
    note = '正在關閉並安裝新版，程式會自動重新開啟。';
  } else if (u.state === 'ready') {
    note = '新版已下載並核對完成。更新時會暫停下載，程式重新開啟後自動繼續；資料和書庫不受影響。';
  } else if (u.error) {
    note = u.error;
  } else if (u.available && !u.canInstall) {
    warn = true;
    note = u.writable
      ? '這個版本沒有可自動安裝的檔案，請從下載頁手動更新。'
      : '程式所在的資料夾無法寫入（例如放在 Program Files），請從下載頁下載新版，解壓後覆蓋舊的程式檔案，保留 data 資料夾。';
  }
  msg.hidden = !note;
  msg.textContent = note;
  msg.classList.toggle('warn', warn);

  const label = !u.canInstall ? null
    : u.state === 'idle' ? (u.error ? '重新下載' : '下載更新')
    : u.state === 'ready' ? '重新啟動並更新'
    : null;
  go.hidden = !label;
  if (label) go.textContent = label;
}

// ---------- library location (Windows build) ----------

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function drawLibraryLocation() {
  const lib = state.status?.library;
  if (!lib) return;
  const moving = lib.moving;
  $('#library-dir').textContent = lib.dir;
  $('#library-input').hidden = !!appHost;
  $('#btn-library-pick').hidden = !appHost;
  $('#btn-library-move').hidden = !!appHost;
  $('#btn-library-default').hidden = lib.dir === lib.defaultDir;
  for (const b of document.querySelectorAll('.library-move button, #library-input')) b.disabled = !!moving;
  const bar = $('#library-progress');
  bar.hidden = !moving;
  if (moving) bar.value = moving.total ? moving.done / moving.total : 0;
  const msg = $('#library-msg');
  const text = moving
    ? `正在搬到 ${moving.to}：${moving.done.toLocaleString()} / ${moving.total.toLocaleString()} 個檔案`
    : lib.error || (!lib.available ? '目前的位置無法使用。' : '');
  msg.hidden = !text;
  msg.textContent = text;
  msg.classList.toggle('warn', !moving && !!text);
}

function pickFolder() {
  return new Promise((resolve) => {
    shellReplies.pickedFolder = (dir) => { shellReplies.pickedFolder = null; resolve(dir); };
    appHost.postMessage('shell:pickFolder');
  });
}

async function moveLibrary(dir) {
  dir = (dir || '').trim();
  if (!dir) return;
  const n = state.library ? state.library.reduce((sum, b) => sum + b.files.length, 0) : null;
  const what = n == null ? '書庫的檔案' : `書庫的 ${n.toLocaleString()} 個檔案`;
  if (!await ask({ title: '搬移書庫？', body: `把${what}搬到 ${dir}。搬移期間不會開始新的下載。`, ok: '搬移' })) return;
  try {
    state.status.library = await api('/api/library/location', { method: 'POST', body: { dir } });
  } catch { return; }
  drawLibraryLocation();
  while (state.status.library.moving) {
    await sleep(500);
    try {
      state.status.library = await api('/api/library/location', { quiet: true });
    } catch { continue; }
    drawLibraryLocation();
  }
  if (state.status.library.error) {
    toast(state.status.library.error, 'error');
  } else {
    toast('書庫已搬到新位置');
    $('#library-input').value = '';
  }
  await loadStatus();
}

function initLibraryLocation() {
  $('#btn-library-pick').addEventListener('click', async () => moveLibrary(await pickFolder()));
  $('#btn-library-move').addEventListener('click', () => moveLibrary($('#library-input').value));
  $('#library-input').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') { e.preventDefault(); moveLibrary(e.target.value); }
  });
  $('#btn-library-default').addEventListener('click', () => moveLibrary(state.status.library.defaultDir));
}

function initOpds() {
  // The 简体 UI points at the 简体 catalog; each reader gets one script.
  $('#opds-url').textContent = `${location.origin}/opds/${state.lang === 'cn' ? 'cn' : 'tw'}`;
  const copies = (button, code) => button.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(code.textContent);
      toast('已複製');
    } catch {
      // Clipboard access needs HTTPS or localhost; select the text instead.
      getSelection().selectAllChildren(code);
      toast('請手動複製選取的網址');
    }
  });
  copies($('#btn-opds-copy'), $('#opds-url'));
  copies($('#btn-opds-lan-copy'), $('#opds-lan-url'));
}

function initTransfer() {
  const files = $('#export-files');
  const link = $('#btn-export');
  const syncLink = () => { link.href = files.checked ? '/api/export?files=1' : '/api/export'; };
  files.addEventListener('change', syncLink);
  syncLink();
  link.addEventListener('click', () => toast(files.checked ? '正在打包書庫，完成後會開始下載' : '正在匯出，完成後會開始下載'));

  const input = $('#import-file');
  $('#btn-import').addEventListener('click', () => input.click());
  input.addEventListener('change', async () => {
    const file = input.files[0];
    input.value = '';
    if (!file) return;
    try {
      showImport(await uploadImport(file));
    } catch (e) {
      toast(e.message, 'error');
    }
    loadTransfer();
  });
  $('#btn-import-review').addEventListener('click', () => {
    if (state.transfer?.staged) showImport(state.transfer.staged);
  });

  const dlg = $('#dlg-import');
  $('#btn-import-cancel').addEventListener('click', async () => {
    dlg.close();
    try {
      state.transfer = await api('/api/import', { method: 'DELETE' });
      drawTransfer();
    } catch { /* toast shown */ }
  });
  $('#btn-import-apply').addEventListener('click', async (e) => {
    const btn = e.currentTarget;
    btn.disabled = true;
    btn.textContent = '套用中…';
    try {
      const res = await api('/api/import/apply', { method: 'POST' });
      dlg.close();
      toast(res.filesAdded ? `已匯入，加入 ${res.filesAdded} 個書庫檔案` : '已匯入');
      // Everything on the page came from the replaced data.
      setTimeout(() => location.reload(), 800);
    } catch { /* toast shown */ } finally {
      btn.disabled = false;
      btn.textContent = '套用';
    }
  });
  $('#btn-import-undo').addEventListener('click', async () => {
    if (!await ask({ title: '還原到匯入前的資料？', body: '匯入時加入的書庫檔案會被刪除。', ok: '還原', danger: true })) return;
    try {
      await api('/api/import/undo', { method: 'POST' });
      toast('已還原到匯入前');
      setTimeout(() => location.reload(), 800);
    } catch { /* toast shown */ }
  });
}

// ---------- language ----------

// The UI is written in Traditional Chinese. In Simplified mode every text the
// page shows is converted in the browser (OpenCC twp -> cn, with mainland wording), including server
// data, while values sent back to the API stay untouched.
const LANG_ATTRS = ['title', 'placeholder', 'aria-label'];
// OpenCC maps these two to 缺省 and 接口, which mainland readers do not use
// for a default value or a user interface.
const UI_TERMS = [['預設', '默认'], ['介面', '界面']];
const SKIP_TEXT = new Set(['SCRIPT', 'STYLE', 'TEXTAREA']);
// The script's own name stays in its own script, as 简体 does in the 繁體 UI.
const KEPT_LABEL = '繁體';

async function applyLang() {
  document.documentElement.lang = state.lang === 'cn' ? 'zh-Hans-CN' : 'zh-Hant-TW';
  if (state.lang !== 'cn') return;
  let convert;
  try {
    const { ConverterFactory, Locale } = await import('./vendor/opencc-t2cn.js');
    const toCn = ConverterFactory([UI_TERMS], Locale.from.twp, Locale.to.cn);
    convert = (s) => s.split(KEPT_LABEL).map((part) => toCn(part)).join(KEPT_LABEL);
  } catch { return; }
  const text = (node) => {
    if (SKIP_TEXT.has(node.parentNode?.nodeName)) return;
    const out = convert(node.nodeValue);
    if (out !== node.nodeValue) node.nodeValue = out;
  };
  const attrs = (el) => {
    for (const a of LANG_ATTRS) {
      const v = el.getAttribute(a);
      if (v) { const out = convert(v); if (out !== v) el.setAttribute(a, out); }
    }
  };
  const tree = (root) => {
    if (root.nodeType === Node.TEXT_NODE) return text(root);
    if (root.nodeType !== Node.ELEMENT_NODE || SKIP_TEXT.has(root.nodeName)) return;
    attrs(root);
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (n.nodeType === Node.TEXT_NODE) text(n); else attrs(n);
    }
  };
  document.title = convert(document.title);
  tree(document.body);
  new MutationObserver((records) => {
    for (const r of records) {
      if (r.type === 'characterData') text(r.target);
      else if (r.type === 'attributes') attrs(r.target);
      else r.addedNodes.forEach(tree);
    }
  }).observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: LANG_ATTRS });
}

function setLang(lang) {
  lsSet('lang', lang);
  // Converted text cannot be turned back, so the page starts over.
  location.reload();
}

// ---------- init ----------

async function init() {
  if (new URLSearchParams(location.search).has('mock')) {
    // The image and the Windows zip leave web/dev out; carry on against the real API.
    try { await import('./dev/mock.js'); } catch (err) { console.warn('mock data is not available, using the real API', err); }
  }
  await applyLang();
  // Both scripts are shown with the current one marked, so the control reads
  // as a state rather than as the action of switching away from it.
  clear($('#lang-seg'), [['tw', '繁', '繁體中文'], ['cn', '简', '简体中文']].map(([lang, label, name]) => {
    const on = (state.lang === 'cn' ? 'cn' : 'tw') === lang;
    return h('button', { type: 'button', class: on ? 'on' : '', 'aria-pressed': String(on), title: name,
      onclick: () => { if (!on) setLang(lang); } }, label);
  }));

  const input = $('#q');
  const typed = debounce(() => {
    const q = input.value;
    state.q = q.trim();
    state.tab = 'search';
    history.replaceState(null, '', tabHash('search'));
    if (state.bookId) { state.bookId = null; syncPanel(); }
    renderTabs();
    runSearch(q);
  }, 200);
  input.addEventListener('input', typed);
  $('#search-form').addEventListener('submit', (e) => {
    e.preventDefault();
    typed.cancel();
    if (state.tab !== 'search' || state.bookId) {
      state.tab = 'search';
      location.hash = tabHash('search');
    }
    state.q = input.value.trim();
    if (state.results?.length && state.q) {
      location.hash = resultHref(state.results[0]);
    } else {
      runSearch(input.value, { openFirst: true });
    }
  });

  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && state.bookId && !document.querySelector('dialog[open]')) closePanel();
  });
  window.addEventListener('hashchange', applyRoute);
  window.addEventListener('resize', updateTopHeight);
  document.addEventListener('visibilitychange', async () => {
    if (document.hidden) {
      clearTimeout(jobTimer);
      stopTicker();
      return;
    }
    startTicker();
    clearTimeout(jobTimer);
    await Promise.all([loadJobs(), loadStatus()]);
    if (state.tab === 'follows') loadFollows(true);
    schedulePoll();
  });

  initSettings();
  initAppWindow();
  initAppUpdate();
  initLibraryLocation();
  initOpds();
  initTransfer();
  await Promise.all([loadStatus(), loadJobs()]);
  const r = parseHash();
  if (!r.book && r.q) input.value = r.q;
  applyRoute();
  if (!document.hidden) startTicker();
  schedulePoll();
}

init();
