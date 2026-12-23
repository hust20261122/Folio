import AppKit
import WebKit
import FolioCore
import FolioReader

/// Checks of the page itself, in a real web view off the screen. The main question: a long document, which arrives
/// in pieces and is kept in sections, has to look and behave exactly like the same document set in one go.
enum PageChecks {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        MainActor.assumeIsolated {
            let reader = WebReader()
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 920, height: 1000), styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = reader.webView
            // Off the screen a page is slowed down to one timer a second; not here.
            let awake = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if let f = class_getMethodImplementation(object_getClass(reader.webView), awake), reader.webView.responds(to: awake) {
                unsafeBitCast(f, to: (@convention(c) (AnyObject, Selector, Bool) -> Void).self)(reader.webView, awake, false)
            }
            window.orderBack(nil)
            Task { @MainActor in
                var failed = 0, count = 0
                let only = args.count > 1 ? args[1] : nil
                func script(_ name: String, _ js: String) async {
                    do {
                        let all = try await reader.webView.callAsyncJavaScript(PageChecks.tools + js + "\nreturn JSON.stringify(out);", arguments: [:], in: nil, contentWorld: .page) as? String ?? "[]"
                        for r in try JSONSerialization.jsonObject(with: Data(all.utf8)) as? [[Any]] ?? [] {
                            count += 1
                            if r[0] as? Bool != true { failed += 1; print("✗ \(name): \(r[1])  \(r[2])") }
                        }
                    } catch { count += 1; failed += 1; print("✗ \(name): \(error)") }
                }
                for (i, t) in Theme.all.enumerated() where only == nil || only == "layout" || only == "charts" || i == 0 {
                    reader.setStyle(theme: t, type: Typography(), outline: true)
                    // The first call waits until the page is there.
                    while (try? await reader.webView.evaluateJavaScript("!!window.folio && document.documentElement.dataset.theme == '\(t.id)'") as? Bool) != true { try? await Task.sleep(for: .milliseconds(20)) }
                    window.setContentSize(NSSize(width: i % 2 == 0 ? 920 : 1440, height: 1000))
                    if i == 0, only == nil || only == "charts" { await script("first charts", chartTools + firstCharts) }
                    if only == nil || only == "layout" { await script(t.name, layout) }
                    if only == nil || only == "charts" { await script(t.name, chartTools + chartColours) }
                }
                for (name, js) in [("places", places), ("find", finding), ("update", updates), ("speed", speed), ("charts", chartTools + charts)] where only == nil || only == name { await script(name, js) }
                print(failed == 0 ? "✓ \(count) page checks passed" : "\(failed) of \(count) page checks failed")
                exit(failed == 0 ? 0 : 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 50) { fail("timed out") }
        app.run()
    }

