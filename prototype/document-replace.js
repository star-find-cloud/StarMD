// Shared by the two local HTML demos. Only editable text nodes are changed.
function mountReplacePanel({owner, open, changed, blocked, search}) {
  $('case').insertAdjacentHTML('afterend', `
    <button id="regex" aria-label="正则表达式" title="使用正则表达式"
      aria-pressed="false">.*</button>`);
  $('next').insertAdjacentHTML('afterend', `
    <button id="toggleReplace" aria-expanded="false" aria-controls="replaceLine"
      title="展开替换 (Ctrl + H)">替换${icon('down')}</button>`);
  $('find').insertAdjacentHTML('beforeend', `
    <span id="patternInfo" role="status" hidden></span>
    <div class="row" id="replaceLine" hidden>
      <div class="field row">
        <input id="replacement" placeholder="替换为" aria-label="替换为"
          autocomplete="off" spellcheck="false" enterkeyhint="next">
      </div>
      <button id="undoReplace" title="撤销替换 (Ctrl + Z)" aria-label="撤销替换">
        <svg class="icon" viewBox="0 0 24 24" aria-hidden="true">
          <path d="M9 5 4 10l5 5M4 10h10a6 6 0 0 1 0 12" transform="translate(0 -1)"/>
        </svg>
      </button>
      <button id="replaceOne">替换</button>
      <button id="replaceAll">全部替换</button>
    </div>
    <div id="regexPreview" hidden></div>`);

  const toggle = $('toggleReplace'), line = $('replaceLine'), field = $('replacement');
  const one = $('replaceOne'), all = $('replaceAll'), undo = $('undoReplace');
  const options = document.createElement('div');
  options.id = 'matchActions';
  const counter = $('count') || $('counter');
  counter.before(options);
  options.append(counter, $('prev'), $('next'), toggle);
  const regex = () => $('regex').getAttribute('aria-pressed') === 'true';
  const info = $('patternInfo');
  let worker, onScanned, deadline;
  function emptyLabel() {
    if (worker) return '匹配中';
    if (query.getAttribute('aria-invalid') === 'true') return '有误';
    return '无结果';
  }
  function feedback(text = '', invalid = false) {
    info.textContent = text;
    info.hidden = !text;
    query.setAttribute('aria-invalid', String(invalid));
    query.setAttribute('aria-describedby', 'patternInfo');
  }
  function cancel() {
    clearTimeout(deadline);
    worker?.terminate();
    worker = null;
    onScanned = null;
    feedback();
  }
  // Run potentially expensive user patterns away from the page. A new
  // query, document change or search exit cancels the previous scan.
  function runPattern({data}) {
    const re = new RegExp(data.term, data.flags);
    const hits = [];
    let empty = false;
    data.texts.forEach((text, i) => {
      for (const m of text.matchAll(re)) {
        if (!m[0].length) { empty = true; continue }
        hits.push({i, start:m.index, end:m.index + m[0].length, groups:[...m]});
      }
    });
    postMessage({hits, empty});
  }
  function scan(term, ready) {
    cancel();
    if (!term) return [];
    const flags = sensitive ? 'gu' : 'giu';
    try { new RegExp(term, flags) } catch (error) {
      feedback('正则表达式有误，请检查括号、转义符或重复次数。', true);
      return [];
    }
    const runs = textRuns();
    const url = URL.createObjectURL(new Blob(['onmessage = ' + runPattern.toString()], {type:'text/javascript'}));
    let task;
    try { task = worker = new Worker(url) }
    catch { feedback('当前环境无法运行正则查找，请切换为普通查找。'); return [] }
    finally { URL.revokeObjectURL(url) }
    task.onerror = () => {
      if (task !== worker) return;
      cancel();
      feedback('正则查找未完成，请调整表达式。');
      ready([]);
    };
    deadline = setTimeout(() => {
      if (task !== worker) return;
      cancel();
      feedback('匹配超时，请简化正则表达式。');
      ready([]);
    }, 2000);
    task.onmessage = ({data}) => {
      if (task !== worker) return;
      clearTimeout(deadline);
      worker = null;
      task.terminate();
      if (!searching || composing) return;
      const matches = data.hits.map(({i, start, end, groups}) => {
        const run = runs[i];
        const a = run.nodes.findLast(n => n.start <= start);
        const b = run.nodes.findLast(n => n.start < end);
        const range = new Range();
        range.setStart(a.node, start - a.start);
        range.setEnd(b.node, end - b.start);
        return {run, range, start, end, groups};
      });
      feedback(data.empty ? '已略过不包含文字的零宽匹配。' : '');
      ready(matches);
      onScanned?.();
      onScanned = null;
    };
    task.postMessage({term, flags, texts:runs.map(run => run.text)});
    return [];
  }
  function setRegex(enabled) {
    cancel();
    $('regex').setAttribute('aria-pressed', String(enabled));
    $('regex').title = enabled ? '关闭正则表达式' : '使用正则表达式';
    query.placeholder = enabled ? '正则表达式' : '在文档中查找';
    field.placeholder = enabled ? '替换为 · $1' : '替换为';
    field.title = enabled ? '$1、$2 引用捕获组，$& 为完整匹配，$$ 为美元符号' : '替换为';
  }
  $('regex').onclick = () => {
    setRegex(!regex());
    search();
    query.focus();
  };
  function replacement(hit) {
    if (!hit.groups) return field.value;
    return field.value.replace(/\$(\d{1,2}|&|\$)/g, (token, key) => {
      if (key === '$') return '$';
      if (key === '&') return hit.groups[0];
      return Number(key) < hit.groups.length ? hit.groups[Number(key)] ?? '' : token;
    });
  }
  const histories = new WeakMap();
  let inputPending = false, lastActionWasReplace = false;
  const history = () => {
    if (!histories.has(owner())) histories.set(owner(), []);
    return histories.get(owner());
  };
  // Keep the replacement undo behind any subsequent manual edit. If the
  // browser undoes that edit, the replacement becomes available again.
  function canUndo() {
    const record = history().at(-1);
    return !!record && record.after === doc.innerHTML;
  }
  function sync() {
    const deleting = field.value === '';
    const preview = $('regexPreview');
    preview.hidden = line.hidden || !regex() || !results.length || composing || inputPending;
    if (!preview.hidden) {
      const hit = results[current];
      const text = hit.groups[0] + ' → ' + (replacement(hit) || '（删除）');
      preview.textContent = text;
      preview.title = '当前项　' + text;
    }
    one.textContent = deleting ? '删除本处' : '替换';
    all.textContent = deleting ? '全部删除' : '全部替换';
    one.title = deleting ? '删除当前匹配项' : '替换当前项并定位下一处 (Enter)';
    all.title = '仅在当前文档' + (deleting ? '删除' : '替换') + '全部 ' + results.length + ' 处';
    const disabled = !results.length || composing || inputPending;
    one.disabled = disabled || results[current].range.toString() === replacement(results[current]);
    all.disabled = disabled || results.every(r => r.range.toString() === replacement(r));
    undo.disabled = !canUndo();
  }
  function expand(show) {
    line.hidden = !show;
    if (!show) $('regexPreview').hidden = true;
    toggle.setAttribute('aria-expanded', String(show));
    toggle.firstChild.data = show ? '收起' : '替换';
    toggle.title = show ? '收起替换' : '展开替换 (Ctrl + H)';
    toggle.setAttribute('aria-label', show ? '收起替换' : '展开替换');
    if (show) {
      sync();
      field.focus({preventScroll:true});
      field.select();
      if (results.length) reveal(results[current].range);
    }
  }
  function reset() {
    setRegex(false);
    expand(false);
    field.value = '';
    inputPending = false;
    lastActionWasReplace = false;
    $('notice').hidden = true;
  }
  window.replacePanel = {sync, reset, regex, scan, emptyLabel, collapse: () => { cancel(); expand(false) }};

  // Preserve inline tags, cell boundaries and non-text attributes. Apply the
  // captured matches backwards so offsets never include newly inserted text.
  function write(match, value) {
    const {run, start, end} = match;
    let after;
    for (const part of run.nodes) {
      const from = Math.max(0, start - part.start);
      const to = Math.min(part.node.length, end - part.start);
      if (to <= from) continue;
      part.node.replaceData(from, to - from, after ? '' : value);
      if (!after) {
        after = new Range();
        after.setStart(part.node, from + value.length);
        after.collapse(true);
      }
    }
    return after;
  }
  function apply(batch) {
    if (line.hidden || composing || inputPending || blocked() || !results.length) return;
    const value = field.value;
    const targets = (batch ? results : [results[current]]).filter(r => r.range.toString() !== replacement(r));
    if (!targets.length) return;
    const record = {html:doc.innerHTML, index:current, term:query.value, top:scrollBox.scrollTop};
    let after;
    for (const hit of targets.reverse()) after = write(hit, replacement(hit));
    record.after = doc.innerHTML;
    history().push(record);
    lastActionWasReplace = true;
    changed();
    function advance() {
      if (batch || !results.length) return;
      const next = results.findIndex(r => r.range.compareBoundaryPoints(Range.START_TO_START, after) >= 0);
      jump(next < 0 ? 0 : next);
    }
    if (worker) onScanned = advance; else advance();
    sync();
    notice((value ? '已替换 ' : '已删除 ') + targets.length + ' 处');
    const action = document.createElement('button');
    action.textContent = '撤销';
    action.onclick = undoLast;
    $('notice').append(action);
  }
  function undoLast() {
    if (!canUndo() || composing || inputPending || blocked()) return;
    const record = history().pop();
    doc.innerHTML = record.html;
    lastActionWasReplace = true;
    changed();
    function restore() {
      if (searching && results.length && record.term === query.value) {
        jump(Math.min(record.index, results.length - 1));
      }
      scrollBox.scrollTop = record.top;
    }
    if (worker) onScanned = restore; else restore();
    sync();
    notice('已撤销替换');
  }
  document.addEventListener('input', e => {
    lastActionWasReplace = false;
    if (e.target === doc) {
      $('notice').hidden = true;
      undo.disabled = !canUndo();
    }
  }, true);
  toggle.onclick = () => {
    expand(line.hidden);
    if (line.hidden) query.focus();
  };
  one.onclick = () => apply(false);
  all.onclick = () => apply(true);
  undo.onclick = undoLast;
  field.oninput = sync;
  field.addEventListener('compositionstart', () => { inputPending = true; sync() });
  field.addEventListener('compositionend', () => { inputPending = false; sync() });
  document.addEventListener('keydown', e => {
    if (composing || inputPending || e.isComposing || document.querySelector('dialog[open]')) return;
    const ctrl = e.ctrlKey || e.metaKey, key = e.key.toLowerCase();
    if (ctrl && key === 'h' && !app.classList.contains('legacy')) {
      e.preventDefault();
      if (!searching || blocked()) open();
      expand(true);
    } else if (ctrl && key === 'z' && !e.shiftKey && !blocked() && canUndo() &&
               (!(e.target instanceof HTMLInputElement) || (e.target === field && lastActionWasReplace))) {
      e.preventDefault();
      undoLast();
    } else if (key === 'enter' && e.target === field && field.value && !one.disabled) {
      e.preventDefault();
      apply(false);
    }
  });
  if (location.hash === '#replace' || location.hash === '#phone-replace') {
    open();
    field.value = '航标';
    expand(true);
    if ($('exitFind')) field.setSelectionRange(field.value.length,field.value.length);
  } else if (location.hash === '#regex' || location.hash === '#phone-regex') {
    setRegex(true);
    query.value = '(\\d+) km';
    field.value = '$1 公里';
    open();
    expand(true);
    if ($('exitFind')) field.setSelectionRange(field.value.length,field.value.length);
  }
}
