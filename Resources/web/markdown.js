/*
 * Folio · Markdown dialect
 *
 * Turns a Markdown source string into a list of self-contained top-level blocks
 * (`{ html, line }`). Everything here is a pure string → string transformation; the
 * DOM, sanitising and lazy renderers live in reader.js.
 *
 * CommonMark + GFM come from markdown-it. On top of that: CJK-aware emphasis and line
 * joining, math, callouts (GitHub / Obsidian / `:::`), footnotes, wiki links, task
 * lists, ==marks==, definition lists, emoji shortcodes, front matter.
 */
(function () {
  'use strict';

  const md = window.markdownit({ html: true, linkify: true, typographer: false, breaks: false });
  // "README.md" must not become a link to a Moldovan domain.
  md.linkify.set({ fuzzyLink: false, fuzzyEmail: false });

  const { escapeHtml, isPunctCharCode, isWhiteSpace, isSpace } = md.utils;

  // ───────────────────────────── CJK helpers ─────────────────────────────

  function isCJK(c) {
    return (c >= 0x2e80 && c <= 0x9fff) || (c >= 0xac00 && c <= 0xd7af) ||
      (c >= 0xf900 && c <= 0xfaff) || (c >= 0xfe30 && c <= 0xfe4f) ||
      (c >= 0xff00 && c <= 0xffef) || (c >= 0x20000 && c <= 0x3ffff);
  }

  function codeBefore(src, i) {
    if (i <= 0) return 0x20;
    const c = src.charCodeAt(i - 1);
    return (c & 0xfc00) === 0xdc00 && i > 1 ? src.codePointAt(i - 2) : c;
  }

  // CommonMark's flanking rules assume spaces between words, so `**重点：**后文` never
  // closes. Treat CJK neighbours the way the rules treat whitespace.
  md.inline.State.prototype.scanDelims = function (start, canSplitWord) {
    const max = this.posMax, src = this.src, marker = src.charCodeAt(start);
    const last = codeBefore(src, start);
    let pos = start;
    while (pos < max && src.charCodeAt(pos) === marker) pos++;
    const next = pos < max ? src.codePointAt(pos) : 0x20;

    const lastCJK = isCJK(last), nextCJK = isCJK(next);
    const lastPunct = isPunctCharCode(last), nextPunct = isPunctCharCode(next);
    const lastWS = isWhiteSpace(last), nextWS = isWhiteSpace(next);

    const left = !nextWS && (!nextPunct || nextCJK || lastWS || lastPunct || lastCJK);
    const right = !lastWS && (!lastPunct || lastCJK || nextWS || nextPunct || nextCJK);
    return {
      can_open: left && (canSplitWord || !right || lastPunct),
      can_close: right && (canSplitWord || !left || nextPunct),
      length: pos - start,
    };
  };

  // Full-width punctuation carries half an em of blank. Where two marks meet (`）、` `：“`) the
  // blanks add up to a hole in the line, so the first one gives up its half (CLREQ 标点挤压).
  const SQUEEZE = /[）」』】》〉”’，。、；：](?=[）」』】》〉”’，。、；：！？（「『【《〈“‘])|[（「『【《〈“‘](?=[（「『【《〈“‘])/g;
  md.renderer.rules.text = (tokens, i) => {
    const html = escapeHtml(tokens[i].content);
    return html.replace(SQUEEZE, (c, at) => `<span class="sq${/[“”‘’]/.test(c + html[at + 1]) ? ' q' : ''}">${c}</span>`);
  };

  // An English paragraph inside a Chinese document keeps Latin quotes and italics.
  md.core.ruler.push('latin', (state) => {
    state.tokens.forEach((t, i) => {
      if (t.type !== 'inline' || !/[A-Za-z]{2}/.test(t.content) || [...t.content].some((c) => isCJK(c.codePointAt(0)))) return;
      let o = i - 1;
      while (o > 0 && state.tokens[o].hidden) o--;
      if (state.tokens[o]?.nesting === 1) state.tokens[o].attrSet('lang', 'en');
    });
  });

  // A soft line break between two CJK characters is an editor artefact, not a space.
  md.renderer.rules.softbreak = function (tokens, i, options) {
    if (options.breaks) return '<br>\n';
    const text = (t, end) => {
      if (!t) return 0;
      if (t.type === 'text' || t.type === 'code_inline') {
        return end ? codeBefore(t.content, t.content.length) : (t.content.codePointAt(0) || 0);
      }
      return 0;
    };
    let a = i - 1, b = i + 1;
    while (a >= 0 && (tokens[a].nesting !== 0 || (tokens[a].type === 'text' && !tokens[a].content))) a--;
    while (b < tokens.length && (tokens[b].nesting !== 0 || (tokens[b].type === 'text' && !tokens[b].content))) b++;
    const before = text(tokens[a], true), after = text(tokens[b], false);
    return isCJK(before) && isCJK(after) ? '' : '\n';
  };

  // ───────────────────────────── Math ─────────────────────────────

  const mathSpan = (tex, display) =>
    `<span class="math${display ? ' math-display' : ''}" data-tex="${escapeHtml(tex)}">${escapeHtml(tex)}</span>`;

  function isEscaped(src, pos) {
    let n = 0;
    while (pos - 1 - n >= 0 && src.charCodeAt(pos - 1 - n) === 0x5c) n++;
    return n % 2 === 1;
  }

  md.inline.ruler.before('escape', 'math_tex', (state, silent) => {
    const { src, pos } = state;
    if (src.charCodeAt(pos) !== 0x5c) return false;
    const open = src[pos + 1];
    if (open !== '(' && open !== '[') return false;
    const close = open === '(' ? '\\)' : '\\]';
    const end = src.indexOf(close, pos + 2);
    if (end < 0 || end >= state.posMax) return false;
    const tex = src.slice(pos + 2, end).trim();
    if (!tex) return false;
    if (!silent) {
      const t = state.push('math_inline', '', 0);
      t.content = tex;
      t.meta = { display: open === '[' };
    }
    state.pos = end + 2;
    return true;
  });

  md.inline.ruler.after('math_tex', 'math_dollar', (state, silent) => {
    const { src, pos, posMax } = state;
    if (src.charCodeAt(pos) !== 0x24) return false;
    const display = src.charCodeAt(pos + 1) === 0x24;
    const n = display ? 2 : 1;
    const start = pos + n;
    if (start >= posMax) return false;
    if (!display) {
      // `$5`, `US$`, `$HOME/$USER`: prices and shell variables are not formulas.
      if (/\s/.test(src[start]) || /[A-Za-z0-9$]/.test(src[pos - 1] || '')) return false;
    }
    let end = start;
    for (;;) {
      end = src.indexOf(display ? '$$' : '$', end);
      if (end < 0 || end >= posMax) return false;
      if (!isEscaped(src, end)) break;
      end++;
    }
    if (end === start) return false;
    if (!display && (/\s/.test(src[end - 1]) || /[A-Za-z0-9]/.test(src[end + 1] || ''))) return false;
    if (!silent) {
      const t = state.push('math_inline', '', 0);
      t.content = src.slice(start, end).trim();
      t.meta = { display };
    }
    state.pos = end + n;
    return true;
  });

  function mathBlock(open, close) {
    return (state, startLine, endLine, silent) => {
      let pos = state.bMarks[startLine] + state.tShift[startLine];
      let max = state.eMarks[startLine];
      if (state.sCount[startLine] - state.blkIndent >= 4) return false;
      if (!state.src.startsWith(open, pos)) return false;
      pos += open.length;
      let first = state.src.slice(pos, max);
      let last = '', next = startLine, found = false;
      if (first.trim().endsWith(close)) {
        first = first.trim().slice(0, -close.length);
        found = true;
      } else if (first.includes(close)) {
        return false; // `$$a$$ and text` is a paragraph
      }
      if (silent) return true;
      while (!found) {
        next++;
        if (next >= endLine) break;
        pos = state.bMarks[next] + state.tShift[next];
        max = state.eMarks[next];
        if (pos < max && state.tShift[next] < state.blkIndent) break;
        const line = state.src.slice(pos, max);
        if (line.trim().endsWith(close)) {
          last = line.trim().slice(0, -close.length);
          found = true;
        }
      }
      if (!found) return false;
      state.line = next + 1;
      const t = state.push('math_block', '', 0);
      t.block = true;
      const body = next > startLine + 1 ? state.getLines(startLine + 1, next, state.tShift[startLine], true) : '';
      t.content = [first.trim(), body.replace(/\n+$/, ''), last.trim()].filter(Boolean).join('\n');
      t.map = [startLine, state.line];
      return true;
    };
  }
  const MATH_ALT = { alt: ['paragraph', 'reference', 'blockquote', 'list'] };
  md.block.ruler.after('blockquote', 'math_block', mathBlock('$$', '$$'), MATH_ALT);
  md.block.ruler.after('math_block', 'math_block_tex', mathBlock('\\[', '\\]'), MATH_ALT);

  md.renderer.rules.math_inline = (t, i) => mathSpan(t[i].content, t[i].meta.display);
  md.renderer.rules.math_block = (t, i) => `<div class="math-block">${mathSpan(t[i].content, true)}</div>\n`;

  // ───────────────────────────── Wiki links ─────────────────────────────

  md.inline.ruler.before('link', 'wikilink', (state, silent) => {
    const { src, pos, posMax } = state;
    const embed = src.charCodeAt(pos) === 0x21;
    const s = embed ? pos + 1 : pos;
    if (src.charCodeAt(s) !== 0x5b || src.charCodeAt(s + 1) !== 0x5b) return false;
    const end = src.indexOf(']]', s + 2);
    if (end < 0 || end + 2 > posMax) return false;
    const inner = src.slice(s + 2, end);
    if (!inner.trim() || /[\n\[\]]/.test(inner)) return false;
    if (!silent) {
      const bar = inner.indexOf('|');
      const t = state.push('wikilink', '', 0);
      t.meta = {
        embed,
        target: (bar < 0 ? inner : inner.slice(0, bar)).replace(/\\$/, '').trim(),
        label: bar < 0 ? '' : inner.slice(bar + 1).trim(),
      };
    }
    state.pos = end + 2;
    return true;
  });

  md.renderer.rules.wikilink = (tokens, i) => {
    const { embed, target, label } = tokens[i].meta;
    if (embed && /\.(png|jpe?g|gif|webp|svg|avif|heic|bmp|tiff?|mp4|mov|m4v|webm|mp3|m4a|wav|ogg)$/i.test(target)) {
      const size = /^(\d+)(?:x(\d+))?$/.exec(label);
      return `<img src="${escapeHtml(target)}" data-wiki alt="${escapeHtml(size ? '' : label)}"` +
        (size ? ` width="${size[1]}"${size[2] ? ` height="${size[2]}"` : ''}` : '') + '>';
    }
    const shown = label || target.replace(/^#/, '').replace(/#\^?/, ' › ');
    return `<a class="wikilink" data-wiki="${escapeHtml(target)}" href="#">${escapeHtml(shown)}</a>`;
  };

  // ───────────────────────────── ==mark== ─────────────────────────────

  md.inline.ruler.before('emphasis', 'mark', (state, silent) => {
    const { src, pos, posMax } = state;
    if (src.charCodeAt(pos) !== 0x3d || src.charCodeAt(pos + 1) !== 0x3d) return false;
    if (src.charCodeAt(pos + 2) === 0x3d || /\s/.test(src[pos + 2] || ' ')) return false;
    const end = src.indexOf('==', pos + 2);
    if (end < 0 || end + 2 > posMax || /\s/.test(src[end - 1]) || src[end + 2] === '=') return false;
    if (!silent) {
      state.push('mark_open', 'mark', 1);
      state.pos = pos + 2;
      state.posMax = end;
      state.md.inline.tokenize(state);
      state.push('mark_close', 'mark', -1);
    }
    state.pos = end + 2;
    state.posMax = posMax;
    return true;
  });

  // ───────────────────────────── Callouts ─────────────────────────────

  const CALLOUT_ALIAS = {
    note: 'note', info: 'note', todo: 'note',
    tip: 'tip', hint: 'tip', success: 'tip', check: 'tip', done: 'tip',
    important: 'important', abstract: 'important', summary: 'important', tldr: 'important', example: 'important',
    warning: 'warning', attention: 'warning', question: 'warning', help: 'warning', faq: 'warning',
    caution: 'caution', danger: 'caution', error: 'caution', bug: 'caution', failure: 'caution', fail: 'caution', missing: 'caution',
    quote: 'quote', cite: 'quote', details: 'quote',
  };
  const CALLOUT_LABEL = {
    note: '说明', info: '信息', todo: '待办', tip: '提示', hint: '提示', success: '成功', check: '完成', done: '完成',
    important: '重要', abstract: '摘要', summary: '摘要', tldr: 'TL;DR', example: '示例',
    warning: '注意', attention: '注意', question: '问题', help: '帮助', faq: '常见问题',
    caution: '警告', danger: '危险', error: '错误', bug: 'Bug', failure: '失败', fail: '失败', missing: '缺失',
    quote: '引用', cite: '引用', details: '详情',
  };
  const ICON = {
    note: '<circle cx="8" cy="8" r="6.25"/><path d="M8 7.4v3.4M8 5.2v.01"/>',
    tip: '<path d="M6 13.2h4M6.3 11c0-1.2-2-2.1-2-4.6a3.7 3.7 0 0 1 7.4 0c0 2.5-2 3.4-2 4.6z"/>',
    important: '<path d="M8 1.9l1.7 3.9 4.2.4-3.2 2.8 1 4.2L8 11l-3.7 2.2 1-4.2L2.100 6.200l4.200-.4z"/>',
    warning: '<path d="M8 2.200l6.200 11H1.800z"/><path d="M8 6.600v3M8 11.400v.01"/>',
    caution: '<path d="M5.400 1.800h5.200l3.600 3.600v5.200l-3.600 3.600H5.400L1.800 10.600V5.400z"/><path d="M8 4.900v3.700M8 11v.01"/>',
    quote: '<path d="M6.600 4.200C4.300 5 3 6.700 3 9.200v2.600h3.800V8.200H4.900M13.200 4.200c-2.300.8-3.600 2.500-3.600 5v2.600h3.800V8.200h-1.900"/>',
  };

  function calloutOpen({ type, title, fold }) {
    const kind = CALLOUT_ALIAS[type] || 'note';
    const label = title || `<span>${CALLOUT_LABEL[type] || escapeHtml(type)}</span>`;
    const icon = `<svg class="co-icon" viewBox="0 0 16 16" aria-hidden="true">${ICON[kind]}</svg>`;
    return fold
      ? `<details class="callout co-${kind}"${fold === '-' ? '' : ' open'}><summary class="co-title">${icon}${label}<i class="co-chev"></i></summary><div class="co-body">\n`
      : `<div class="callout co-${kind}"><div class="co-title">${icon}${label}</div><div class="co-body">\n`;
  }
  md.renderer.rules.callout_open = (t, i, opts, env) => {
    const m = t[i].meta;
    return calloutOpen({ ...m, title: m.title ? md.renderInline(m.title, env) : '' });
  };
  md.renderer.rules.callout_close = (t, i) => (t[i].meta.fold ? '</div></details>\n' : '</div></div>\n');

  // > [!NOTE]  ·  > [!tip]- Folded title
  md.core.ruler.after('block', 'callouts', (state) => {
    const tokens = state.tokens;
    for (let i = 0; i + 2 < tokens.length; i++) {
      if (tokens[i].type !== 'blockquote_open' || tokens[i + 1].type !== 'paragraph_open') continue;
      const inline = tokens[i + 2];
      const m = /^\[!([\w-]+)\]([+-]?)[ \t]*([^\n]*)(?:\n|$)/.exec(inline.content);
      if (!m) continue;
      const meta = { type: m[1].toLowerCase(), fold: m[2], title: m[3].trim() };
      let depth = 1, j = i + 1;
      for (; j < tokens.length; j++) {
        if (tokens[j].type === 'blockquote_open') depth++;
        else if (tokens[j].type === 'blockquote_close' && --depth === 0) break;
      }
      tokens[i].type = 'callout_open';
      tokens[j].type = 'callout_close';
      tokens[i].meta = tokens[j].meta = meta;
      inline.content = inline.content.slice(m[0].length);
      if (!inline.content.trim()) tokens.splice(i + 1, 3);
    }
  });

  // ::: tip Title … :::
  md.block.ruler.before('fence', 'container', (state, startLine, endLine, silent) => {
    const lineAt = (n) => state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n]);
    const m = /^(:{3,})\s*(?:\{?\.?)([A-Za-z][\w-]*)\}?\s*(.*)$/.exec(lineAt(startLine));
    if (!m || !CALLOUT_ALIAS[m[2].toLowerCase()]) return false;
    if (silent) return true;
    let next = startLine, depth = 1;
    while (++next < endLine) {
      const l = lineAt(next);
      if (/^:{3,}\s*$/.test(l)) { if (--depth === 0) break; }
      else if (/^:{3,}\s*\{?\.?[A-Za-z]/.test(l)) depth++;
    }
    const type = m[2].toLowerCase();
    const meta = { type, title: m[3].replace(/^\[|\]$/g, '').trim(), fold: type === 'details' ? '-' : '' };
    const oldParent = state.parentType, oldMax = state.lineMax;
    state.parentType = 'container';
    state.lineMax = next;
    const open = state.push('callout_open', 'div', 1);
    open.block = true; open.meta = meta; open.map = [startLine, next];
    state.md.block.tokenize(state, startLine + 1, next);
    const close = state.push('callout_close', 'div', -1);
    close.block = true; close.meta = meta;
    state.parentType = oldParent;
    state.lineMax = oldMax;
    state.line = Math.min(next + 1, endLine);
    return true;
  }, { alt: ['paragraph', 'reference', 'blockquote', 'list'] });

  // ::: mermaid … ::: (Azure DevOps)
  md.block.ruler.before('fence', 'chart_container', (state, startLine, endLine, silent) => {
    const lineAt = (n) => state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n]);
    if (!/^:{3,}\s*\{?\.?mermaid\}?\s*$/i.test(lineAt(startLine))) return false;
    let next = startLine;
    while (++next < endLine && !/^:{3,}\s*$/.test(lineAt(next)));
    if (next >= endLine) return false;
    if (silent) return true;
    const t = state.push('fence', 'code', 0);
    t.info = 'mermaid'; t.markup = ':::'; t.map = [startLine, next + 1];
    t.content = state.getLines(startLine + 1, next, state.sCount[startLine], true);
    state.line = next + 1;
    return true;
  }, { alt: ['paragraph', 'reference', 'blockquote', 'list'] });

  // %% Obsidian comment %%
  md.block.ruler.before('fence', 'obsidian_comment', (state, startLine, endLine, silent) => {
    const lineAt = (n) => state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n]).trim();
    const first = lineAt(startLine);
    if (!first.startsWith('%%')) return false;
    let next = startLine;
    if (!(first.length > 3 && first.endsWith('%%'))) {
      while (++next < endLine && !lineAt(next).endsWith('%%'));
      if (next >= endLine) return false;
    }
    if (!silent) state.line = next + 1;
    return true;
  });

  // ───────────────────────────── Footnotes ─────────────────────────────

  md.block.ruler.before('reference', 'footnote_def', (state, startLine, endLine, silent) => {
    const start = state.bMarks[startLine] + state.tShift[startLine];
    const max = state.eMarks[startLine];
    const m = /^\[\^([^\s\]]+)\]:[ \t]*/.exec(state.src.slice(start, max));
    if (!m) return false;
    if (silent) return true;
    const notes = (state.env.footnotes ||= { defs: {}, order: [], count: {} });

    // Collect the lazy/indented continuation and tokenize it on its own.
    const lines = [state.src.slice(start + m[0].length, max)];
    let next = startLine + 1;
    for (; next < endLine; next++) {
      if (state.isEmpty(next)) {
        let k = next;
        while (k < endLine && state.isEmpty(k)) k++;
        if (k >= endLine || state.sCount[k] < state.blkIndent + 2) break;
        lines.push('');
        continue;
      }
      const raw = state.src.slice(state.bMarks[next], state.eMarks[next]);
      if (state.sCount[next] < state.blkIndent + 2 &&
          (lines[lines.length - 1] === '' || /^\s*(\[\^[^\s\]]+\]:|#{1,6}\s|[-*+]\s|\d+[.)]\s|>|```|\|)/.test(raw))) break;
      lines.push(raw.replace(/^(?: {1,4}|\t)/, ''));
    }
    notes.defs[m[1]] = lines.join('\n').trim();
    state.line = next;
    return true;
  }, { alt: ['paragraph', 'reference'] });

  function footnoteRef(env, label, text) {
    const notes = (env.footnotes ||= { defs: {}, order: [], count: {} });
    if (text != null) notes.defs[label] = text;
    let n = notes.order.indexOf(label) + 1;
    if (!n) n = notes.order.push(label);
    const k = (notes.count[label] = (notes.count[label] || 0) + 1);
    return { n, k };
  }

  md.inline.ruler.after('wikilink', 'footnote_ref', (state, silent) => {
    const { src, pos, posMax } = state;
    let label, text = null, end;
    if (src.startsWith('[^', pos)) {
      end = src.indexOf(']', pos + 2);
      if (end < 0 || end >= posMax) return false;
      label = src.slice(pos + 2, end);
      if (!label || /\s/.test(label) || state.env.footnotes?.defs[label] === undefined) return false;
    } else if (src.startsWith('^[', pos)) {
      end = state.md.helpers.parseLinkLabel(state, pos + 1);
      if (end < 0) return false;
      text = src.slice(pos + 2, end);
      label = '\u0000inline' + pos + text;
    } else return false;
    if (!silent) {
      const t = state.push('footnote_ref', '', 0);
      t.meta = footnoteRef(state.env, label, text);
    }
    state.pos = end + 1;
    return true;
  });
  // H~2~O and x^2^. A tilde pair standing alone is still GFM strikethrough.
  md.inline.ruler.before('strikethrough', 'sub_sup', (state, silent) => {
    const { src, pos, posMax } = state;
    const mark = src[pos];
    if ((mark !== '~' && mark !== '^') || src[pos + 1] === mark || src[pos - 1] === mark || !pos) return false;
    if (mark === '~' ? !/[A-Za-z0-9)\]]/.test(src[pos - 1]) : /\s/.test(src[pos - 1])) return false;
    const end = src.indexOf(mark, pos + 1);
    if (end < 0 || end >= posMax || end - pos > 24 || src[end + 1] === mark) return false;
    const text = src.slice(pos + 1, end);
    if (!text || /[\s`\[\]<>|]/.test(text)) return false;
    if (!silent) {
      const tag = mark === '~' ? 'sub' : 'sup';
      state.push('sub_sup_open', tag, 1);
      state.push('text', '', 0).content = text;
      state.push('sub_sup_close', tag, -1);
    }
    state.pos = end + 1;
    return true;
  });

  md.renderer.rules.footnote_ref = (t, i) => {
    const { n, k } = t[i].meta;
    // The word joiner keeps the number on the same line as the word it belongs to.
    return `&#8288;<sup class="fn-ref"><a href="#fn-${n}" id="fnref-${n}${k > 1 ? '-' + k : ''}" data-fn="${n}">${n}</a></sup>`;
  };

  function renderFootnotes(env) {
    const notes = env.footnotes;
    if (!notes || !notes.order.length) return '';
    let html = '<section class="footnotes"><ol>';
    for (let i = 0; i < notes.order.length; i++) { // may grow while rendering
      const label = notes.order[i];
      const sub = { footnotes: notes, nested: true };
      const body = md.render(notes.defs[label] || '', sub).trim();
      const back = ` <a class="fn-back" href="#fnref-${i + 1}" aria-label="返回正文">↩</a>`;
      html += `<li id="fn-${i + 1}">${body.endsWith('</p>') ? body.slice(0, -4) + back + '</p>' : body + back}</li>`;
    }
    return html + '</ol></section>';
  }

  // ───────────────────────────── Definition lists ─────────────────────────────

  md.block.ruler.before('paragraph', 'deflist', (state, startLine, endLine, silent) => {
    const lineAt = (n) => state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n]);
    const isDef = (n) => n < endLine && state.sCount[n] - state.blkIndent < 4 && /^:[ \t]+\S/.test(lineAt(n));
    if (silent || state.isEmpty(startLine)) return false;
    let d = startLine + 1;
    if (d < endLine && state.isEmpty(d)) d++;
    if (!isDef(d)) return false;

    state.push('dl_open', 'dl', 1).map = [startLine, d];
    let line = startLine;
    while (line < endLine && !state.isEmpty(line)) {
      let def = line + 1;
      if (def < endLine && state.isEmpty(def)) def++;
      if (!isDef(def)) break;
      state.push('dt_open', 'dt', 1);
      const it = state.push('inline', '', 0);
      it.content = lineAt(line).trim(); it.children = []; it.map = [line, line + 1];
      state.push('dt_close', 'dt', -1);
      line = def;
      while (isDef(line)) {
        const body = [lineAt(line).replace(/^:[ \t]+/, '')];
        line++;
        while (line < endLine && !state.isEmpty(line) && !isDef(line) && !isDef(line + 1)) body.push(lineAt(line++));
        state.push('dd_open', 'dd', 1);
        const dt = state.push('inline', '', 0);
        dt.content = body.join('\n'); dt.children = []; dt.map = [line - body.length, line];
        state.push('dd_close', 'dd', -1);
        if (line < endLine && state.isEmpty(line) && isDef(line + 1)) line++;
      }
      let k = line;
      while (k < endLine && state.isEmpty(k)) k++;
      const kd = k + 1 < endLine && state.isEmpty(k + 1) ? k + 2 : k + 1;
      if (k < endLine && isDef(kd)) line = k; else break;
    }
    state.push('dl_close', 'dl', -1);
    state.line = line;
    return true;
  });

  // ───────────────────────────── Task lists ─────────────────────────────

  md.core.ruler.after('inline', 'tasks', (state) => {
    const tokens = state.tokens;
    for (let i = 2; i < tokens.length; i++) {
      if (tokens[i].type !== 'inline' || tokens[i - 1].type !== 'paragraph_open' || tokens[i - 2].type !== 'list_item_open') continue;
      const first = tokens[i].children[0];
      const m = first && first.type === 'text' && /^\[([ xX\-\/])\][ \u00a0]/.exec(tokens[i].content) && /^\[([ xX\-\/])\][ \u00a0]?/.exec(first.content);
      if (!m) continue;
      first.content = first.content.slice(m[0].length);
      const s = m[1].toLowerCase();
      const cls = s === 'x' ? 'done' : s === '-' ? 'dropped' : s === '/' ? 'doing' : '';
      tokens[i - 2].attrJoin('class', `task ${cls}`.trim());
      const box = new state.Token('html_inline', '', 0);
      box.content = `<span class="box" role="checkbox" aria-checked="${s === 'x'}"></span>`;
      tokens[i].children.unshift(box);
      const level = tokens[i - 2].level - 1;
      for (let j = i - 3; j >= 0; j--) {
        if (tokens[j].level === level && /_list_open$/.test(tokens[j].type)) {
          if (!/\btasks\b/.test(tokens[j].attrGet('class') || '')) tokens[j].attrJoin('class', 'tasks');
          break;
        }
      }
    }
  });

  // ───────────────────────────── Emoji shortcodes ─────────────────────────────

  const EMOJI = Object.fromEntries((
    'smile 😄 smiley 😃 grin 😁 joy 😂 rofl 🤣 wink 😉 blush 😊 heart_eyes 😍 thinking 🤔 sob 😭 cry 😢 scream 😱 sunglasses 😎 ' +
    'confused 😕 tired_face 😫 rage 😡 sleeping 😴 wave 👋 raised_hands 🙌 clap 👏 pray 🙏 muscle 💪 point_right 👉 point_left 👈 ' +
    'point_up ☝️ point_down 👇 ok_hand 👌 +1 👍 thumbsup 👍 -1 👎 thumbsdown 👎 eyes 👀 brain 🧠 robot 🤖 ghost 👻 skull 💀 poop 💩 ' +
    'heart ❤️ orange_heart 🧡 yellow_heart 💛 green_heart 💚 blue_heart 💙 purple_heart 💜 broken_heart 💔 sparkles ✨ star ⭐ star2 🌟 ' +
    'zap ⚡ boom 💥 fire 🔥 rainbow 🌈 sunny ☀️ cloud ☁️ snowflake ❄️ umbrella ☔ ocean 🌊 seedling 🌱 evergreen_tree 🌲 four_leaf_clover 🍀 ' +
    'apple 🍎 coffee ☕ beer 🍺 pizza 🍕 cake 🍰 tada 🎉 confetti_ball 🎊 gift 🎁 trophy 🏆 medal 🏅 dart 🎯 art 🎨 musical_note 🎵 ' +
    'rocket 🚀 airplane ✈️ car 🚗 ship 🚢 construction 🚧 rotating_light 🚨 triangular_flag_on_post 🚩 checkered_flag 🏁 house 🏠 ' +
    'computer 💻 iphone 📱 keyboard ⌨️ floppy_disk 💾 cd 💿 camera 📷 tv 📺 battery 🔋 electric_plug 🔌 bulb 💡 wrench 🔧 hammer 🔨 ' +
    'hammer_and_wrench 🛠️ nut_and_bolt 🔩 gear ⚙️ link 🔗 paperclip 📎 pushpin 📌 round_pushpin 📍 scissors ✂️ lock 🔒 unlock 🔓 key 🔑 ' +
    'mag 🔍 bell 🔔 mega 📣 loudspeaker 📢 speech_balloon 💬 email 📧 inbox_tray 📥 outbox_tray 📤 package 📦 memo 📝 pencil ✏️ pencil2 ✏️ ' +
    'book 📖 books 📚 bookmark 🔖 label 🏷️ clipboard 📋 page_facing_up 📄 file_folder 📁 open_file_folder 📂 card_index 📇 calendar 📅 ' +
    'date 📅 chart_with_upwards_trend 📈 chart_with_downwards_trend 📉 bar_chart 📊 moneybag 💰 dollar 💵 gem 💎 hourglass ⌛ alarm_clock ⏰ ' +
    'stopwatch ⏱️ watch ⌚ white_check_mark ✅ heavy_check_mark ✔️ ballot_box_with_check ☑️ x ❌ negative_squared_cross_mark ❎ ' +
    'heavy_plus_sign ➕ heavy_minus_sign ➖ question ❓ exclamation ❗ bangbang ‼️ warning ⚠️ no_entry ⛔ no_entry_sign 🚫 recycle ♻️ ' +
    'information_source ℹ️ arrow_right ➡️ arrow_left ⬅️ arrow_up ⬆️ arrow_down ⬇️ arrows_counterclockwise 🔄 back 🔙 soon 🔜 new 🆕 ' +
    'red_circle 🔴 orange_circle 🟠 yellow_circle 🟡 green_circle 🟢 large_blue_circle 🔵 purple_circle 🟣 white_circle ⚪ black_circle ⚫ ' +
    'one 1️⃣ two 2️⃣ three 3️⃣ four 4️⃣ five 5️⃣ 100 💯 bug 🐛 snake 🐍 crab 🦀 whale 🐳 octocat 🐙 penguin 🐧 globe_with_meridians 🌐 earth_asia 🌏 cn 🇨🇳'
  ).split(' ').reduce((a, x, i, all) => (i % 2 ? a : [...a, [x, all[i + 1]]]), []));

  md.core.ruler.after('inline', 'emoji', (state) => {
    for (const block of state.tokens) {
      if (block.type !== 'inline' || !block.content.includes(':')) continue;
      for (const t of block.children) {
        if (t.type === 'text' && t.content.includes(':')) {
          t.content = t.content.replace(/:([a-z0-9_+-]+):/g, (all, name) => EMOJI[name] || all);
        }
      }
    }
  });

  // ───────────────────────────── Headings, code, tables ─────────────────────────────

  const plain = (inline) => (inline.children || []).map((t) =>
    t.type === 'text' || t.type === 'code_inline' ? t.content
      : t.type === 'math_inline' ? t.content
      : t.type === 'wikilink' ? (t.meta.label || t.meta.target)
      : t.type === 'softbreak' ? ' ' : '').join('').trim();

  const slugify = (s) => s.toLowerCase().trim().replace(/[^\p{L}\p{N}\s_-]/gu, '').replace(/\s/g, '-');

  md.core.ruler.push('heading_ids', (state) => {
    if (state.env.nested) return;
    const used = (state.env.slugs ||= new Map());
    const toc = (state.env.headings ||= []);
    state.tokens.forEach((t, i) => {
      if (t.type !== 'heading_open') return;
      const inline = state.tokens[i + 1];
      let text = plain(inline);
      const custom = /\s*\{#([\w-]+)\}\s*$/.exec(text);
      let slug;
      if (custom) {
        slug = custom[1];
        text = text.replace(custom[0], '');
        const last = inline.children[inline.children.length - 1];
        if (last && last.type === 'text') last.content = last.content.replace(custom[0], '');
      } else slug = slugify(text) || 'section';
      const n = used.get(slug) || 0;
      used.set(slug, n + 1);
      if (n) slug += '-' + n;
      t.attrSet('id', slug);
      toc.push({ level: +t.tag[1], text, id: slug, nested: t.level > 0 });
    });
  });

  // ```ts title="a.ts" · ```ts:src/a.ts · ```12:40:src/a.ts (agent citations)
  function parseInfo(info) {
    info = (info || '').trim();
    // {mermaid}, {.python .numberLines}, {r, echo=FALSE}
    const braced = /^\{(?:[^}]*?\s)??\.([\w+#-]+)|^\{([\w+#-]+)(?=[\s,}])/.exec(info);
    let title = '', lang = braced ? braced[1] || braced[2] : info.split(/[\s{]/)[0] || '';
    const named = /(?:title|file(?:name)?)\s*=\s*(?:"([^"]+)"|'([^']+)'|(\S+))/.exec(info);
    if (named) title = named[1] || named[2] || named[3];
    const cite = /^(\d+):(\d+):(.+)$/.exec(info);
    if (cite) {
      title = `${cite[3]} · ${cite[1]}–${cite[2]}`;
      lang = (/\.(\w+)$/.exec(cite[3]) || [])[1] || '';
    } else if (/^[\w+#-]+:.+/.test(lang)) {
      title = title || info.slice(info.indexOf(':') + 1);
      lang = lang.split(':')[0];
    } else if (/[\/.]/.test(lang) && /\.\w+$/.test(lang)) {
      title = title || lang;
      lang = /\.(\w+)$/.exec(lang)[1];
    }
    return { lang: lang.replace(/^\{?\.?/, '').replace(/\}$/, '').toLowerCase(), title };
  }

  // ───────────────────────────── Charts ─────────────────────────────

  const CHART_LANG = new Set(['mmd', 'mermaidjs', 'flowchart', 'graph', 'flow', 'diagram']);
  const CHART_START = String.raw`^\s*(?:---\n[\s\S]*?\n---\s*\n\s*)?(?:%%.*\n\s*)*`;
  const CHART_HEAD = new RegExp(CHART_START + String.raw`(?:(?:flowchart|graph)(?:-elk)?\s+(?:TB|TD|BT|RL|LR)|sequenceDiagram|classDiagram|stateDiagram|erDiagram|gantt|mindmap|journey|gitGraph|timeline)\b`);
  const FLOW_HEAD = new RegExp(CHART_START + String.raw`(?:flowchart|graph)\b`);
  /** Mermaid goes by several names; the vaguer ones have to look like it. */
  const isChart = (lang, content) => lang === 'mermaid' || (CHART_LANG.has(lang) && CHART_HEAD.test(content));

  const SHAPES = ['((( )))', '(( ))', '([ ])', '[[ ]]', '[( )]', '{{ }}', '[/ /]', '[/ \\]', '[\\ \\]', '[\\ /]', '[ ]', '( )', '{ }', '> ]'].map((x) => x.split(' '));
  const quoted = (text) => {
    const t = text.trim();
    return /^"[^"]*"$/.test(t) ? t : `"${t.replace(/^"([\s\S]*)"$/, '$1').replace(/"/g, '#quot;')}"`;
  };
  /**
   * Agents often leave out the quotes a flowchart needs around brackets and quotation marks, or call a node `end`.
   * Returns the text with those put right, for a second try at a chart that could not be read; null for other charts.
   */
  function mendFlowchart(src) {
    if (!FLOW_HEAD.test(src)) return null;
    let begun = false;
    return src.split('\n').map((line) => {
      if (!begun) { begun = /^\s*(?:flowchart|graph)\b/.test(line); return line; }
      if (/^\s*(?:%%|classDef\s|linkStyle\s|click\s|direction\s|end\s*;?\s*$|$)/.test(line)) return line;
      if (/^\s*(?:style|class)\s/.test(line)) return line.replace(/\bend\b/g, 'end_');
      const group = /^(\s*subgraph\s+)(.+?)\s*$/.exec(line);
      if (group) {
        const named = /^([^\s[\]"()]+)\s*\[(.+)\]$/.exec(group[2]);
        if (named) return `${group[1]}${named[1]}[${quoted(named[2])}]`;
        return /^[\p{L}\p{N}_ -]+$/u.test(group[2]) ? line : group[1] + quoted(group[2]);
      }
      let out = '', rest = line;
      const take = (n, text = rest.slice(0, n)) => { out += text; rest = rest.slice(n); };
      while (rest) {
        let m = /^"[^"]*"|^@\{[^}]*\}|^[<ox]?(?:--+[->ox]|==+[=>ox]|-\.+-[>ox]?)/.exec(rest);
        if (m) { take(m[0].length); continue; }
        if ((m = /^\|([^|]*)\|/.exec(rest))) { take(m[0].length, `|${quoted(m[1])}|`); continue; }
        // A -- words --> B
        if ((m = /^(--|==|-\.)\s+(\S.*?)\s*(--+[->ox]|==+[=>ox]|\.+-[>ox]?)(?=\s|$)/.exec(rest))) { take(m[0].length, `${m[1]} ${quoted(m[2])} ${m[3]}`); continue; }
        if (!(m = /^[\p{L}\p{N}_]+(?:-[\p{L}\p{N}_]+)*/u.exec(rest))) { take(1); continue; }
        const id = m[0], safe = id === 'end' ? 'end_' : id, after = rest.slice(id.length);
        let end = -1, shape;
        for (shape of SHAPES) {
          if (!after.startsWith(shape[0])) continue;
          // The label ends at the first closing bracket that is followed by something other than more text.
          for (end = after.indexOf(shape[1], shape[0].length); end >= 0; end = after.indexOf(shape[1], end + 1)) {
            if (/^\s*(?:$|;|&|:::|@\{|[<ox]?(?:--|==|-\.))/.test(after.slice(end + shape[1].length))) break;
          }
          if (end >= 0) break;
        }
        if (end >= 0) take(id.length + end + shape[1].length, safe + shape[0] + quoted(after.slice(shape[0].length, end)) + shape[1]);
        else take(id.length, id === 'end' && !after.startsWith('@{') ? 'end_["end"]' : safe);
      }
      return out;
    }).join('\n');
  }

  function codeBlock(content, info) {
    const { lang, title } = parseInfo(info);
    content = content.replace(/\n$/, '');
    if (lang === 'math' || lang === 'latex-math' || lang === 'katex') return `<div class="math-block">${mathSpan(content, true)}</div>\n`;
    if (isChart(lang, content)) return `<figure class="chart" data-src="${escapeHtml(content)}"><pre><code>${escapeHtml(content)}</code></pre></figure>\n`;
    const label = title || lang;
    return `<figure class="code${title ? ' titled' : ''}" data-lang="${escapeHtml(lang)}">` +
      `<figcaption><span>${escapeHtml(label)}</span><button class="copy" type="button" aria-label="拷贝代码"></button></figcaption>` +
      `<pre tabindex="-1"><code>${escapeHtml(content)}\n</code></pre></figure>\n`;
  }
  md.renderer.rules.fence = (t, i) => codeBlock(t[i].content, t[i].info);
  md.renderer.rules.code_block = (t, i) => codeBlock(t[i].content, '');

  md.renderer.rules.code_inline = (t, i) => {
    const c = t[i].content;
    const color = /^#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i.test(c) || /^(?:rgb|hsl|oklch)a?\([\d\s.,%\/a-z-]+\)$/i.test(c);
    return `<code>${color ? `<i class="swatch" style="--c:${escapeHtml(c)}"></i>` : ''}${escapeHtml(c)}</code>`;
  };

  md.renderer.rules.table_open = () => '<div class="table"><table>\n';
  md.renderer.rules.table_close = () => '</table></div>\n';

  // ───────────────────────────── Front matter ─────────────────────────────

  function unquote(v) {
    v = v.trim();
    const q = /^(["'])([\s\S]*)\1$/.exec(v);
    return q ? q[2] : v.replace(/\s+#\s.*$/, '');
  }

  /** Enough YAML to show a property card: scalars, inline lists, block lists, block text. */
  function parseFrontMatter(yaml) {
    const props = [];
    const lines = yaml.split('\n');
    for (let i = 0; i < lines.length; i++) {
      const m = /^([^\s:#][^:]*?)\s*:(?:\s+(.*)|\s*)$/.exec(lines[i]);
      if (!m) continue;
      const key = unquote(m[1]);
      let value = (m[2] || '').trim();
      const block = [];
      while (i + 1 < lines.length && (/^\s+\S/.test(lines[i + 1]) || /^-\s/.test(lines[i + 1]) || (block.length && !lines[i + 1].trim()))) block.push(lines[++i]);
      if (/^[|>][+-]?$/.test(value) || (value && block.length)) {
        const head = /^[|>]/.test(value) ? '' : unquote(value) + ' ';
        props.push({ key, value: (head + block.map((l) => l.trim()).join(value[0] === '|' ? '\n' : ' ')).trim() });
      } else if (block.length && block.every((l) => !l.trim() || /^\s*-\s+/.test(l))) {
        props.push({ key, list: block.filter((l) => l.trim()).map((l) => unquote(l.replace(/^\s*-\s+/, ''))) });
      } else if (block.length) {
        props.push({ key, value: block.map((l) => l.trim()).join('\n'), raw: true });
      } else if (/^\[.*\]$/.test(value)) {
        props.push({ key, list: value.slice(1, -1).split(',').map(unquote).filter(Boolean) });
      } else if (value) {
        props.push({ key, value: unquote(value) });
      }
    }
    return props;
  }

  // ───────────────────────────── Blocks ─────────────────────────────

  // Raw HTML may open a tag in one block and close it several blocks later
  // (`<details>` around Markdown). Such runs have to stay in one piece.
  const PAIRED = new Set(('details div table section center figure blockquote ul ol li p span a picture sub sup h1 h2 h3 h4 h5 h6 ' +
    'tbody thead tr td th article main header footer aside nav dl kbd b i em strong summary').split(' '));
  function htmlBalance(html) {
    let depth = 0;
    const clean = html.replace(/<!--[\s\S]*?-->/g, '');
    for (const m of clean.matchAll(/<(\/?)([a-zA-Z][\w-]*)(?:"[^"]*"|'[^']*'|[^>"'])*?(\/?)>/g)) {
      if (!PAIRED.has(m[2].toLowerCase()) || m[3]) continue;
      depth += m[1] ? -1 : 1;
    }
    return depth;
  }

  function parse(source, { breaks = false } = {}) {
    md.set({ breaks });
    let src = source.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n');
    let props = [], offset = 0;
    const fm = /^---[ \t]*\n([\s\S]*?)\n(?:---|\.\.\.)[ \t]*(?:\n|$)/.exec(src);
    if (fm && (/^[^\s:#][^:\n]*:(\s|$)/m.test(fm[1]) || !fm[1].trim())) {
      props = parseFrontMatter(fm[1]);
      offset = fm[0].split('\n').length - 1;
      src = src.slice(fm[0].length);
    }

    const env = {};
    const tokens = md.parse(src, env);
    const blocks = [];
    let start = 0, balance = 0;
    const flush = (end) => {
      if (end <= start) return;
      const slice = tokens.slice(start, end);
      const at = slice.find((t) => t.map);
      const html = md.renderer.render(slice, md.options, env);
      if (html.trim()) blocks.push({ html, line: at ? at.map[0] + offset + 1 : 0 });
      start = end;
    };
    for (let i = 0; i < tokens.length; i++) {
      const t = tokens[i];
      if (t.type === 'html_block') balance = Math.max(0, balance + htmlBalance(t.content));
      else if (t.type === 'inline' && balance > 0) {
        for (const c of t.children) if (c.type === 'html_inline') balance = Math.max(0, balance + htmlBalance(c.content));
      }
      if (t.level === 0 && t.nesting <= 0 && balance === 0) flush(i + 1);
    }
    flush(tokens.length);
    const notes = renderFootnotes(env);
    if (notes) blocks.push({ html: notes, line: 0 });
    return { blocks, props, headings: env.headings || [] };
  }

  window.FolioMarkdown = { parse, isCJK, slugify, escapeHtml, mendFlowchart };
})();