    private static let tools = #"""
    const out = [], ok = (c, what, detail = '') => out.push([!!c, what, String(detail)]);
    const doc = document.getElementById('doc'), sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const P = (source, more = {}) => ({ path: '/t/' + Math.random() + '.md', dir: '/t', title: 't', source, byline: {}, breaks: false, version: 0, ...more });
    const blocks = () => [...doc.children].flatMap((n) => n.matches('.part') ? [...n.children] : [n]);
    const boxes = () => blocks().map((n) => { const r = n.getBoundingClientRect(); return [n.tagName, Math.round((r.top + scrollY) * 4) / 4, Math.round(r.height * 4) / 4].join(' '); });
    const differ = (a, b) => { const i = a.findIndex((x, k) => x !== b[k]); return a.length !== b.length ? `${a.length} / ${b.length} blocks` : i < 0 ? '' : `#${i}: ${a[i]} / ${b[i]}`; };
    async function flat(p) { const l = folio.limits.long; folio.limits.long = Infinity; try { return await folio.load(p); } finally { folio.limits.long = l; } }
    // Every kind of neighbour, in an order that is mixed but always the same.
    let seed = 11; const pick = (n) => (seed = (seed * 48271) % 2147483647) % n;
    const kinds = [
      (i) => `## 第 ${i} 节`, (i) => `### 小节 ${i}`, (i) => `## 连着的标题 ${i}\n\n### 下一级 ${i}`, (i) => `---\n\n## 线后 ${i}`,
      (i) => `一段中文 **加粗** 与 \`code\` ${i}，with some English words so that it runs over more than one line of the page, 再加一点中文。`, (i) => `短句 ${i}。`, (i) => `- 一 ${i}\n- 二\n  - 三`, (i) => `1. 甲 ${i}\n2. 乙`,
      (i) => `> 引用 ${i}`, (i) => `> [!NOTE]\n> 提示 ${i}`, (i) => '```bash\nls ' + i + '\n```\n\n```bash\ncd ' + i + '\n```', (i) => '```swift\nlet a = ' + i + '\nlet b = "x"\nprint(a, b)\n```',
      (i) => '```\n┌────┐\n│ 图 ' + (i % 10) + '│\n└────┘\n```', (i) => `| 列 | 数 |\n|---|---|\n| ${i} | 12% |\n| b | 3% |`, (i) => `$$\nx_{${i}} = \\frac{1}{2}\n$$`, (i) => `行内 $a^2+${i}$ 公式。`, (i) => `<details><summary>折叠 ${i}</summary>\n\n里面\n\n</details>`,
    ];
    const long = (n, title = '# 标题\n\n这是一段作为导语的开头，长度刚好够用来当导语。') => { seed = 11; const s = [title]; for (let i = 0; i < n; i++) s.push(kinds[pick(kinds.length)](i)); return s.join('\n\n'); };
    """#

    private static let layout = #"""
    for (const [name, source] of [['with a lead', long(520)], ['with properties', '---\nauthor: a\nstatus: 草稿\n---\n\n' + long(430)], ['without a title', long(430, '## 开头就是二级标题\n\n正文。')]]) {
      await flat(P(source)); const one = boxes();
      await folio.load(P(source)); const two = boxes();
      ok(doc.querySelectorAll('.part').length > 4, name + ': kept in sections', doc.children.length);
      ok(!differ(one, two), name + ': same layout as in one piece', differ(one, two));
    }
    """#

    private static let places = #"""
    const source = long(900) + '\n\n## 最后一节 终点\n\n' + '结尾的段落。\n\n'.repeat(60);
    const id = (await folio.load(P(source)), [...doc.querySelectorAll('h2')].at(-1).id), top = (n) => Math.round(n.getBoundingClientRect().top);
    await folio.load(P(source, { hash: id }));
    ok(Math.abs(top(document.getElementById(id)) - 28) < 3, 'opens at a heading far down', top(document.getElementById(id)));
    await folio.load(P(source, { scroll: { i: 700, dy: -12 } }));
    ok(Math.abs(top(blocks()[700]) + 12) < 2, 'comes back to where one was', top(blocks()[700]));
    const line = source.slice(0, source.indexOf('## 最后一节')).split('\n').length;
    await folio.load(P(source, { line }));
    ok(Math.abs(top(document.getElementById(id)) - 28) < 3, 'opens at a line', top(document.getElementById(id)));

    const early = folio.load(P(source));
    while (!doc.childElementCount || document.getElementById(id)) await sleep(0);
    ok(folio.jump(id) === false, 'the heading is not there yet');
    await early; await sleep(900);
    ok(Math.abs(top(document.getElementById(id)) - 28) < 40, 'a jump asked for too early is made up for', top(document.getElementById(id)));
    const on = document.querySelectorAll('#outline .scroll a.on');
    ok(on.length === 1 && on[0].getAttribute('href') === '#' + id, 'the outline follows', on.length + ' ' + on[0]?.textContent);

    scrollTo(0, document.documentElement.scrollHeight / 2); await sleep(400);
    const seen = [...doc.querySelectorAll('figure.code[data-lang="swift"]')].filter((f) => { const r = f.getBoundingClientRect(); return r.bottom > 0 && r.top < innerHeight; });
    ok(seen.every((f) => f.querySelector('.hljs-keyword')), 'code in view is coloured', seen.length);
    const before = boxes(); for (let y = 0; y < document.documentElement.scrollHeight; y += 900) { scrollTo(0, y); await sleep(8); }
    await sleep(200); ok(!differ(before, boxes()), 'nothing moves while scrolling', differ(before, boxes()));
    """#

    private static let finding = #"""
    const source = long(900) + '\n\n藏在最后的 **绝无** 仅有。';
    await flat(P(source)); const want = folio.find('中文').total;
    await folio.load(P(source)); const got = folio.find('中文').total;
    ok(want > 20 && want === got, 'as many hits in sections', want + ' / ' + got);
    await folio.load(P(source, { query: '绝无仅有' }));
    ok(folio.find('绝无仅有').total === 0, 'the space counts');
    await folio.load(P(source, { query: '最后的' }));
    const r = blocks().at(-1).getBoundingClientRect();
    ok(r.top >= 0 && r.bottom <= innerHeight, 'a hit at the very end is shown', Math.round(r.top));
    const loading = folio.load(P(source)); while (!doc.childElementCount) await sleep(0);
    folio.find('中文'); await loading;
    ok(folio.findStep(0).total === want, 'a search begun too early is completed', folio.findStep(0).total);
    folio.clearFind();
    """#

    private static let updates = #"""
    const source = long(700), p = P(source), changed = source.replace('## 第', '新插入的一段。\n\n又一段。\n\n## 第') + '\n\n追加的一段。\n\n## 追加的标题\n\n```bash\nls\n```';
    for (const [name, set] of [['in one piece', flat], ['in sections', folio.load]]) {
      await set(p);
      scrollTo(0, blocks()[400].getBoundingClientRect().top + scrollY - 100); await sleep(50);
      const held = blocks()[400], y = held.getBoundingClientRect().top;
      await folio.update({ ...p, source: changed }); await sleep(250);
      ok(held.isConnected && Math.abs(held.getBoundingClientRect().top - y) < 2, name + ': the text stays where it is being read', held.getBoundingClientRect().top - y);
    }
    const patched = boxes(), texts = blocks().map((n) => n.textContent).join('|');
    await flat(P(changed)); ok(!differ(patched, boxes()), 'patched equals set anew', differ(patched, boxes()));
    ok(texts === blocks().map((n) => n.textContent).join('|'), 'same text');

