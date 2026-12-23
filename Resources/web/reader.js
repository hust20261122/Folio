/*
 * Folio · reading surface
 *
 * Owns the DOM: sanitises and mounts the blocks produced by markdown.js, patches them in
 * place when the file changes on disk, and runs the outline, find, math, highlighting,
 * diagrams and zoom. Native talks to it through `window.folio`; it answers through the
 * `folio` message handler. It never writes anything anywhere.
 */
(function () {
  'use strict';

  const $ = (id) => document.getElementById(id);
  const root = document.documentElement;
  const page = $('page'), doc = $('doc'), head = $('head'), foot = $('foot');
  const outline = $('outline'), pop = $('pop'), status = $('status'), zoom = $('zoom');
  const { parse, isCJK, escapeHtml } = window.FolioMarkdown;

  const bridge = window.webkit?.messageHandlers?.folio;
  const native = (type, data = {}) => {
    try { return Promise.resolve(bridge?.postMessage({ type, ...data })); } catch { return Promise.resolve(null); }
  };

  let current = null;       // payload of the open document
  let shown = null;         // path of the document whose blocks are on screen
  let renderToken = 0;      // invalidates async work of a previous document
  let headings = [];
  let nodes = [];           // the top-level blocks in order, wherever they sit (see `intoParts`)
  let busy = null;          // the load under way
  let partial = false;      // a long document is on screen but not all of it yet
  let pending = {};         // what has to wait for the end of it

  // ───────────────────────────── Lazy libraries ─────────────────────────────

  const loaded = new Map();
  function script(src) {
    if (!loaded.has(src)) {
      loaded.set(src, new Promise((ok, fail) => {
        const s = document.createElement('script');
        s.src = src; s.onload = ok; s.onerror = () => { loaded.delete(src); fail(new Error(src)); };
        document.head.appendChild(s);
      }));
    }
    return loaded.get(src);
  }
  const need = {
    highlight: () => script('vendor/highlight.min.js'),
    math: () => script('vendor/katex.min.js').then(() => script('vendor/katex-mhchem.min.js')),
    mermaid: () => script('vendor/mermaid.min.js'),
  };

  // ───────────────────────────── Sanitising ─────────────────────────────

  const DROP = 'script,style,iframe,object,embed,applet,frame,frameset,link,meta,base,title,textarea,select,template,noscript,foreignObject,portal,dialog';
  const ASSET = /^(?:IMG|VIDEO|AUDIO|SOURCE)$/;

  function assetURL(src, wiki) {
    const q = new URLSearchParams({ d: current.dir, [wiki ? 'w' : 'p']: src, v: String(current.version || 0) });
    return 'folio://file/?' + q;
  }

  function sanitize(fragment) {
    fragment.querySelectorAll(DROP).forEach((n) => n.remove());
    fragment.querySelectorAll('form').forEach((f) => f.replaceWith(...f.childNodes));
    fragment.querySelectorAll('input').forEach((i) => {
      if (i.type === 'checkbox') i.disabled = true; else i.remove();
    });
    for (const el of fragment.querySelectorAll('*')) {
      for (const { name, value } of [...el.attributes]) {
        const n = name.toLowerCase();
        if (n.startsWith('on') || n === 'srcdoc' || n === 'srcset' || n === 'formaction' || n === 'autofocus') el.removeAttribute(name);
        else if (n === 'style' && /position|z-index|url\(|expression|@import/i.test(value)) el.removeAttribute(name);
        else if ((n === 'href' || n === 'xlink:href') && /^\s*(?:javascript|vbscript|data):/i.test(value)) el.removeAttribute(name);
      }
      if (ASSET.test(el.tagName) && el.hasAttribute('src')) rewriteAsset(el);
    }
  }

  function rewriteAsset(el) {
    const src = el.getAttribute('src').trim();
    const wiki = el.hasAttribute('data-wiki');
    if (/^data:(?:image|audio|video)\//i.test(src)) return;
    if (/^(?:https?:)?\/\//i.test(src)) {
      if (current.remoteImages && el.tagName === 'IMG') { el.loading = 'lazy'; el.dataset.remote = src; return; }
      const a = document.createElement('a');
      a.className = 'remote';
      a.href = el.closest('a')?.getAttribute('href') || src;
      a.title = src;
      let host = ''; try { host = new URL(src, 'https://x').host; } catch {}
      a.textContent = el.getAttribute('alt') || host;
      const outer = el.closest('a');
      (outer && outer.childNodes.length === 1 && outer.parentNode ? outer : el).replaceWith(a);
      return;
    }
    if (/^[a-z][\w+.-]*:/i.test(src) && !/^file:/i.test(src)) { el.removeAttribute('src'); return; }
    if (el.tagName === 'IMG' && /\.(mp4|mov|m4v|webm|mp3|m4a|wav|ogg)(?:[?#]|$)/i.test(src)) {
      const media = document.createElement(/\.(mp3|m4a|wav|ogg)/i.test(src) ? 'audio' : 'video');
      media.controls = true; media.preload = 'metadata';
      media.src = assetURL(src, wiki);
      el.replaceWith(media);
      return;
    }
    el.setAttribute('src', assetURL(src, wiki));
    el.dataset.path = src;
    if (el.tagName === 'IMG') el.decoding = 'async';
  }

  // ───────────────────────────── Mounting blocks ─────────────────────────────

  function mount(block) {
    const t = document.createElement('template');
    t.innerHTML = block.html;
    const frag = t.content;
    sanitize(frag);
    const loose = [...frag.childNodes].some((n) => n.nodeType === 3 && n.data.trim());
    let node;
    if (frag.childElementCount === 1 && !loose) node = frag.firstElementChild;
    else {
      node = document.createElement('div');
      node.append(frag);
    }
    node._sig = block.html;
    node._line = block.line;
    return node;
  }

  function figures(node) {
    // A paragraph that only holds an image is a figure; its alt text is the caption.
    const ps = node.matches('p') ? [node] : node.querySelectorAll('p');
    for (const p of ps) {
      const imgs = p.querySelectorAll(':scope > img, :scope > a > img');
      if (!imgs.length || p.textContent.trim()) continue;
      p.classList.add('figure');
      if (imgs.length === 1) {
        const alt = imgs[0].title || imgs[0].alt;
        if (alt && !/^(?:image|img|screenshot|图片|alt text)?$/i.test(alt) && !/\.\w{3,4}$/.test(alt)) p.dataset.caption = alt;
      } else p.classList.add('gallery');
    }
  }

  const width = (s) => { let n = 0; for (const ch of s) n += isCJK(ch.codePointAt(0)) ? 2 : 1; return n; };
  const NUMERIC = /^[-+±~≈<>≤≥]?\s*[$¥€£]?\s*\d[\d,.]*\s*(?:%|‰|°|×|x|[a-zA-Zµ/]{1,5}|[\u4e00-\u9fa5]{1,2})?$/;

  function tables(node) {
    const list = node.matches('.table') ? [node] : node.querySelectorAll('.table, table');
    for (const wrap of list) {
      const table = wrap.matches('table') ? wrap : wrap.querySelector('table');
      if (!table || table._done) continue;
      table._done = true;
      table.querySelectorAll('code').forEach((c) => { if (c.textContent.length <= 28 && !/\s/.test(c.textContent)) c.classList.add('w'); });
      const ths = table.tHead?.rows[0]?.cells || [];
      const rows = [...(table.tBodies[0]?.rows || [])];
      for (let c = 0; c < ths.length; c++) {
        let longest = width(ths[c].textContent), numeric = rows.length > 1, any = false;
        for (const r of rows) {
          const text = r.cells[c]?.textContent.trim() || '';
          longest = Math.max(longest, width(text));
          if (text && text !== '-' && text !== '—') { any = true; if (!NUMERIC.test(text)) numeric = false; }
        }
        ths[c].style.minWidth = `calc(${Math.min(longest * 0.54, 13).toFixed(1)}em + 24px)`;
        if (numeric && any && !ths[c].style.textAlign) {
          ths[c].classList.add('num');
          rows.forEach((r) => r.cells[c]?.classList.add('num'));
        }
      }
    }
  }

  // A command or two to paste into a terminal: shown as a slim line, neighbours joined into one block.
  const SHELL = /^(?:bash|sh|zsh|fish|shell|console|terminal|powershell|pwsh|bat|cmd)$/;
  function commands(fig) {
    if (!SHELL.test(fig.dataset.lang || '') || fig.matches('.titled')) return;
    const code = fig.querySelector('pre > code').textContent.trimEnd();
    if (code.length < 400 && (code.match(/\n/g) || []).length < 2) fig.classList.add('cmd');
  }

  // ───────────────────────────── Math ─────────────────────────────

  function math(node) {
    const list = node.matches('.math') ? [node] : node.querySelectorAll('.math');
    for (const el of list) {
      if (el._done) continue;
      el._done = true;
      try {
        window.katex.render(el.dataset.tex, el, {
          displayMode: el.classList.contains('math-display'), throwOnError: true, strict: false, trust: false, output: 'html',
        });
      } catch (e) {
        el.textContent = el.dataset.tex;
        el.classList.add('math-error');
        el.title = String(e.message || e).replace(/^KaTeX parse error:\s*/, '');
      }
    }
  }

  // ───────────────────────────── Code ─────────────────────────────

  const LANG = {
    js: 'javascript', jsx: 'javascript', mjs: 'javascript', cjs: 'javascript', ts: 'typescript', tsx: 'typescript',
    py: 'python', rb: 'ruby', rs: 'rust', sh: 'bash', zsh: 'bash', fish: 'bash', console: 'shell', terminal: 'shell',
    yml: 'yaml', md: 'markdown', mdx: 'markdown', objc: 'objectivec', 'objective-c': 'objectivec', 'c++': 'cpp', cc: 'cpp', h: 'cpp', hpp: 'cpp',
    cs: 'csharp', kt: 'kotlin', kts: 'kotlin', html: 'xml', htm: 'xml', svg: 'xml', vue: 'xml', svelte: 'xml', plist: 'xml',
    toml: 'ini', conf: 'ini', env: 'bash', dotenv: 'bash', make: 'makefile', mk: 'makefile', docker: 'dockerfile', containerfile: 'dockerfile',
    proto: 'protobuf', tf: 'hcl', ps1: 'powershell', pwsh: 'powershell', bat: 'dos', cmd: 'dos', gql: 'graphql', jsonc: 'json', json5: 'json', jsonl: 'json',
    ex: 'elixir', exs: 'elixir', erl: 'erlang', hs: 'haskell', jl: 'julia', pl: 'perl', tex: 'latex', patch: 'diff', postgres: 'pgsql', postgresql: 'pgsql',
    sqlite: 'sql', mysql: 'sql', golang: 'go', ps: 'powershell', vb: 'vbnet', wat: 'wasm', asm: 'x86asm', nginxconf: 'nginx', viml: 'vim', clj: 'clojure',
  };
  const PLAIN = new Set(['', 'text', 'txt', 'plain', 'plaintext', 'output', 'log', 'ascii', 'tree', 'none', 'diagram', 'prompt']);
  const EXTRA = new Set(('dockerfile protobuf powershell dos elixir erlang haskell julia latex pgsql nginx vim clojure dart scala groovy gradle cmake ' +
    'matlab http apache applescript awk fortran ocaml fsharp elm lisp scheme prolog verilog vhdl x86asm armasm solidity handlebars twig stylus ' +
    'properties qml nix crystal d delphi tcl thrift processing mathematica sas stata gherkin glsl accesslog django erb haml puppet reasonml').split(' '));

  // Measured once per document: asking again after each block has changed would lay the whole page out every time.
  let roomFor = -1, roomSize = 0;
  function roomWidth() {
    if (roomFor !== renderToken) { roomFor = renderToken; roomSize = doc.clientWidth; }
    return roomSize;
  }
  addEventListener('resize', () => { roomFor = -1; });
  let cellFor = 0, cellSize = 8;
  function cellWidth() {
    if (cellFor !== renderToken) { cellFor = renderToken; cellSize = parseFloat(getComputedStyle(doc).fontSize) * .84 * .602; }
    return cellSize;
  }

  async function highlight(fig, token) {
    if (fig._done) return;
    fig._done = true;
    const code = fig.querySelector('pre > code');
    const raw = code.textContent;
    let lang = fig.dataset.lang || '';
    // Hide the language label where the first line of code runs underneath it.
    let room = roomWidth() - 70;
    for (let li = fig.closest('li'); li; li = li.parentElement.closest('li')) room -= 26;
    if ((width(raw.split('\n', 1)[0]) + lang.length) * cellWidth() > room) fig.classList.add('snug');
    lang = LANG[lang] || lang;
    if (fig.matches('.diagram')) {
      if (fig.isConnected) diagram(fig, code, raw); else drawings.push(() => diagram(fig, code, raw));
      return;
    }
    if (PLAIN.has(lang) || raw.length > 200000) return;
    if (!window.hljs.getLanguage(lang)) {
      if (!EXTRA.has(lang)) return;
      try { await script(`vendor/languages/${lang}.min.js`); } catch { return; }
      if (token !== renderToken || !window.hljs.getLanguage(lang)) return;
    }
    code.innerHTML = window.hljs.highlight(raw, { language: lang, ignoreIllegals: true }).value;
  }

  // Box drawings made by agents assume a terminal grid: CJK = 2 cells, the rest = 1.
  // Proportional fallback fonts break that, so every off-grid glyph is spaced back onto it.
  const measure = document.createElement('canvas').getContext('2d');
  function drawing(fig) {
    const lang = LANG[fig.dataset.lang] || fig.dataset.lang || '';
    if (/[\u2500-\u257f\u2580-\u259f]/.test(fig.querySelector('pre > code').textContent) && (PLAIN.has(lang) || !window.hljs?.getLanguage(lang))) fig.classList.add('diagram');
  }
  let drawings = [];   // need the page's fonts, so they wait until their blocks are in it
  function diagram(fig, code, raw) {
    const style = getComputedStyle(code);
    measure.font = `${style.fontSize} ${style.fontFamily}`;
    const cell = measure.measureText('0').width;
    const cache = new Map();
    const off = (ch) => {
      if (!cache.has(ch)) {
        const cp = ch.codePointAt(0);
        const cells = isCJK(cp) || /\p{Emoji_Presentation}/u.test(ch) ? 2 : 1;
        const w = measure.measureText(ch).width;
        cache.set(ch, Math.abs(w - cells * cell) < 0.05 ? 0 : cells);
      }
      return cache.get(ch);
    };
    let html = '', run = '', cells = 0;
    const flush = () => {
      if (run) html += cells === 2 ? `<i class="w2">${run}</i>` : cells === 1 ? `<i class="w1">${run}</i>` : escapeHtml(run);
      run = '';
    };
    for (const ch of raw) {
      const c = ch.codePointAt(0) < 0x80 ? 0 : off(ch);
      if (c !== cells || c) flush();       // off-grid glyphs get one box each
      cells = c;
      run += ch;
    }
    flush();
    code.innerHTML = html;
  }

  // ───────────────────────────── Mermaid ─────────────────────────────

  let mermaidTheme = null, mermaidSeq = 0;
  function mermaidConfig() {
    const v = (n) => getComputedStyle(root).getPropertyValue(n).trim();
    const dark = root.classList.contains('dark');
    return {
      startOnLoad: false, suppressErrorRendering: true, securityLevel: 'strict', theme: 'base', fontFamily: v('--font-ui'),
      // Colours belong to the reader's theme: half of another one on top of it left light words on light boxes.
      secure: ['secure', 'securityLevel', 'startOnLoad', 'maxTextSize', 'suppressErrorRendering', 'maxEdges', 'theme', 'themeVariables', 'themeCSS', 'darkMode', 'fontFamily'],
      flowchart: { curve: 'basis', padding: 14, minNodeWidth: 48, htmlLabels: false }, sequence: { mirrorActors: false },
      themeVariables: {
        darkMode: dark, background: v('--bg'), fontSize: '14px', fontFamily: v('--font-ui'),
        primaryColor: v('--surface'), primaryTextColor: v('--text'), primaryBorderColor: v('--text-3'),
        secondaryColor: v('--accent-soft-solid'), secondaryTextColor: v('--text'), secondaryBorderColor: v('--accent'),
        tertiaryColor: v('--bg'), tertiaryTextColor: v('--text'), tertiaryBorderColor: v('--line'),
        lineColor: v('--text-2'), textColor: v('--text'), mainBkg: v('--surface'), nodeBorder: v('--text-3'),
        clusterBkg: v('--list'), clusterBorder: v('--line'), titleColor: v('--text'), edgeLabelBackground: v('--bg'),
        actorBkg: v('--surface'), actorBorder: v('--text-3'), actorTextColor: v('--text'), actorLineColor: v('--line'),
        signalColor: v('--text-2'), signalTextColor: v('--text'), labelBoxBkgColor: v('--surface'), labelBoxBorderColor: v('--line'),
        labelTextColor: v('--text'), loopTextColor: v('--text'), noteBkgColor: v('--accent-soft-solid'), noteBorderColor: v('--accent'),
        noteTextColor: v('--text'), activationBkgColor: v('--accent-soft-solid'), activationBorderColor: v('--accent'),
      },
    };
  }

  /** A chart too wide to stay readable scrolls sideways; its edge fades out while there is more. */
  const chartEdge = (box) => box.classList.toggle('more', box.scrollWidth - box.clientWidth - box.scrollLeft > 4);
  const chartRoom = new ResizeObserver((entries) => entries.forEach((e) => (e.target.isConnected ? chartEdge(e.target) : chartRoom.unobserve(e.target))));

  async function drawChart(fig, token) {
    if (fig._theme === root.dataset.theme) return;
    fig._theme = root.dataset.theme;
    const src = fig.dataset.src;
    try {
      await need.mermaid();
      if (mermaidTheme !== root.dataset.theme) {
        window.mermaid.initialize(mermaidConfig());
        mermaidTheme = root.dataset.theme;
      }
      const draw = (text) => window.mermaid.render('mmd-' + ++mermaidSeq, text);
      const { svg } = await draw(src).catch((e) => {
        const mended = window.FolioMarkdown.mendFlowchart(src);
        if (!mended || mended === src) throw e;
        return draw(mended).catch(() => { throw e; });
      });
      if (token !== renderToken) return;
      const holder = document.createElement('div');
      holder.className = 'mmd';
      holder.innerHTML = svg;
      holder.querySelectorAll('script').forEach((n) => n.remove());
      // The name of a group goes on top of the lines that cross it.
      holder.querySelectorAll('.cluster > .cluster-label').forEach((name) => {
        const box = name.parentNode.querySelector('rect'), layer = name.closest('.clusters')?.parentNode.querySelector(':scope > .edgeLabels');
        if (!box || !layer) return;
        Object.assign(name.style, { paintOrder: 'stroke', stroke: box.style.fill || box.getAttribute('fill'), strokeWidth: '6px', strokeLinejoin: 'round' });
        layer.append(name);
      });
      const el = holder.querySelector('svg');
      const box = el?.viewBox?.baseVal;
      if (el && box?.width) { el.removeAttribute('height'); el.setAttribute('width', '100%'); el.style.maxWidth = Math.round(box.width) + 'px'; el.style.minWidth = Math.round(box.width * limits.chart) + 'px'; }
      keepAnchor(() => { fig.replaceChildren(holder); fig.classList.remove('failed'); fig.classList.add('ready'); });
      holder.addEventListener('scroll', () => chartEdge(holder), { passive: true });
      chartRoom.observe(holder);
    } catch (e) {
      if (token !== renderToken) return;
      const why = String(e?.message || e).split('\n')[0], line = /\bline (\d+)/.exec(why);
      const note = document.createElement('figcaption');
      note.textContent = `${line ? `第 ${line[1]} 行` : ''}语法有误，这张图画不出来，下面是原文`;
      note.title = why;
      keepAnchor(() => { fig.querySelector('figcaption')?.remove(); fig.prepend(note); fig.classList.add('failed'); });
    }
  }

  // ───────────────────────────── Enhancing (eager near the viewport) ─────────────────────────────

  const near = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (!e.isIntersecting) continue;
      near.unobserve(e.target);
      const t = e.target;
      if (t.matches('.chart')) drawChart(t, renderToken);
      else if (t.matches('figure.code')) highlight(t, renderToken);
      else if (t.matches('.part')) t.querySelectorAll('figure.code').forEach((f) => highlight(f, renderToken));
      else math(t);
    }
  }, { rootMargin: '1200px 0px' });

  const each = (node, sel, fn) => { if (node.matches(sel)) fn(node); node.querySelectorAll(sel).forEach(fn); };
  /** Everything that decides how tall a block is; works before the block is on the page. */
  function dress(node) {
    figures(node);
    tables(node);
    each(node, 'figure.code', commands);
    each(node, 'figure.code', drawing);
  }
  function enhance(node, eager) {
    dress(node);
    each(node, 'figure.code', (f) => (eager ? highlight(f, renderToken) : near.observe(f)));
    each(node, 'figure.chart', (f) => near.observe(f));
    if (eager) math(node); else each(node, '.math', (m) => near.observe(m));
  }

  // A long document is kept in sections of some sixty blocks. Whatever changes later (more text arriving, code
  // being coloured) then concerns one section and not a page of thousands of blocks. They have no box of their own,
  // and are only cut where no rule of reader.css looks at both neighbours: not after a heading or a rule, nor between figures.
  const limits = { long: 400, part: 60, chart: .72 };
  const glued = (a, b) => /^(?:H[1-6]|HR)$/.test(a.tagName) || (a.tagName === 'FIGURE' && b.tagName === 'FIGURE') || a === nodes[0] || a === nodes[1];
  function intoParts(list, out) {
    for (const n of list) {
      let part = out.at(-1);
      const last = part?.lastChild;
      if (!part || (part.childElementCount >= limits.part && !glued(last, n))) {
        part = document.createElement('section');
        part.className = 'part';
        out.push(part);
      }
      part.append(n);
    }
    return out;
  }

  /** After a change: neighbours that belong together may have ended up on two sides of a cut. */
  function mendParts() {
    const parts = [...doc.querySelectorAll(':scope > .part')];
    parts.forEach((x, i) => {
      const next = parts[i + 1];
      while (next?.firstChild && x.lastChild && glued(x.lastChild, next.firstChild)) next.prepend(x.lastChild);
      if (!x.firstChild && parts.length > 1) x.remove();
    });
  }

  // ───────────────────────────── Header: byline + properties ─────────────────────────────

  function count(source) {
    const text = source.replace(/```[\s\S]*?```/g, ' ').replace(/<[^>]+>/g, ' ').replace(/https?:\/\/\S+/g, ' ');
    const cjk = (text.match(/[\u3400-\u9fff\uf900-\ufaff]/g) || []).length;
    const words = (text.match(/[A-Za-z0-9][\w'’-]*/g) || []).length;
    return { cjk, words, total: cjk + words, minutes: Math.max(1, Math.round(cjk / 420 + words / 230)) };
  }

  function buildHead(p, props, stats, hasTitle) {
    const bits = [];
    const b = p.byline || {};
    if (b.kind) bits.push(`<span class="kind">${escapeHtml(b.kind)}</span>`);
    if (b.agent) bits.push(`<span class="agent" style="--c:${escapeHtml(b.color || '')}"><i></i>${escapeHtml(b.agent)}</span>`);
    if (b.project) bits.push(`<span>${escapeHtml(b.project)}</span>`);
    if (b.modified) bits.push(`<time title="${escapeHtml(b.modifiedFull || '')}">${escapeHtml(b.modified)}</time>`);
    if (stats.total) bits.push(`<span>${stats.total.toLocaleString()} 字 · ${stats.minutes} 分钟</span>`);
    let html = `<div class="byline">${bits.join('')}</div>`;
    if (!hasTitle) html += `<h1 class="inline-title">${escapeHtml(p.title || '')}</h1>`;
    const shown = props.filter((x) => (x.list ? x.list.length : x.value) && !/^(?:title|cssclass(?:es)?|aliases?)$/i.test(x.key));
    if (shown.length) {
      const cell = (x) => x.list
        ? x.list.map((v) => `<b>${escapeHtml(v)}</b>`).join('')
        : /^(?:true|false)$/i.test(x.value) ? `<b>${x.value.toLowerCase() === 'true' ? '是' : '否'}</b>`
        : /^https?:\/\/\S+$/.test(x.value) ? `<a href="${escapeHtml(x.value)}">${escapeHtml(x.value)}</a>`
        : escapeHtml(x.value);
      const rows = shown.map((x) => `<div><dt>${escapeHtml(x.key)}</dt><dd${x.raw ? ' class="raw"' : ''}>${cell(x)}</dd></div>`).join('');
      const brief = shown.length <= 6 && shown.every((x) => !x.raw && width(x.list ? x.list.join('  ') : x.value) <= 44);
      html += `<dl class="props${brief ? ' brief' : ''}">${rows}</dl>`;
    }
    head.innerHTML = html;
  }

  // The opening paragraph, when there is one, is set as an introduction.
  let lead = null;
  function setLead() {
    const p = nodes[nodes[0]?.matches('h1') ? 1 : 0];
    const ok = p?.matches('p:not(.figure):not(.toc-inline)') && p.nextElementSibling && !p.querySelector('img, br, .remote, .math-display') &&
      width(p.textContent.trim()) >= 16 && width(p.textContent.trim()) <= 320;
    if (lead && (lead !== p || !ok)) lead.classList.remove('lead');
    lead = ok ? p : null;
    lead?.classList.add('lead');
    page.classList.toggle('led', !!ok);
  }
  // Told by class and not with :has(), which makes every insertion into a long document expensive.
  function joinCommands() {
    for (const f of doc.querySelectorAll('figure.cmd')) f.classList.toggle('more', !!f.nextElementSibling?.matches('figure.cmd'));
  }

  // Themes may number the sections, unless the author already did.
  const NUMBERED = /^(?:[\d(（#@vV]|第|附录|阶段|步骤|part\b|step\b|phase\b|chapter\b|appendix\b|[一二三四五六七八九十]+[、.．:：\s]|[IVX]+[.、]|\p{Extended_Pictographic})/iu;
  function setCounted(list) {
    const h2 = list.filter((h) => h.level === 2 && !h.nested);
    doc.classList.toggle('counted', h2.length >= 2 && h2.length <= 40 && !h2.some((h) => NUMBERED.test(h.text.trim())));
  }

  function setFoot(next) {
    foot.innerHTML = next
      ? `<button type="button" class="next"><span><small>${escapeHtml(next.label)}</small><b>${escapeHtml(next.title)}</b></span><i></i></button>`
      : '';
  }
  foot.addEventListener('click', (e) => { if (e.target.closest('.next') && current?.next) native('open', { path: current.next.path }); });

  // ───────────────────────────── Load & live update ─────────────────────────────

  async function prepareLibraries(blocks) {
    const html = blocks.map((b) => b.html);
    const jobs = [];
    if (html.some((h) => h.includes('class="math'))) jobs.push(need.math());
    if (html.some((h) => h.includes('<figure class="code'))) jobs.push(need.highlight());
    await Promise.all(jobs).catch(() => {});
  }

  function describe(blocks, source) {
    const stats = count(source);
    root.classList.toggle('zh', stats.cjk > stats.words * 0.25);
    const firstH1 = blocks.slice(0, 6).some((b) => /<h1[\s>]/i.test(b.html));
    return { stats, hasTitle: firstH1 };
  }

  // Yields to rendering and input. Unlike a timer it is not slowed down while the window is hidden.
  const channel = new MessageChannel(), waiting = [];
  channel.port1.onmessage = () => waiting.shift()?.();
  // Work in the background takes small bites while the reader is doing something, larger ones otherwise.
  let touched = 0;
  for (const kind of ['wheel', 'keydown', 'pointerdown', 'scroll']) addEventListener(kind, () => { touched = performance.now(); }, { passive: true, capture: true });
  const bite = () => (performance.now() - touched < 400 ? 6 : 24);
  /** Once what is on the page now has been painted (a window that is not visible paints nothing: then shortly). */
  const painted = () => new Promise((go) => { requestAnimationFrame(() => breathe().then(go)); setTimeout(go, 120); });
  const breathe = () => new Promise((go) => { waiting.push(go); channel.port2.postMessage(0); });

  function load(p) {
    const job = build(p);
    busy = job;
    const done = () => { if (busy === job) busy = null; };
    job.then(done, done);
    return job;
  }

  async function build(p) {
    const started = performance.now();
    const token = ++renderToken;
    current = p;
    pending = {}; partial = false;
    closeZoom(); hidePop(); clearFind(false); status.classList.remove('on');
    const { blocks, props, headings: hs } = parse(p.source, { breaks: !!p.breaks });
    const parsed = performance.now();
    await prepareLibraries(blocks);
    if (token !== renderToken) return null;

    near.disconnect();
    const { stats, hasTitle } = describe(blocks, p.source);
    buildHead(p, props, stats, hasTitle);
    page.classList.toggle('empty', !blocks.length);

    // A long document shows its first screens at once; the rest follows in short slices (below).
    const long = blocks.length >= limits.long;
    const eager = p.source.length < 120000 || long;
    const anchor = p.hash && ` id="${escapeHtml(decodeURIComponentSafe(p.hash.replace(/^#/, '')))}"`;
    const target = p.line ? Math.max(0, blocks.findIndex((b, i) => b.line <= p.line && (blocks[i + 1]?.line || Infinity) > p.line))
      : p.hash ? Math.max(0, blocks.findIndex((b) => b.html.includes(anchor)))
      : (p.scroll?.i || 0);
    const firstBatch = long ? Math.min(blocks.length, Math.max(120, target + limits.part)) : blocks.length;
    partial = firstBatch < blocks.length;

    const frag = document.createDocumentFragment();
    nodes = blocks.slice(0, firstBatch).map(mount);
    const parts = long ? intoParts(nodes, []) : null;
    frag.append(...(parts || nodes));
    // Widths are settled and the text is finished before it goes in, so the page is only laid out once.
    headings = outlineItems(hs);
    drawings = [];
    layout(frag);
    doc.replaceChildren();
    shown = p.path;
    if (!long) nodes.forEach((n) => enhance(n, eager));
    else nodes.forEach((n, i) => {
      if (i >= target - 20) { enhance(n, true); return; }
      dress(n); math(n); each(n, 'figure.chart', (f) => near.observe(f));
    });
    doc.append(frag);
    flushDrawings();
    if (long) parts.forEach((x) => near.observe(x));
    joinCommands(); setLead(); setCounted(hs); setFoot(partial ? null : p.next);
    setHeadings(hs);
    page.classList.remove('enter'); void page.offsetWidth; page.classList.add('enter');

    if (p.query) runFind(p.query, { line: p.line });
    else if (p.line) scrollToNode(nodes[target], false);
    else if (p.hash) jump(p.hash, false);
    else restore(p.scroll);
    native('shown', { path: p.path });
    const first = performance.now() - started;

    if (partial) {
      touched = performance.now();
      await painted();
      if (token !== renderToken) return null;
      for (let at = firstBatch; at < blocks.length;) {
        await breathe();
        if (token !== renderToken) return null;
        const fresh = [], from = parts.length - 1;
        for (const until = performance.now() + bite(); at < blocks.length && performance.now() < until;) {
          const n = mount(blocks[at++]);
          dress(n); math(n);
          fresh.push(n);
        }
        // Whole sections are put together off the page; only the first few blocks may still belong to the last one.
        intoParts(fresh, parts);
        doc.append(...parts.slice(from + 1));
        parts.slice(from + 1).forEach((x) => near.observe(x));
        fresh.forEach((n) => each(n, 'figure.chart', (f) => near.observe(f)));
        nodes.push(...fresh);
      }
      joinCommands(); setFoot(p.next);
      finish(p);
    }
    resolveWiki(token);
    const ms = performance.now() - started;
    native('rendered', { path: p.path, ms, first, parse: parsed - started, blocks: blocks.length, total: stats.total, minutes: stats.minutes });
    return { ms, blocks: blocks.length };
  }
  function flushDrawings() { const list = drawings; drawings = []; list.forEach((draw) => draw()); }

  /** The last block of a long document is in: do what could not be done without it. */
  function finish(p) {
    const { jump: to, place } = pending;
    partial = false;
    measureHeadings();
    if (find.query) { if (find.ranges.length) runFind(find.query, { keep: true }); else runFind(find.query, { line: p.line }); }
    if (to) jump(to);
    if (place) reportPlace();
  }

  /** The file changed on disk: keep every unchanged block, fade in the new ones, hold the scroll position. */
  async function update(p) {
    // A change can arrive while the document is still being put on the page: it waits, and only the latest counts.
    if (busy && current?.path === p.path) {
      pending.update = p;
      await busy.catch(() => {});
      if (pending.update !== p || busy || current?.path !== p.path) return null;
      pending.update = null;
    }
    if (shown !== p.path) return load(p);
    const token = ++renderToken;
    current = { ...current, ...p };
    const { blocks, props, headings: hs } = parse(p.source, { breaks: !!current.breaks });
    await prepareLibraries(blocks);
    if (token !== renderToken) return null;
    const { stats, hasTitle } = describe(blocks, p.source);

    const old = nodes;
    let a = 0;
    while (a < old.length && a < blocks.length && old[a]._sig === blocks[a].html) { old[a]._line = blocks[a].line; a++; }
    let oz = old.length, nz = blocks.length;
    while (oz > a && nz > a && old[oz - 1]._sig === blocks[nz - 1].html) { oz--; nz--; old[oz]._line = blocks[nz].line; }

    const pool = new Map();
    old.slice(a, oz).forEach((n) => { const same = pool.get(n._sig); if (same) same.push(n); else pool.set(n._sig, [n]); });
    const plan = blocks.slice(a, nz).map((block) => ({ block, node: pool.get(block.html)?.shift() }));
    // Rewritten from top to bottom: quicker to set anew, from where the reader is.
    if (plan.filter((x) => !x.node).length > limits.long) {
      const { i, node } = topBlock(), query = find.query;
      const made = await load({ ...current, query: null, line: null, hash: null, scroll: { i, dy: node ? node.getBoundingClientRect().top : 0 } });
      if (made && query) runFind(query, { keep: true });
      return made;
    }

    const pinnedToEnd = innerHeight + scrollY >= document.documentElement.scrollHeight - 80 && scrollY > 0;
    const fresh = [];
    const middle = plan.map(({ block, node }) => {
      if (node) { node._line = block.line; return node; }
      const n = mount(block);
      fresh.push(n);
      return n;
    });
    keepAnchor(() => {
      buildHead(current, props, stats, hasTitle);
      const kept = new Set(middle), stay = old.slice(a, oz).filter((n) => kept.has(n)), moved = new Set();
      const before = old[oz] || null, home = before?.parentNode || old.at(-1)?.parentNode || doc;
      old.slice(a, oz).forEach((n) => { if (!kept.has(n)) n.remove(); });
      // Blocks that kept their order are not touched; the others go in between them.
      let k = 0;
      for (const n of middle) {
        while (moved.has(stay[k])) k++;
        if (n === stay[k]) { k++; continue; }
        const next = stay[k] || before;
        if (next) next.before(n); else home.append(n);
        moved.add(n);
      }
      nodes = [...old.slice(0, a), ...middle, ...old.slice(oz)];
      mendParts();
      fresh.forEach((n) => { enhance(n, true); n.classList.add('fresh'); n.addEventListener('animationend', () => n.classList.remove('fresh'), { once: true }); });
    });
    page.classList.toggle('empty', !blocks.length);
    joinCommands(); setLead(); setCounted(hs); setFoot(current.next);
    setHeadings(hs);
    if (pinnedToEnd) scrollTo({ top: document.documentElement.scrollHeight, behavior: 'smooth' });
    if (find.query) runFind(find.query, { keep: true });
    resolveWiki(token);
    return { changed: fresh.length };
  }

  async function resolveWiki(token) {
    const links = [...doc.querySelectorAll('a.wikilink')];
    if (!links.length) return;
    const names = [...new Set(links.map((a) => a.dataset.wiki.split('#')[0]).filter(Boolean))];
    const map = await native('resolve', { names, dir: current.dir });
    if (token !== renderToken || !map) return;
    for (const a of links) {
      const name = a.dataset.wiki.split('#')[0];
      a.classList.toggle('missing', !!name && !map[name]);
    }
  }

  // ───────────────────────────── Scroll memory ─────────────────────────────

  function topBlock() {
    const kids = nodes;
    let lo = 0, hi = kids.length - 1, best = 0;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (kids[mid].getBoundingClientRect().top <= 8) { best = mid; lo = mid + 1; } else hi = mid - 1;
    }
    return { i: best, node: kids[best] };
  }

  function keepAnchor(change) {
    const { node } = topBlock();
    const before = node?.isConnected && scrollY > 4 ? node.getBoundingClientRect().top : null;
    change();
    if (before != null && node.isConnected) {
      const delta = node.getBoundingClientRect().top - before;
      if (Math.abs(delta) > 0.5) scrollBy(0, delta);
    }
  }

  function restore(s) {
    const node = s && s.i >= 0 ? nodes[s.i] : null;
    if (!node || (s.i === 0 && s.dy >= 0)) { scrollTo(0, 0); return; }
    scrollTo(0, node.getBoundingClientRect().top + scrollY - s.dy);
  }

  let scrollTimer = 0;
  addEventListener('scroll', () => {
    hidePop();
    trackOutline();
    clearTimeout(scrollTimer);
    // How far one has read can only be told once the whole text is there.
    scrollTimer = setTimeout(() => { if (partial) pending.place = true; else reportPlace(); }, 180);
  }, { passive: true });
  function reportPlace() {
    if (!current) return;
    const { i, node } = topBlock();
    const max = document.documentElement.scrollHeight - innerHeight;
    native('scroll', {
      path: current.path, i: scrollY < 4 ? 0 : i, dy: scrollY < 4 || !node ? 0 : Math.round(node.getBoundingClientRect().top),
      progress: max > 4 ? Math.min(1, scrollY / max) : 1,
    });
  }

  function scrollToNode(node, smooth = true) {
    if (!node) return;
    for (let d = node.closest('details:not([open])'); d; d = d.parentElement?.closest('details:not([open])')) d.open = true;
    const top = node.getBoundingClientRect().top + scrollY - 28;
    scrollTo({ top, behavior: smooth && !matchMedia('(prefers-reduced-motion: reduce)').matches ? 'smooth' : 'instant' });
  }

  function jump(id, smooth = true) {
    id = decodeURIComponentSafe(id.replace(/^#/, ''));
    const esc = CSS.escape(id);
    const node = doc.querySelector('#' + esc) || doc.querySelector(`a[name="${esc}"]`) ||
      [...doc.querySelectorAll('h1,h2,h3,h4,h5,h6')].find((h) => h.textContent.trim() === id || h.id === FolioMarkdown.slugify(id));
    if (!node) { if (partial) pending.jump = id; return false; }
    scrollToNode(node, smooth);
    node.classList.remove('flash'); void node.offsetWidth; node.classList.add('flash');
    return true;
  }
  function decodeURIComponentSafe(s) { try { return decodeURIComponent(s); } catch { return s; } }

  // ───────────────────────────── Outline ─────────────────────────────

  let marks = [];
  function outlineItems(list) {
    const h1s = list.filter((h) => h.level === 1);
    let items = h1s.length === 1 && list[0] === h1s[0] ? list.slice(1) : list;
    items = items.filter((h) => h.text && !h.nested);
    const min = Math.min(...items.map((h) => h.level), 6);
    return items.filter((h) => h.level <= min + 2);
  }
  function setHeadings(list) {
    const items = headings = outlineItems(list);
    const min = Math.min(...items.map((h) => h.level), 6);
    outline.classList.toggle('none', items.length < 2);
    outline.innerHTML = '<div class="rail"></div><div class="panel"><div class="scroll"></div></div>';
    const rail = outline.firstChild, list2 = outline.querySelector('.scroll');
    rail.innerHTML = items.length <= 48 ? items.map((h) => `<i class="l${h.level - min}"></i>`).join('') : '';
    if (items.length > 48) rail.innerHTML = items.filter((h) => h.level === min).slice(0, 48).map(() => '<i class="l0"></i>').join('');
    // In groups, like the text itself: marking another entry then concerns sixty neighbours, not thousands.
    const entries = items.map((h) => `<a class="l${h.level - min}" href="#${escapeHtml(h.id)}" title="${escapeHtml(h.text)}">${escapeHtml(h.text)}</a>`);
    let groups = '';
    for (let i = 0; i < entries.length; i += limits.part) groups += `<div>${entries.slice(i, i + limits.part).join('')}</div>`;
    list2.innerHTML = groups;
    links = [...list2.querySelectorAll('a')]; activeIndex = -1;
    // With many headings only the upper ones have a tick; the others share the one before them.
    let tick = -1;
    ticks = items.map((h) => rail.children[items.length <= 48 || h.level === min ? ++tick : tick]);
    const toc = doc.querySelectorAll('p');
    for (const p of toc) {
      if (/^\[{1,2}toc\]{1,2}$/i.test(p.textContent.trim())) {
        p.className = 'toc-inline';
        p.innerHTML = items.map((h) => `<a class="l${h.level - min}" href="#${escapeHtml(h.id)}">${escapeHtml(h.text)}</a>`).join('');
      }
    }
    layout();
    measureHeadings();
    native('outline', { count: items.length });
  }

  function measureHeadings() {
    let last = 0;
    marks = headings.map((h) => {
      const n = document.getElementById(h.id);
      return last = n ? n.getBoundingClientRect().top + scrollY : partial ? Infinity : last;
    });
    trackOutline();
  }
  let measureTimer = 0;
  new ResizeObserver(() => { clearTimeout(measureTimer); measureTimer = setTimeout(measureHeadings, 80); }).observe(doc);

  // The contents list sits in the margin of a centred page when the window is wide, beside the text when
  // both just fit, and folds into a rail of ticks when there is no room (widths as in reader.css).
  let columnWidth = 720;
  function layout(content = doc) {
    const listed = headings.length >= 2 && root.dataset.outline !== 'hidden';
    const centred = innerWidth >= Math.min(columnWidth, innerWidth - 96) + 2 * 238;
    const least = content.querySelector('th:nth-child(5)') ? 680 : 520;   // wide tables come first
    const beside = listed && !centred && innerWidth >= 48 + Math.min(columnWidth, least) + 40 + 190;
    root.classList.toggle('beside', beside);
    root.classList.toggle('pin-outline', centred || beside);
  }
  addEventListener('resize', () => layout());

  let activeIndex = -1, links = [], ticks = [];
  function trackOutline() {
    if (!marks.length) { activeIndex = -1; return; }
    const y = scrollY + 90;
    const atEnd = innerHeight + scrollY >= document.documentElement.scrollHeight - 4;
    let i = -1;
    while (i + 1 < marks.length && marks[i + 1] <= y) i++;
    if (atEnd && scrollY > 0 && !partial) i = marks.length - 1;
    if (i === activeIndex) return;
    for (const list of [links, ticks]) { list[activeIndex]?.classList.remove('on'); list[i]?.classList.add('on'); }
    activeIndex = i;
    const on = links[i];
    if (on) {
      const box = outline.querySelector('.scroll');
      if (on.offsetTop < box.scrollTop + 24 || on.offsetTop + on.offsetHeight > box.scrollTop + box.clientHeight - 24) {
        box.scrollTop = on.offsetTop - box.clientHeight / 2;
      }
    }
  }

  // ───────────────────────────── Find ─────────────────────────────

  const find = { query: '', ranges: [], index: -1 };
  const supportsHighlights = typeof Highlight !== 'undefined' && CSS.highlights;

  function collect(query) {
    const needle = query.toLowerCase();
    const ranges = [];
    const walker = document.createTreeWalker(page, NodeFilter.SHOW_TEXT, {
      acceptNode: (n) => (n.parentElement.closest('figcaption, .katex-mathml, svg, .byline, .co-icon, #foot') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT),
    });
    // Join the text of each leaf block so matches may span <strong>, highlighted tokens, …
    const BLOCK = 'p,li,h1,h2,h3,h4,h5,h6,td,th,pre,dt,dd,summary,.co-title,.math-block,div';
    let group = [], owner = null;
    const scan = () => {
      if (!group.length) return;
      let text = '';
      const at = group.map((n) => { const s = text.length; text += n.data; return s; });
      const low = text.toLowerCase();
      if (low.length === text.length) {
        let i = -1, k = 0;
        while ((i = low.indexOf(needle, i + 1)) >= 0) {
          const end = i + needle.length;
          while (k + 1 < at.length && at[k + 1] <= i) k++;
          let e = k;
          while (e + 1 < at.length && at[e + 1] < end) e++;
          const r = document.createRange();
          r.setStart(group[k], i - at[k]);
          r.setEnd(group[e], end - at[e]);
          ranges.push(r);
          i = end - 1;
          if (ranges.length >= 5000) return;
        }
      }
      group = [];
    };
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      const o = n.parentElement.closest(BLOCK);
      if (o !== owner) { scan(); group = []; owner = o; }
      group.push(n);
      if (ranges.length >= 5000) break;
    }
    scan();
    return ranges;
  }

  function runFind(query, { line = 0, keep = false } = {}) {
    if (!query) { clearFind(); return { total: 0, index: 0 }; }
    const previous = find.index;
    find.query = query;
    find.ranges = collect(query);
    if (!find.ranges.length && /\s/.test(query.trim())) {
      // Library search matches every word; fall back to the longest one inside the page.
      const word = query.trim().split(/\s+/).sort((a, b) => b.length - a.length)[0];
      if (line) { find.query = word; find.ranges = collect(word); }
    }
    if (supportsHighlights) {
      CSS.highlights.set('find', new Highlight(...find.ranges));
    }
    if (!find.ranges.length) { find.index = -1; paintCurrent(false); return report(); }
    if (keep) find.index = Math.min(Math.max(previous, 0), find.ranges.length - 1);
    else {
      let from = 8;
      if (line) {
        const node = nodes.findLast((n) => n._line && n._line <= line);
        if (node) from = node.getBoundingClientRect().top - 2;
      }
      const i = find.ranges.findIndex((r) => r.getBoundingClientRect().top >= from);
      find.index = i < 0 ? 0 : i;
    }
    paintCurrent(!keep);
    return report();
  }

  function paintCurrent(scroll) {
    if (!supportsHighlights) return;
    const r = find.ranges[find.index];
    // Delete before set: WebKit only repaints the old range when its highlight goes away.
    CSS.highlights.delete('find-current');
    if (!r) return;
    const h = new Highlight(r); h.priority = 2;
    CSS.highlights.set('find-current', h);
    if (!scroll) return;
    const holder = r.startContainer.parentElement;
    for (let d = holder.closest('details:not([open])'); d; d = d.parentElement?.closest('details:not([open])')) d.open = true;
    const box = r.getBoundingClientRect();
    if (box.top < 60 || box.bottom > innerHeight - 60) scrollTo({ top: box.top + scrollY - innerHeight * 0.36, behavior: 'instant' });
  }

  function report() {
    const out = { total: find.ranges.length, index: find.index + 1 };
    native('find', out);
    return out;
  }
  function findStep(dir) {
    if (!find.ranges.length) return report();
    find.index = (find.index + dir + find.ranges.length) % find.ranges.length;
    paintCurrent(true);
    return report();
  }
  function clearFind(tell = true) {
    find.query = ''; find.ranges = []; find.index = -1;
    if (supportsHighlights) { CSS.highlights.delete('find'); CSS.highlights.delete('find-current'); }
    if (tell) report();
  }

  // ───────────────────────────── Links, copy, popovers ─────────────────────────────

  document.addEventListener('click', (e) => {
    const copy = e.target.closest('button.copy');
    if (copy) {
      const code = copy.closest('figure').querySelector('pre > code');
      native('copy', { text: code.textContent.replace(/\n$/, '') });
      copy.classList.add('done');
      setTimeout(() => copy.classList.remove('done'), 1400);
      return;
    }
    const a = e.target.closest('a');
    if (a) {
      e.preventDefault();
      hidePop();
      const newWindow = e.metaKey;
      if (a.dataset.wiki) {
        const [name, hash] = a.dataset.wiki.split('#');
        if (!name) jump(hash || ''); else native('link', { wiki: name, hash: hash || '', dir: current.dir, newWindow });
        return;
      }
      const href = a.getAttribute('href') || '';
      if (href.startsWith('#')) { jump(href); return; }
      if (href) native('link', { href, dir: current.dir, newWindow });
      return;
    }
    const img = e.target.closest('#doc img, #doc .mmd');
    if (img && !getSelection().toString()) openZoom(img);
  });
  document.addEventListener('auxclick', (e) => { if (e.target.closest('a')) e.preventDefault(); });
  document.addEventListener('dragstart', (e) => { if (e.target.closest?.('a, img')) e.preventDefault(); });

  document.addEventListener('error', (e) => {
    const el = e.target;
    if (el.tagName !== 'IMG' || !el.closest('#doc')) return;
    const span = document.createElement('span');
    span.className = 'broken';
    span.textContent = (el.alt ? el.alt + ' · ' : '') + '图片不存在';
    span.title = el.dataset.path || el.dataset.remote || '';
    const at = nodes.indexOf(el);
    if (at >= 0) { span._line = el._line; nodes[at] = span; }
    el.replaceWith(span);
  }, true);

  let hoverTimer = 0;
  document.addEventListener('mouseover', (e) => {
    const fn = e.target.closest('.fn-ref a');
    const a = e.target.closest('a');
    clearTimeout(hoverTimer);
    if (fn) { hoverTimer = setTimeout(() => showNote(fn), 120); return; }
    if (!e.target.closest('#pop')) hoverTimer = setTimeout(hidePop, 160);
    const label = a && !a.closest('#outline')
      ? (a.dataset.wiki ? a.dataset.wiki + (a.classList.contains('missing') ? ' — 没有找到这篇笔记' : '') : a.getAttribute('href') || '')
      : '';
    const hint = label.startsWith('#') ? '' : decodeURIComponentSafe(label);
    if (hint) status.textContent = hint;   // keeps its words while it fades out
    status.classList.toggle('on', !!hint);
  });
  document.addEventListener('mouseleave', () => { status.classList.remove('on'); });

  function showNote(ref) {
    const note = doc.querySelector(`#fn-${ref.dataset.fn}`);
    if (!note) return;
    pop.replaceChildren(...[...note.cloneNode(true).childNodes]);
    pop.querySelectorAll('.fn-back').forEach((n) => n.remove());
    pop.classList.add('on');
    const r = ref.getBoundingClientRect(), w = pop.offsetWidth, h = pop.offsetHeight;
    const left = Math.min(Math.max(16, r.left + r.width / 2 - w / 2), innerWidth - w - 16);
    const above = r.top - h - 10 > 8;
    pop.style.transform = `translate(${left}px, ${above ? r.top - h - 10 : r.bottom + 10}px)`;
  }
  function hidePop() { pop.classList.remove('on'); }

  // ───────────────────────────── Zoom ─────────────────────────────

  const view = { x: 0, y: 0, k: 1, fit: 1 };
  let stage = null;
  function openZoom(source) {
    stage = source.cloneNode(true);
    stage.className = 'stage' + (source.matches('.mmd') ? ' sheet mmd' : '');
    stage.removeAttribute('loading'); stage.removeAttribute('width'); stage.removeAttribute('height');
    const box = source.getBoundingClientRect();
    // A chart that was made smaller or scrolls is shown whole.
    const whole = source.querySelector?.('svg')?.viewBox?.baseVal;
    const nw = source.naturalWidth || Math.max(box.width, whole?.width || 0), nh = source.naturalHeight || Math.max(box.height, whole?.height || 0);
    const vector = source.matches('.mmd') || /\.svg/i.test(source.dataset?.path || '');
    const k = Math.min((innerWidth - 96) / nw, (innerHeight - 96) / nh, vector ? 3 : 1);
    stage.style.width = nw + 'px'; stage.style.height = nh + 'px';
    const svg = stage.querySelector?.('svg');
    if (svg) { svg.style.maxWidth = 'none'; svg.style.minWidth = '0'; svg.setAttribute('width', '100%'); svg.setAttribute('height', '100%'); }
    Object.assign(view, { k, fit: k, x: (innerWidth - nw * k) / 2, y: (innerHeight - nh * k) / 2 });
    zoom.replaceChildren(stage);
    place(false);
    zoom.classList.add('on');
    native('zoom', { on: true });
  }
  function place(animated) {
    if (!stage) return;
    stage.style.transition = animated ? 'transform .22s cubic-bezier(.2,.8,.2,1)' : 'none';
    stage.style.transform = `translate(${view.x}px, ${view.y}px) scale(${view.k})`;
  }
  function scaleAt(cx, cy, k, animated) {
    k = Math.min(Math.max(k, view.fit * 0.5), 12);
    view.x = cx - (cx - view.x) * (k / view.k);
    view.y = cy - (cy - view.y) * (k / view.k);
    view.k = k;
    place(animated);
  }
  function closeZoom() {
    if (!stage) return false;
    zoom.classList.remove('on');
    stage = null;
    native('zoom', { on: false });
    return true;
  }
  let drag = null, moved = false;
  zoom.addEventListener('pointerdown', (e) => { drag = { x: e.clientX - view.x, y: e.clientY - view.y, sx: e.clientX, sy: e.clientY }; moved = false; zoom.setPointerCapture(e.pointerId); });
  zoom.addEventListener('pointermove', (e) => {
    if (!drag) return;
    if (Math.hypot(e.clientX - drag.sx, e.clientY - drag.sy) > 3) moved = true;
    if (moved) { view.x = e.clientX - drag.x; view.y = e.clientY - drag.y; place(false); }
  });
  zoom.addEventListener('pointerup', () => { drag = null; if (!moved) closeZoom(); });
  zoom.addEventListener('wheel', (e) => {
    e.preventDefault();
    if (e.ctrlKey || e.metaKey) scaleAt(e.clientX, e.clientY, view.k * Math.exp(-e.deltaY / 180));
    else { view.x -= e.deltaX; view.y -= e.deltaY; place(false); }
  }, { passive: false });
  let pinch = 1;
  zoom.addEventListener('gesturestart', (e) => { e.preventDefault(); pinch = view.k; });
  zoom.addEventListener('gesturechange', (e) => { e.preventDefault(); scaleAt(e.clientX, e.clientY, pinch * e.scale); });
  addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      if (closeZoom()) { e.preventDefault(); return; }
      hidePop();
      native('escape');
    } else if (stage && (e.key === '=' || e.key === '+')) scaleAt(innerWidth / 2, innerHeight / 2, view.k * 1.3, true);
    else if (stage && e.key === '-') scaleAt(innerWidth / 2, innerHeight / 2, view.k / 1.3, true);
  });

  // ───────────────────────────── Appearance ─────────────────────────────

  function setStyle({ theme, dark, vars, serif, serifHead, outline: mode }) {
    keepAnchor(() => {
      if (serif != null) root.classList.toggle('serif', serif);
      if (serifHead != null) root.classList.toggle('serif-head', serifHead);
      if (vars) for (const [k, v] of Object.entries(vars)) root.style.setProperty(k, v);
      if (vars?.['--measure']) columnWidth = parseFloat(vars['--measure']);
      if (dark != null) root.classList.toggle('dark', dark);
      if (theme) root.dataset.theme = theme;
      if (mode) root.dataset.outline = mode;
      layout();
    });
    doc.querySelectorAll('figure.chart').forEach((f) => { if (f._theme && f._theme !== root.dataset.theme) drawChart(f, renderToken); });
  }

  function scrollPage(dir) {
    scrollBy({ top: dir * (innerHeight - 90), behavior: 'smooth' });
    const max = document.documentElement.scrollHeight - innerHeight;
    return dir > 0 ? scrollY < max - 4 : scrollY > 4;
  }

  function clear() {
    renderToken++; current = null; shown = null; headings = []; marks = []; nodes = []; lead = null;
    doc.replaceChildren(); head.replaceChildren(); foot.replaceChildren(); outline.classList.add('none');
  }

  window.folio = { load, update, setStyle, find: runFind, findStep, clearFind, jump, scrollPage, closeZoom, clear, limits };

  // Warm the libraries most documents need, after the first paint.
  const idle = window.requestIdleCallback || ((f) => setTimeout(f, 200));
  idle(() => { need.highlight(); });
  native('ready');
})();
