// Dev-only fetch interceptor. Loaded by app.js when the page URL contains ?mock.
(() => {
  const realFetch = window.fetch.bind(window);
  const now = () => Date.now();
  const iso = (t) => new Date(t).toISOString();
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  const cover = (id, title) => {
    const hue = (Number(id) * 47) % 360;
    const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="120" height="160"><rect width="120" height="160" fill="hsl(${hue},45%,45%)"/><text x="60" y="84" fill="#fff" font-size="22" text-anchor="middle" font-family="sans-serif">${title.slice(0, 2)}</text></svg>`;
    return 'data:image/svg+xml,' + encodeURIComponent(svg);
  };

  const titles = [
    ['關於我轉生變成史萊姆這檔事', '伏瀨', '連載', ['奇幻', '異世界', '轉生']],
    ['魔法禁書目錄', '鎌池和馬', '完結', ['奇幻', '校園', '超能力']],
    ['埃羅芒阿老師', '伏見司', '完結', ['戀愛', '日常']],
    ['為美好的世界獻上祝福！', '暁なつめ', '連載', ['喜劇', '異世界']],
    ['Re：從零開始的異世界生活', '長月達平', '連載', ['奇幻', '異世界', '懸疑', '輪迴']],
    ['不起眼女主角培育法', '丸戸史明', '完結', ['戀愛', '喜劇']],
    ['86－不存在的戰區－', '安里アサト', '連載', ['戰爭', '科幻']],
    ['我的青春戀愛喜劇果然有問題', '渡航', '完結', ['青春', '戀愛', '校園']],
    ['無職轉生', '理不盡な孫の手', '完結', ['異世界', '轉生']],
    ['刀劍神域', '川原礫', '連載', ['VR', '冒險']],
  ];
  const books = titles.map(([title, author, status, tags], i) => ({
    id: 1000 + i * 37, title, author, status, tags,
    words: 150000 + i * 213000, rating: 4.1 + (i % 9) / 10,
    intro: `${title}的簡介。\n這是一段用來測試版面的較長簡介文字，包含多行內容，用來確認收合與展開的行為是否正常。主角在平凡的日常中遇上了意料之外的事件，故事由此展開。`,
    cover: '',
  }));
  for (const b of books) b.cover = cover(b.id, b.title);

  // Even-indexed books also exist on wenku8, with one extra volume.
  const inWenku = (b) => books.indexOf(b) % 2 === 0;
  const LABELS = { bilinovel: '嗶哩輕小說', wenku8: '輕小說文庫' };
  const sourcesOf = (b) => [{ source: 'bilinovel', id: b.id, label: LABELS.bilinovel, blocked: false },
    ...(inWenku(b) ? [{ source: 'wenku8', id: b.id + 5, label: LABELS.wenku8, blocked: b.id === books[4].id }] : [])];
  const volumesOf = (b) => Array.from({ length: 4 + (b.id % 7) }, (_, i) => ({
    name: `第${i + 1}卷`, chapterCount: 8 + ((i * 5 + b.id) % 14),
    downloaded: { original: i < 2, tw: i === 0 },
    updated: i === 1 && b.id % 2 === 0,
    hasIllustrations: i < 3,
    quality: i === 0 ? { editions: ['tw'], sources: ['輕之國度'], images: 14, missingImages: 0 }
      : i === 1 ? { editions: ['fan'], sources: ['百度貼吧'], images: 6, missingImages: 2 }
      : i === 2 ? { editions: [], sources: [], images: 0, missingImages: 0 }
      : null,
  }));

  const rowsOf = (b) => {
    const bili = volumesOf(b);
    const rows = bili.map((v, i) => ({ key: `n${i + 1}`, cells: { bilinovel: { ...v, index: i } } }));
    if (inWenku(b)) {
      bili.forEach((v, i) => {
        rows[i].cells.wenku8 = { ...v, index: i, name: `第${'一二三四五六七八九十'[i] || i + 1}卷`, chapterCount: v.chapterCount + 1, hasIllustrations: true,
          downloaded: { original: false, tw: false }, updated: false, quality: null, blocked: b.id === books[4].id };
      });
      rows.push({ key: 'n99', cells: { wenku8: { index: bili.length, name: '短篇集', chapterCount: 6, hasIllustrations: false, downloaded: { original: false, tw: false }, updated: false, quality: null, blocked: b.id === books[4].id } } });
    }
    for (const r of rows) r.preferred = r.cells.bilinovel ? 'bilinovel' : 'wenku8';
    return rows;
  };

  let followCheckAt = null;
  const follows = new Map([
    [books[0].id, { source: 'bilinovel', sourceLabel: LABELS.bilinovel, bookId: books[0].id, rawTitle: books[0].title, bookTitle: books[0].title, cover: books[0].cover, autoDownload: false, traditional: true, hasUpdate: true, newVolumes: ['第5卷', '第6卷', '短篇集'], changedVolumes: ['第2卷'], error: null, lastCheckedAt: iso(now() - 3600e3) }],
    [books[2].id, { source: 'bilinovel', sourceLabel: LABELS.bilinovel, bookId: books[2].id, rawTitle: books[2].title, bookTitle: books[2].title, cover: books[2].cover, autoDownload: true, traditional: true, hasUpdate: false, newVolumes: [], changedVolumes: [], error: null, lastCheckedAt: iso(now() - 7200e3) }],
    [books[3].id, { source: 'wenku8', sourceLabel: LABELS.wenku8, bookId: books[3].id + 5, rawTitle: books[3].title, bookTitle: books[3].title, cover: books[3].cover, autoDownload: false, traditional: true, hasUpdate: false, newVolumes: [], changedVolumes: [], error: 'HTTP 503', lastCheckedAt: iso(now() - 86400e3 * 2) }],
  ]);
  let settings = { defaultMerge: false };
  const t0 = now();
  const index = { label: '嗶哩輕小說', state: 'building', pagesDone: 0, pagesTotal: 40, bookCount: 0 };
  const wenkuIndex = { label: '輕小說文庫', state: 'building', pagesDone: 1200, pagesTotal: 4400, bookCount: 1100 };
  const jobs = [
    { id: 1, source: 'wenku8', sourceLabel: '輕小說文庫', bookId: books[1].id, bookTitle: books[1].title, volumes: ['第1卷'], merge: false, traditional: true, origin: 'manual', status: 'done', progressDone: 10, progressTotal: 10, currentLabel: '', message: '', missingImages: 2, createdAt: iso(t0 - 7200e3), startedAt: iso(t0 - 7190e3), finishedAt: iso(t0 - 7100e3) },
    { id: 2, source: 'bilinovel', sourceLabel: '嗶哩輕小說', bookId: books[2].id, bookTitle: books[2].title, volumes: ['第1卷', '第2卷'], merge: true, traditional: false, origin: 'follow', status: 'failed', progressDone: 3, progressTotal: 20, currentLabel: '', message: '站台回應逾時（請稍後再試）', createdAt: iso(t0 - 3600e3), startedAt: iso(t0 - 3590e3), finishedAt: iso(t0 - 3500e3) },
  ];
  let nextJob = 3;
  let queuePaused = false;
  const files = [
    { id: 11, source: 'wenku8', bookId: books[1].id, bookTitle: books[1].title, volumes: ['第1卷'], variant: 'tw', merged: false, size: 3400000, createdAt: iso(t0 - 7100e3), url: '/files/11', quality: { editions: ['fan'], editionInferred: true, sources: ['百度貼吧'], images: 6, missingImages: 2 } },
    { id: 12, source: 'bilinovel', bookId: books[1].id, bookTitle: books[1].title, volumes: ['第1卷'], variant: 'original', merged: false, size: 3100000, createdAt: iso(t0 - 7100e3), url: '/files/12' },
    { id: 14, source: 'bilinovel', bookId: books[1].id, bookTitle: books[1].title, volumes: ['第1卷'], variant: 'tw', merged: false, size: 4100000, createdAt: iso(t0 - 3600e3), url: '/files/14', quality: { editions: ['tw'], sources: ['輕之國度'], images: 9, missingImages: 0 } },
    { id: 13, source: 'bilinovel', bookId: books[0].id, bookTitle: books[0].title, volumes: ['第1卷'], variant: 'tw', merged: false, size: 5200000, createdAt: iso(t0 - 86400e3), url: '/files/13', quality: { editions: ['tw'], sources: ['輕之國度'], images: 14, missingImages: 0 } },
  ];
  // Synthetic extra books so the library grid fills several rows. Book 3 has
  // five files, enough for the book panel to fold its file list.
  for (let i = 2; i < books.length; i++) {
    const n = i === 3 ? 5 : 1;
    for (let v = 1; v <= n; v++) {
      files.push({ id: 100 + i * 10 + v, source: 'bilinovel', bookId: books[i].id, bookTitle: books[i].title, volumes: [`第${v}卷`], variant: 'tw', merged: false, size: 2000000 + i * 100000 + v * 10000, createdAt: iso(t0 - (i * 5 + v) * 3600e3), url: `/files/${100 + i * 10 + v}` });
    }
  }
  let nextFile = 20;
  const probeStart = {};

  const queueOrder = (a, b) => (a.queuePos ?? a.id) - (b.queuePos ?? b.id) || a.id - b.id;
  const nextPos = () => Math.max(0, ...jobs.map((j) => j.queuePos ?? j.id)) + 1;

  // One job runs at a time, in queue order: one chapter per 400 ms after a 1.5 s queue delay.
  function tickJobs() {
    if (!queuePaused && !jobs.some((j) => j.status === 'running')) {
      const next = jobs.filter((j) => j.status === 'queued' && now() - Date.parse(j.createdAt) >= 1500).sort(queueOrder)[0];
      if (next) { next.status = 'running'; next.startedAt = iso(now()); }
    }
    for (const j of jobs) {
      if (j.status !== 'running') continue;
      j.progressDone = Math.min(j.progressTotal, Math.floor((now() - Date.parse(j.startedAt)) / 400));
      j.currentLabel = `第 ${j.progressDone + 1} 章`;
      if (j.progressDone >= j.progressTotal) {
        j.status = 'done'; j.finishedAt = iso(now()); j.currentLabel = '';
        const id = nextFile++;
        files.push({ id, source: j.source, bookId: j.bookId, bookTitle: j.bookTitle, volumes: j.volumes, variant: j.traditional ? 'tw' : 'original', merged: j.merge, size: 2500000, createdAt: iso(now()), url: `/files/${id}` });
      }
    }
  }

  // `?mock&down=wenku8` shows that source as failing, since midnight UTC so
  // a reload keeps the same warning.
  const down = new URLSearchParams(location.search).get('down');

  // `?mock&bundle` answers as the Windows build; `&away` puts its library
  // folder on a drive that is not plugged in. `&readerport` answers as a
  // server with the read-only catalog port on, `&readerurl` as one that
  // also states its address.
  const params = new URLSearchParams(location.search);
  const bundle = params.has('bundle');
  const library = { dir: 'C:\\輕小說 EPUB 匯流站\\data\\library', defaultDir: 'C:\\輕小說 EPUB 匯流站\\data\\library', available: !params.has('away'), moving: null, error: null };
  let libraryMove = null;
  function libraryState() {
    if (libraryMove) {
      const done = Math.min(libraryMove.total, Math.floor((now() - libraryMove.at) / 100));
      library.moving = { to: libraryMove.to, done, total: libraryMove.total };
      if (done >= libraryMove.total) { library.dir = libraryMove.to; library.moving = null; libraryMove = null; }
    }
    return library;
  }
  // `&update` (with `&bundle`) answers as the app window with v0.2.0 out;
  // `&readonly` puts the program in a folder it cannot write; `&updated`
  // reports a finished update.
  const appUpdate = bundle && params.has('update') ? {
    current: '0.1.0', latest: null, available: false, state: 'idle', updatedFrom: params.has('updated') ? '0.0.9' : null,
    notes: null, pageUrl: 'https://github.com/ACaccel/lightnovel-epub-hub/releases/tag/v0.2.0', canInstall: false,
    writable: !params.has('readonly'), auto: true, checkedAt: null, received: 0, total: 0, error: null,
  } : null;
  let updateDownload = null;
  function appUpdateState() {
    const a = appUpdate;
    if (!a.latest && now() - t0 > 300) {
      Object.assign(a, { latest: '0.2.0', available: true, notes: '- 下載可以暫停\n- 一鍵更新', canInstall: a.writable, checkedAt: iso(now()) });
    }
    if (updateDownload) {
      a.total = 42500000;
      a.received = Math.min(a.total, Math.floor((now() - updateDownload) / 1500 * a.total));
      if (a.received >= a.total) { a.state = 'ready'; updateDownload = null; }
    }
    return a;
  }
  const summary = (a) => ({ current: a.current, latest: a.latest, available: a.available, state: a.state, updatedFrom: a.updatedFrom });
  const filePath = (f) => `${f.variant === 'tw' ? '繁體' : '简体'}/${f.bookTitle}/${f.bookTitle} ${f.volumes.join('、')}.epub`;
  // ?behind=<engine ids> puts those engines behind their upstream.
  const behind = (params.get('behind') || '').split(',');
  const mockUpstream = () => {
    const engines = {
      bilinovel: { name: 'bili_novel_packer', repo: 'https://github.com/Montaro2017/bili_novel_packer', current: '1.4.2', latest: '1.4.3', updateAvailable: behind.includes('bilinovel'), checkedAt: iso(now()) },
      wenku8: { name: 'mojimoon/wenku8', repo: 'https://github.com/mojimoon/wenku8', current: 'a1b2c3d', latest: 'e4f5a6b', updateAvailable: behind.includes('wenku8'), checkedAt: iso(now()) },
    };
    const { name, repo, ...first } = engines.bilinovel;
    return { ...first, engines };
  };
  const mockHealth = () => Object.fromEntries(Object.keys(LABELS).map((src) => [src, src === down
    ? { ok: false, since: iso(Math.floor(t0 / 86400000) * 86400000), reason: 'HTTP 503 Service Unavailable', checkedAt: iso(t0) }
    : { ok: true, since: null, checkedAt: iso(t0) }]));

  const json = (data, status = 200) => new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } });
  const err = (msg, status = 400) => json({ error: msg }, status);

  async function handle(url, method, body) {
    const u = new URL(url, location.href);
    const p = u.pathname;
    let m;
    await sleep(120 + Math.random() * 250);

    if (p === '/api/status') {
      if (index.state === 'building') {
        index.pagesDone = Math.min(index.pagesTotal, Math.floor((now() - t0) / 700));
        index.bookCount = index.pagesDone * 20;
        if (index.pagesDone >= index.pagesTotal) { index.state = 'idle'; index.lastUpdated = iso(now()); }
      }
      tickJobs();
      return json({
        indexes: { bilinovel: index, wenku8: wenkuIndex }, sources: LABELS, health: mockHealth(), upstream: mockUpstream(), settings,
        counts: { activeJobs: jobs.filter((j) => ['queued', 'running', 'paused'].includes(j.status)).length, followUpdates: [...follows.values()].filter((f) => f.hasUpdate).length },
        bundle, ...(bundle ? { library: libraryState() } : {}),
        ...(params.has('readerport') || params.has('readerurl') ? { readerPort: 8446 } : {}),
        ...(params.has('readerurl') ? { readerUrl: 'http://192.168.1.10:8446' } : {}),
        ...(appUpdate ? { appUpdate: summary(appUpdateState()) } : {}),
      });
    }
    if (p.startsWith('/api/app-update')) {
      if (!appUpdate) return err('找不到這個 API', 404);
      const a = appUpdateState();
      if (p === '/api/app-update/download' && method === 'POST') {
        if (!a.canInstall) return err('沒有可以自動安裝的新版本', 409);
        if (a.state === 'idle') { a.state = 'downloading'; updateDownload = now(); }
      } else if (p === '/api/app-update/apply' && method === 'POST') {
        if (a.state !== 'ready') return err('新版還沒下載完成', 409);
        a.state = 'applying';
        queuePaused = true;
      } else if (p === '/api/app-update/auto' && method === 'POST') {
        a.auto = body.enabled;
      } else if (p === '/api/app-update/check' && method === 'POST') {
        a.checkedAt = iso(now());
      }
      return json(a);
    }
    if (p === '/api/library/location') {
      if (!bundle) return err('找不到這個 API', 404);
      if (method === 'POST') {
        if (!/^[A-Za-z]:\\/.test(body.dir || '')) return err('請輸入完整的資料夾路徑，例如 D:\\輕小說');
        libraryMove = { to: body.dir, total: files.length, at: now() };
      }
      return json(libraryState());
    }
    if (p === '/api/settings' && method === 'PUT') { settings = { ...settings, ...body }; return json(settings); }
    if (p === '/api/search') {
      const q = (u.searchParams.get('q') || '').trim();
      if (/^https?:\/\//.test(q)) return json({ type: 'book', source: 'bilinovel', id: books.find((b) => q.includes(`/novel/${b.id}`))?.id ?? books[0].id });
      if (q === 'error') return err('搜尋失敗，請稍後再試', 500);
      const items = books.filter((b) => b.title.includes(q) || b.author.includes(q)).map((b) => ({ ...b, source: 'bilinovel', sources: sourcesOf(b) }));
      return json({ type: 'results', items });
    }
    if ((m = p.match(/^\/api\/books\/([a-z0-9]+)\/(\d+)\/link$/)) && method === 'POST') return json({ ok: true });
    if ((m = p.match(/^\/api\/books\/([a-z0-9]+)\/(\d+)\/volume-link$/)) && method === 'POST') return json(body?.clear ? { cleared: 0 } : { ok: true });
    if ((m = p.match(/^\/api\/books\/([a-z0-9]+)\/(\d+)$/))) {
      await sleep(1200);
      const id = m[1] === 'wenku8' ? Number(m[2]) - 5 : Number(m[2]);
      const b = books.find((x) => x.id === id);
      if (!b) return err('找不到這本書', 404);
      if (b.id === books[3].id && !handle.failedOnce) { handle.failedOnce = true; return err('無法從站台取得書籍資料', 502); }
      const f = follows.get(b.id);
      const srcs = sourcesOf(b).map((x) => ({ ...x, title: b.title, url: x.source === 'bilinovel' ? `https://www.bilinovel.com/novel/${x.id}.html` : `https://www.wenku8.net/book/${x.id}.htm`, match: x.source === 'bilinovel' ? null : 'workKey' }));
      if (m[1] === 'wenku8') srcs.reverse();
      return json({ ...b, source: m[1], id: Number(m[2]), rawTitle: b.title, publisher: 'Mock 文庫', badges: b.id === books[0].id ? ['已動畫化'] : [],
        sources: srcs, rows: rowsOf(b), follow: f ? { autoDownload: f.autoDownload, traditional: f.traditional } : null });
    }
    if ((m = p.match(/^\/api\/books\/([a-z0-9]+)\/(\d+)\/probe$/))) {
      // Volumes finish one every 1.5 s after the first request.
      const id = m[1] === 'wenku8' ? Number(m[2]) - 5 : Number(m[2]);
      const b = books.find((x) => x.id === id);
      if (!b) return err('找不到這本書', 404);
      probeStart[b.id] ??= now();
      const rows = rowsOf(b);
      const all = rows.flatMap((r) => Object.entries(r.cells).map(([src, c]) => [r, src, c]));
      const done = Math.min(all.length, Math.floor((now() - probeStart[b.id]) / 1500));
      const cells = {};
      all.forEach(([, src, c], i) => {
        const fin = i < done;
        const ed = src === 'wenku8' ? (i % 3 === 1 ? 'fan' : 'tw') : 'tw';
        (cells[src] ??= {})[c.name] = {
          editions: fin || i % 4 !== 0 ? [ed] : [], groups: fin ? ['輕之國度'] : [], illustrations: fin && c.hasIllustrations !== false ? 8 + i : null,
          illustrationsPartial: src === 'bilinovel', imagesDead: fin && i === 3 ? 1 : 0, blocked: !!c.blocked, inferred: !fin,
          editionInferred: fin && ed === 'fan', fromDownload: false,
          short: false, error: null, pending: !fin,
        };
      });
      const recommended = {};
      for (const r of rows) {
        const src = r.cells.wenku8 && r.cells.bilinovel && !r.cells.wenku8.blocked ? 'wenku8' : Object.keys(r.cells)[0];
        recommended[r.key] = { source: src, reason: src === 'wenku8' ? '台版、插圖 14 張；嗶哩只數到第一頁' : '只有嗶哩有這卷' };
      }
      return json({ running: done < all.length, done, total: all.length, etaSeconds: Math.round((all.length - done) * 1.5), cells, recommended });
    }
    if (p === '/api/jobs' && method === 'POST') {
      const b = books.find((x) => x.id === Number(body.bookId) || x.id + 5 === Number(body.bookId));
      const job = { id: nextJob++, source: body.source, sourceLabel: LABELS[body.source], bookId: body.bookId, bookTitle: b?.title || '未知', volumes: body.volumes, merge: body.merge, traditional: body.traditional, origin: 'manual', status: 'queued', progressDone: 0, progressTotal: 12 * body.volumes.length, currentLabel: '', message: '', createdAt: iso(now()), queuePos: nextPos() };
      jobs.unshift(job);
      return json(job);
    }
    if (p === '/api/jobs') {
      tickJobs();
      const rank = (j) => (j.status === 'running' ? 0 : j.status === 'queued' || j.status === 'paused' ? 1 : 2);
      return json({ jobs: [...jobs].sort((a, b) => rank(a) - rank(b) || (rank(a) < 2 ? queueOrder(a, b) : b.id - a.id)), queuePaused });
    }
    if (p === '/api/jobs/reorder' && method === 'POST') {
      const queued = jobs.filter((j) => j.status === 'queued').sort(queueOrder);
      const wanted = [...new Set(body.ids)].map((id) => queued.find((j) => j.id === id)).filter(Boolean);
      const order = [...wanted, ...queued.filter((j) => !wanted.includes(j))];
      const base = queued.length ? Math.min(...queued.map((j) => j.queuePos ?? j.id)) : 0;
      order.forEach((j, i) => { j.queuePos = base + i; });
      return json({ ok: true });
    }
    if (p === '/api/jobs/clear' && method === 'POST') {
      const before = jobs.length;
      for (let i = jobs.length - 1; i >= 0; i--) if (body.statuses.includes(jobs[i].status)) jobs.splice(i, 1);
      return json({ deleted: before - jobs.length });
    }
    if (p === '/api/jobs/pause-all' && method === 'POST') {
      queuePaused = true;
      for (const j of jobs) if (j.status === 'running') { j.status = 'queued'; j.queuePos = Math.min(...jobs.map((x) => x.queuePos ?? x.id)) - 1; }
      return json({ queuePaused });
    }
    if (p === '/api/jobs/resume-all' && method === 'POST') {
      const paused = jobs.filter((j) => j.status === 'paused');
      for (const j of paused) j.status = 'queued';
      queuePaused = false;
      return json({ resumed: paused.length, queuePaused });
    }
    if ((m = p.match(/^\/api\/jobs\/(\d+)\/pause$/))) {
      const j = jobs.find((x) => x.id === Number(m[1]) && (x.status === 'queued' || x.status === 'running'));
      if (!j) return err('只能暫停排隊中或下載中的任務', 409);
      j.status = 'paused'; j.currentLabel = '';
      return json({ ok: true });
    }
    if ((m = p.match(/^\/api\/jobs\/(\d+)\/resume$/))) {
      const j = jobs.find((x) => x.id === Number(m[1]) && x.status === 'paused');
      if (!j) return err('這個任務沒有暫停', 409);
      j.status = 'queued';
      return json({ ok: true });
    }
    if (p === '/api/jobs/cancel-all' && method === 'POST') {
      const active = jobs.filter((j) => ['queued', 'running', 'paused'].includes(j.status));
      for (const j of active) { j.status = 'cancelled'; j.finishedAt = iso(now()); j.message = '已由使用者取消'; }
      return json({ cancelled: active.length });
    }
    if ((m = p.match(/^\/api\/jobs\/(\d+)\/retry$/))) {
      const j = jobs.find((x) => x.id === Number(m[1]));
      if (!j) return err('這個任務沒有需要重試的分卷', 409);
      const job = { ...j, id: nextJob++, status: 'queued', progressDone: 0, message: '', createdAt: iso(now()), finishedAt: null, startedAt: null, queuePos: nextPos() };
      jobs.unshift(job);
      return json(job);
    }
    if ((m = p.match(/^\/api\/jobs\/(\d+)\/cancel$/))) {
      const j = jobs.find((x) => x.id === Number(m[1]));
      if (j) { j.status = 'cancelled'; j.finishedAt = iso(now()); j.message = '已由使用者取消'; }
      return json(j || {});
    }
    if ((m = p.match(/^\/api\/jobs\/(\d+)\/log$/))) {
      return new Response('[00:00:01] 取得目錄\n[00:00:02] 下載第 1 章\n[00:00:05] 站台回應逾時\n', { headers: { 'Content-Type': 'text/plain' } });
    }
    if ((m = p.match(/^\/api\/jobs\/(\d+)$/)) && method === 'DELETE') {
      const i = jobs.findIndex((x) => x.id === Number(m[1]));
      if (i >= 0) jobs.splice(i, 1);
      return json({});
    }
    if (p === '/api/library') {
      const by = new Map();
      for (const f of files) {
        const b = books.find((x) => x.id === f.bookId || x.id + 5 === f.bookId);
        const key = `${f.variant}/${f.bookTitle}`;
        if (!by.has(key)) by.set(key, { key, script: f.variant, refs: [], source: 'bilinovel', bookId: b?.id, bookTitle: f.bookTitle, author: b?.author ?? null, cover: b?.cover, files: [] });
        const ref = `${f.source}:${f.bookId}`;
        if (!by.get(key).refs.includes(ref)) by.get(key).refs.push(ref);
        by.get(key).files.push({ id: f.id, source: f.source, sourceLabel: LABELS[f.source], volumes: f.volumes, variant: f.variant, merged: f.merged, size: f.size, createdAt: f.createdAt, path: filePath(f), url: f.url, quality: f.quality ?? null });
      }
      return json({ books: [...by.values()] });
    }
    if (p === '/api/library/convert' && method === 'POST') {
      const picked = files.filter((x) => body.ids.includes(x.id) && x.variant !== body.variant);
      for (const x of picked) {
        const id = nextFile++;
        files.push({ ...x, id, url: `/files/${id}`, variant: body.variant, createdAt: iso(now()) });
      }
      return json({ created: picked.length });
    }
    if (p === '/api/library/delete' && method === 'POST') {
      const before = files.length;
      for (let i = files.length - 1; i >= 0; i--) if (body.ids.includes(files[i].id)) files.splice(i, 1);
      return json({ deleted: before - files.length });
    }
    if ((m = p.match(/^\/api\/library\/(\d+)$/)) && method === 'DELETE') {
      const i = files.findIndex((x) => x.id === Number(m[1]));
      if (i >= 0) files.splice(i, 1);
      return json({});
    }
    if (p === '/api/follows/check' && method === 'POST') { followCheckAt = Date.now(); return json({}); }
    if (p === '/api/follows') {
      // One book a second, so the progress line can be seen.
      const list = [...follows.values()];
      const done = followCheckAt ? Math.min(list.length, Math.floor((Date.now() - followCheckAt) / 1000)) : 0;
      list.slice(0, done).forEach((f) => { f.lastCheckedAt = iso(now()); });
      const checking = followCheckAt != null && done < list.length;
      if (!checking) followCheckAt = null;
      return json({ checking, checkDone: done, checkTotal: list.length, follows: list });
    }
    if ((m = p.match(/^\/api\/follows\/[a-z0-9]+\/(\d+)\/ack$/))) { const f = follows.get(Number(m[1])); if (f) { f.hasUpdate = false; f.newVolumes = []; f.changedVolumes = []; } return json(f || {}); }
    if ((m = p.match(/^\/api\/follows\/[a-z0-9]+\/(\d+)$/))) {
      const id = Number(m[1]);
      if (method === 'PUT') {
        const b = books.find((x) => x.id === id);
        const f = { ...(follows.get(id) || { hasUpdate: false, newVolumes: [], changedVolumes: [], error: null, lastCheckedAt: iso(now()) }), source: 'bilinovel', sourceLabel: LABELS.bilinovel, bookId: id, rawTitle: b?.title || '', bookTitle: b?.title || '', cover: b?.cover, autoDownload: !!body.autoDownload, traditional: !!body.traditional };
        follows.set(id, f);
        return json({ autoDownload: f.autoDownload, traditional: f.traditional });
      }
      if (method === 'DELETE') { follows.delete(id); return json({}); }
    }
    if (p === '/api/import' && method === 'GET') return json(transferState());
    if (p === '/api/import' && method === 'DELETE') { transfer.staged = null; return json(transferState()); }
    if (p === '/api/import/apply' && method === 'POST') {
      if (!transfer.staged) return err('沒有等待套用的匯入檔', 409);
      const added = transfer.staged.files.count - transfer.staged.files.existing;
      transfer.staged = null;
      transfer.undo = { at: iso(now()), addedFiles: added };
      return json({ counts: {}, filesAdded: added, filesSkipped: 0 });
    }
    if (p === '/api/import/undo' && method === 'POST') {
      if (!transfer.undo) return err('沒有可以還原的匯入', 409);
      transfer.undo = null;
      return json({ counts: {}, filesRemoved: 0 });
    }
    return err('找不到資源', 404);
  }

  // Export/import: the upload goes through XMLHttpRequest for its progress
  // events, so that is answered here as well.
  const transfer = { staged: null, undo: null };
  const transferState = () => ({
    library: { count: files.length, bytes: files.reduce((n, f) => n + f.size, 0) },
    staged: transfer.staged,
    undo: transfer.undo,
  });
  const RealXHR = window.XMLHttpRequest;
  window.XMLHttpRequest = class extends RealXHR {
    open(method, url, ...rest) {
      this.mockImport = new URL(url, location.href).pathname === '/api/import';
      if (!this.mockImport) super.open(method, url, ...rest);
    }
    setRequestHeader(...args) { if (!this.mockImport) super.setRequestHeader(...args); }
    send(body) {
      if (!this.mockImport) return super.send(body);
      setTimeout(() => {
        const ok = body && /\.zip$/i.test(body.name || '');
        transfer.staged = ok ? {
          createdAt: iso(now() - 86400000), schema: 11,
          counts: { follows: 12, downloads: 340, links: 5, books: 9100 },
          current: { follows: follows.size, downloads: files.length, links: 0, books: 9000 },
          files: { count: 340, bytes: 1.3e9, existing: 2 },
          queued: jobs.filter((j) => j.status === 'queued').length,
        } : null;
        Object.defineProperty(this, 'status', { value: ok ? 200 : 400 });
        Object.defineProperty(this, 'response', { value: ok ? transfer.staged : { error: '這不是匯出的 ZIP 檔' } });
        this.onload?.();
      }, 200);
    }
  };

  window.fetch = (input, init = {}) => {
    const url = typeof input === 'string' ? input : input.url;
    if (!/^\/api\//.test(new URL(url, location.href).pathname)) return realFetch(input, init);
    const body = init.body ? JSON.parse(init.body) : undefined;
    return handle(url, (init.method || 'GET').toUpperCase(), body);
  };
})();