    // Blocks moved about, dropped and repeated, against the same text set anew.
    const part = long(460).split('\n\n'), mixed = [...part.slice(0, 40), ...part.slice(80, 120), ...part.slice(40, 70), '新的一段。', ...part.slice(120), ...part.slice(5, 9)].join('\n\n');
    const q = P(part.join('\n\n')); await folio.load(q); await folio.update({ ...q, source: mixed }); const shuffled = boxes();
    await flat(P(mixed)); ok(!differ(shuffled, boxes()), 'moved blocks end up in order', differ(shuffled, boxes()));

    const first = folio.load(p), a = folio.update({ ...p, source: source + '\n\n甲' }), b = folio.update({ ...p, source: source + '\n\n甲\n\n乙' });
    await Promise.all([first, a, b]);
    ok(blocks().at(-1).textContent === '乙' && blocks().at(-2).textContent === '甲', 'a change during loading waits for its turn', blocks().at(-1).textContent);

    await folio.load(p); scrollTo(0, blocks()[300].getBoundingClientRect().top + scrollY);
    await folio.update({ ...p, source: long(900, '# 全部重写\n\n完全不同的开头，也够长，可以当作导语来用。').replace(/ (\d+)/g, ' 9$1') });
    ok(/全部重写/.test(doc.textContent) && scrollY > 1000, 'rewritten as a whole, the place is kept', scrollY);

    const other = P('# 另一篇\n\n正文。'), slow = folio.load(P(source)); while (!doc.childElementCount) await sleep(0);
    await folio.load(other); await slow; await sleep(60);
    ok(blocks().length === 2, 'another document replaces one that is still loading', blocks().length);

    await folio.load(P('# 图\n\n<img src="没有.png">\n\n之后。')); await sleep(300);
    ok(doc.querySelector('.broken'), 'a missing picture says so');
    scrollTo(0, 0); await folio.update({ ...P(''), path: 'x' }); ok(!doc.textContent.trim(), 'an empty document');
    """#

    private static let speed = #"""
    const code = (n) => '# 很多代码\n\n' + Array.from({ length: n }, (_, i) => `## 第 ${i} 节\n\n说明文字 ${i}。\n\n- 列表\n\n\`\`\`bash\nls -la ${i}\n\`\`\``).join('\n\n');
    await folio.load(P(code(20)));
    const time = async (n) => { const t = performance.now(); await folio.load(P(code(n))); void doc.offsetHeight; return performance.now() - t; };
    await time(200); const small = await time(90), large = await time(900);
    ok(large < Math.max(small * 30, 900), 'ten times the code takes about ten times as long', `${Math.round(small)} → ${Math.round(large)} ms`);
    """#

    private static let chartTools = #"""
    const chart = (text) => '```mermaid\n' + text + '\n```';
    const figs = () => [...doc.querySelectorAll('figure.chart')];
    async function drawn(texts) {
      await folio.load(P('# 图\n\n' + texts.map(chart).join('\n\n')));
      for (const f of figs()) { f.scrollIntoView(); for (let i = 0; i < 100 && !f.matches('.ready, .failed'); i++) await sleep(20); }
      return figs();
    }
    """#

    /// Has to come first: Mermaid used to go over the whole page by itself, once, as soon as it was loaded.
    private static let firstCharts = #"""
    // Charts further down are left alone until one gets near them.
    await folio.load(P('# 图\n\n' + Array.from({ length: 24 }, (_, i) => chart(`flowchart TD\n  A[${i}] --> B{判断} --> C[结束]`) + '\n\n一段。').join('\n\n')));
    await sleep(600);
    ok(figs().some((f) => f.matches('.ready')) && figs().every((f) => f.matches('.ready') || f.textContent.includes('flowchart TD')) && !/Syntax error/.test(doc.textContent), 'charts that are not drawn yet show their text', figs().map((f) => f.className).join());
    """#

    private static let charts = #"""
    let [f] = await drawn(['flowchart LR\n  A[直] --> B(圆) --> C([两头圆])']);
    const radius = [...f.querySelectorAll('.node rect')].map((r) => parseFloat(getComputedStyle(r).rx)), tall = f.querySelectorAll('.node rect')[2]?.height.baseVal.value;
    ok(radius[0] < radius[1] && Math.abs(radius[2] - tall / 2) < 1, 'corners tell the shapes apart', radius.join() + ' of ' + tall);

    const words = (x) => [...x.querySelectorAll('.node, .edgeLabel, .cluster-label')].map((n) => n.textContent.replace(/\s+/g, '')).join('|');
    const loose = [
      ['A[读取(a.json)] --> B', '读取(a.json)'], ['A[点 "好" 按钮] --> B', '点"好"按钮'], ['A -->|失败(重试)| B', '失败(重试)'], ['A -- 是 (ok) --> B[/api/x]', '/api/x'],
      ['start --> end', 'end'], ['A[arr[0]] --> B(f(x, y)) & C([全部(完)])', 'f(x,y)'], ['subgraph 服务(核心)\n  A --> B\n  end', '服务(核心)'], ['A{x == "ok"?} -.-> B[(库 (主))]', '库(主)'],
    ];
    const got = await drawn(loose.map((x) => 'flowchart TD\n  ' + x[0]));
    loose.forEach(([text, want], i) => ok(got[i].matches('.ready') && words(got[i]).includes(want), 'missing quotes: ' + text.split('\n')[0], words(got[i]) || got[i].textContent.slice(0, 80)));

    [f] = await drawn(['flowchart TD\n  A --> --> B\n  C ]] D']);
    ok(f.matches('.failed') && f.querySelector('figcaption')?.textContent.includes('第 2 行') && f.querySelector('pre')?.textContent.includes('C ]] D'), 'a chart beyond help shows its text and says why', f.textContent.slice(0, 120));

    [f] = await drawn(['flowchart LR\n  ' + Array.from({ length: 16 }, (_, i) => `N${i}[步骤 ${i}]`).join(' --> ')]);
    const box = f.querySelector('.mmd'), svg = box.querySelector('svg'), scale = svg.getBoundingClientRect().width / svg.viewBox.baseVal.width;
    await sleep(50);
    ok(scale > .7 && box.scrollWidth > box.clientWidth && box.matches('.more') && document.documentElement.scrollWidth <= innerWidth, 'a wide chart stays readable and scrolls', scale);
    box.scrollLeft = 1e5; await sleep(60);
    ok(!box.matches('.more'), 'nothing fades at its end');

    [f] = await drawn(['flowchart TD\n  X[起点甲] --> A & B\n  subgraph g [一个组的名字]\n    A --> B\n  end']);
    const name = f.querySelector('.cluster-label'), path = f.querySelector('.edgePaths');
    ok(name && path.compareDocumentPosition(name) & Node.DOCUMENT_POSITION_FOLLOWING, 'the name of a group lies above the lines');
    """#

    private static let chartColours = #"""
    const pen = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true });
    const light = (colour) => { pen.clearRect(0, 0, 1, 1); pen.fillStyle = colour; pen.fillRect(0, 0, 1, 1); const [r, g, b] = [...pen.getImageData(0, 0, 1, 1).data].map((v) => (v /= 255) <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4); return .2126 * r + .7152 * g + .0722 * b; };
    const contrast = (a, b) => { const [x, y] = [light(a), light(b)].sort((p, q) => q - p); return (x + .05) / (y + .05); };
    const all = await drawn([
      'flowchart LR\n  A[甲] --> B{乙}', '%%{init: {"theme":"dark"}}%%\nflowchart LR\n  A[甲] --> B{乙}', '%%{init: {"theme":"base","themeVariables":{"primaryColor":"#111","primaryTextColor":"#222"}}}%%\nflowchart LR\n  A[甲] --> B{乙}',
      '---\nconfig:\n  theme: forest\n---\nflowchart LR\n  A[甲] --> B{乙}', 'flowchart LR\n  A[甲] --> B{乙}\n  style A fill:#fffde7\n  classDef dark fill:#263238\n  class B dark',
    ]);
    all.forEach((f, i) => {
      const worst = Math.min(...[...f.querySelectorAll('.node')].map((n) => contrast(getComputedStyle(n.querySelector('text')).fill, getComputedStyle(n.querySelector('rect, polygon')).fill)));
      ok(f.matches('.ready') && worst >= 4.5, 'words in chart ' + i + ' can be read', worst);
    });
    """#
}
