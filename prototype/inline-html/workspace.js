'use strict';
const $ = (selector, node = document) => node.querySelector(selector);
const all = (selector, node = document) => [...node.querySelectorAll(selector)];
const paths = {
  landscape:'M4 5h16q2 0 2 2v10q0 2-2 2H4q-2 0-2-2V7q0-2 2-2zM18 10v4',
  back:'M20 12H4m7-7-7 7 7 7',
  up:'M12 20V4M5 11l7-7 7 7',
  file:'M5 3q0-1 1-1h7l6 6v13q0 1-1 1H6q-1 0-1-1zM13 2v6h6M9 12h6m-6 4h5',
  git:'M8.5 5a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0M20.5 6a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0M8.5 19a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0M6 8v8M18 9q0 5-6 5t-6 3',
  ai:'M10 4l2.7 6.3L19 13l-6.3 2.7L10 22l-2.7-6.3L1 13l6.3-2.7zM19 2v6m-3-3h6',
  user:'M16 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0M4 21a8 7 0 1 1 16 0Z',
  search:'M17.5 10.5a7 7 0 1 1-14 0 7 7 0 1 1 14 0M16 16l5 5',
  moon:'M20 14A8.5 8.5 0 0 1 10 3 9 9 0 1 0 20 14Z',
  sun:'M16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1 1m12 12 1 1M5 19l1-1M18 6l1-1',
  plus:'M12 4v16M4 12h16', close:'M6 6l12 12M18 6 6 18',right:'M9 6l6 6-6 6',
  list:'M4 6h.5M4 12h.5M4 18h.5M9 6h11M9 12h11M9 18h11',
  folder:'M2 6q0-2 2-2h5l3 3h8q2 0 2 2v9q0 2-2 2H4q-2 0-2-2zM2 10h20',
  code:'M7 7l-5 5 5 5M17 7l5 5-5 5M14 4l-4 16',
  braces:'M8 3C3 3 9 12 3 12c6 0 0 9 5 9M16 3c5 0-1 9 5 9-6 0 0 9-5 9',
  shield:'M12 2l8 3v6q0 7-8 11-8-4-8-11V5zM8.5 12l2.5 2.5 4.5-5',
  reload:'M20 10a8 8 0 1 0-.8 6M20 4v6h-6',
  expand:'M4 9V4h5m6 0h5v5M4 15v5h5m6 0h5v-5',
  restore:'M9 4v5H4m11-5v5h5M9 20v-5H4m11 5v-5h5',
  more:'M5 12h.1M12 12h.1M19 12h.1', check:'M4 12l5 5L20 6',
  panel:'M2 6q0-2 2-2h16q2 0 2 2v12q0 2-2 2H4q-2 0-2-2ZM9 4v16',
  edit:'M15 5l4 4M4 20l4-1L21 6l-4-4L4 15z', remove:'M4 7h16m-11 0V4h6v3m-9 0 1 14h10l1-14m-8 4v6m4-6v6',
  link:'M10 13a5 5 0 0 0 7 .2l4-4a5 5 0 0 0-7-7L12 4M14 11a5 5 0 0 0-7-.2l-4 4a5 5 0 0 0 7 7l2-2',
  swap:'M3 8h17l-5-5M21 16H4l5 5',warn:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 7v6m0 3v.5'
};
function icon(name) {
  return '<svg aria-hidden="true" class="icon" viewBox="0 0 24 24"><path d="' + paths[name] + '" stroke-width="' + (name === 'more' ? 3.5 : 1.8) + '"/></svg>';
}
function icons(node) {
  for (const el of all('[data-icon]', node)) {
    el.insertAdjacentHTML('afterbegin', icon(el.dataset.icon));
    if (el.title) el.setAttribute('aria-label', el.title);
  }
}
icons(document);
function button(text, click, extra = '') {
  const el = document.createElement('button');
  el.textContent = text;
  el.className = extra;
  el.onclick = click;
  return el;
}
const files = $('#files'), outline = $('#outline'), scrollArea = $('#scroll');
const picker = $('#picker'), info = $('#info'), menu = $('#menu');
const seatPage = '原型/选座.html', scriptFile = '原型/scripts/seats.js';
const pageFiles = new Map(all('#tree [data-file$=".html"]').map(el => [el.dataset.file,el.dataset]));
const pages = [...pageFiles.keys()];
const documentPath = $('#docFile').dataset.document;
const parentDir = path => path.split('/').slice(0,-1).join('/');
const leaf = path => path.split('/').pop() || $('#tree summary').textContent;
const scenario = location.hash.slice(1);
function markup(path) {
  const from = documentPath.split('/').slice(0,-1);
  const to = path.split('/');
  let shared = 0;
  while (shared < from.length && from[shared] === to[shared]) shared++;
  return '![[' + '../'.repeat(from.length - shared) + to.slice(shared).join('/') + ']]';
}
const preview = new URLSearchParams(location.search);
const android = preview.has('android') || preview.has('touch') ||
  (!preview.has('windows') && /Android/i.test(navigator.userAgent));
if (android) document.documentElement.dataset.preview = 'touch';
const docNodes = () => all('article h1,article h2,article p[contenteditable],article li');
const fragment = $('#priceDemo').innerHTML.trim();
$('#inline').append($('#priceDemo').content.cloneNode(true));
function showSource(container, key) {
  const content=document.createDocumentFragment();
  workspaceSources[key].forEach((line,index)=>{
    if(index)content.append('\n');
    for(const token of line){
      if(typeof token==='string'){content.append(token);continue}
      const span=document.createElement('span');
      span.className=token[0];
      span.textContent=token[1];
      content.append(span);
    }
  });
  container.classList.add('syntax');
  container.replaceChildren(content);
}
showSource($('#fenceCode'),'fence');
$('#fenceCode').prepend('```html\n');
$('#fenceCode').append('\n```');
$('#source').onclick = e => {
  $('#inline').hidden = !$('#inline').hidden;
  $('#fenceCode').hidden = !$('#inline').hidden;
  e.currentTarget.innerHTML = icon('braces') + ($('#inline').hidden ? '返回预览' : '查看源码');
};
function sidePane(pane) {
  const open = pane.hidden;
  if (open && (android || innerWidth < 1200)) (pane === files ? outline : files).hidden = true;
  pane.hidden = !open;
  $('#shade').hidden = (!android && innerWidth >= 860) || !open;
}
function layout() {
  files.hidden = android || innerWidth < 860;
  outline.hidden = android || innerWidth < 1200;
  $('#shade').hidden = true;
}
layout();
for (const min of [860, 1200]) matchMedia('(min-width:' + min + 'px)').onchange = layout;
$('#shade').onclick = layout;
$('#docFile').onclick = () => {
  if (android || innerWidth < 860) layout();
  scrollArea.scrollTop = 0;
};
if (scenario === 'desktop') {
  $('#flow').textContent = '影院现场售票';
  $('#intro').textContent = '选择场次和票数，核对订单后确认出票。';
  $('#rules').textContent = '出票规则';
  const rules = all('article li');
  rules[0].innerHTML = '每张票 <b>38 元</b>，每笔订单最多购买 <b>4 张票</b>。';
  rules[1].textContent = '更换场次时保留票数，总价随购票数量变化。';
  rules[2].textContent = '确认后锁定订单，点「返回修改」可重新选择。';
}
for (const h of all('article h1,article h2')) {
  $('#toc').append(button(h.textContent, () => {
    if (android || innerWidth < 860) layout();
    h.scrollIntoView({block:'start'});
  }));
}
function progress() {
  const max = scrollArea.scrollHeight - scrollArea.clientHeight;
  const ratio = max > 0 ? Math.round(scrollArea.scrollTop / max * 100) : 100;
  $('#percent').textContent = ratio + '%';
  $('#bar').style.width = ratio + '%';
  const active = all('article h1,article h2').findLastIndex(h => h.getBoundingClientRect().top <= scrollArea.getBoundingClientRect().top + 70);
  all('#toc button').forEach((b,i) => b.classList.toggle('current', i === Math.max(active,0)));
}
scrollArea.onscroll = progress;
new ResizeObserver(progress).observe($('article'));
$('#query').oninput = e => {
  const q = e.target.value.toLowerCase();
  for (const b of all('#tree button')) b.hidden = !(b.dataset.file || b.dataset.document).toLowerCase().includes(q);
  for (const d of all('#tree details')) {
    d.hidden = !$('button:not([hidden])',d);
    if (q) d.open = true;
  }
  $('#tree p').hidden = !!$('#tree button:not([hidden])');
};
$('#find').onclick = () => { $('#findbar').hidden = false; $('#word').focus(); };
$('#findbar button').onclick = () => { $('#findbar').hidden = true; getSelection().removeAllRanges(); };
$('#word').oninput = e => {
  const q = e.target.value.trim();
  const results = q ? docNodes().filter(n => n.textContent.includes(q)) : [];
  $('#hits').textContent = q ? results.length + ' 处' : '';
  getSelection().removeAllRanges();
  if (results.length) {
    results[0].scrollIntoView({block:'center'});
    const range = document.createRange();
    range.selectNodeContents(results[0]);
    getSelection().addRange(range);
  }
};
function markDirty(changed = true) {
  $('#saved').hidden = $('#dirty').hidden = !changed;
}
let timer;
function tell(message, undo) {
  const notice = $('#notice');
  clearTimeout(timer);
  notice.textContent = message;
  if (undo) notice.append(button('撤销', () => { undo(); notice.hidden = true; }));
  notice.hidden = false;
  timer = setTimeout(() => notice.hidden = true, 6000);
}
$('article').oninput = () => markDirty();
// 用页面内的副本演示正式编辑器底栏，不读取或写入磁盘。
function snapshotText() {
  const copy = $('article').cloneNode(true);
  for (const node of all('.reference',copy)) node.replaceWith(markup(node.dataset.path));
  $('#fence',copy)?.replaceWith(fragment);
  return [...copy.childNodes].map(node=>node.textContent.trim()).filter(Boolean).join('\n\n');
}
let savedText;
window.addEventListener('DOMContentLoaded',()=>{ savedText = snapshotText(); });
$('#save').onclick = () => {
  savedText = snapshotText();
  markDirty(false);
  tell('演示内容仅保留在本页，刷新后还原');
};
$('#compareDocument').onclick = () => {
  const current = snapshotText();
  inspect('对照磁盘版本',current === savedText ? '<p>正文与样稿上次保存的内容一致。</p>' :
    '<label>样稿上次保存的正文</label><pre></pre><label>当前正文</label><pre></pre>',[button('关闭',()=>info.close())]);
  all('#detail pre').forEach((node,i)=>node.textContent = i ? current : savedText);
};
function theme() {
  const root = document.documentElement;
  root.dataset.theme = root.dataset.theme === 'dark' ? 'light' : 'dark';
  $('#rail [data-action=theme]').innerHTML = icon(root.dataset.theme === 'dark' ? 'sun' : 'moon');
}
function openDialog(dialog) {
  if ($('dialog[open]')) $('dialog[open]').close();
  menu.hidden = true;
  dialog.showModal();
}
$('#options').onclick = () => openDialog($('#demo'));
$('#compare').hidden = preview.has('compare');
$('#compare').onclick = () => { location.href = 'platforms.html'; };
$('#menuReview').onclick = () => { location.href = 'menus.html'; };
for (const el of all('[data-action]')) {
  el.onclick = {
    close:() => el.closest('dialog').close(),theme,files:() => sidePane(files),
    outline:() => sidePane(outline),insert:() => choose()
  }[el.dataset.action];
}
for (const el of all('[data-state]')) el.onclick = () => {
  location.hash = el.dataset.state;
  location.reload();
};
function inspect(title, body, buttons) {
  $('#info h2').textContent = title;
  $('#detail').innerHTML = body;
  $('.actions', info).replaceChildren(...buttons);
  openDialog(info);
}
function inspectFile(path, block) {
  const script = path === scriptFile;
  const issue = block?.dataset.issue || (path === seatPage ? scenario : '');
  const actions = [button('关闭', () => info.close())];
  let text;
  if (script) {
    text = '<p>脚本源码只读。查看文件不会单独运行脚本。</p><pre class="fileSource" aria-label="脚本源码" tabindex="0"></pre><p>引用它的页面</p>';
  } else {
    text = '<p>此页面只能使用项目内的原型资源，不能访问外部网站。</p>';
    if (issue === 'blocked') text += '<label>外部脚本 · 已拦截</label><pre>seats.js</pre><p>将脚本放到项目内，再把脚本地址改成相对路径。</p>';
    else if (issue === 'script') text += '<label>缺少脚本</label><pre>原型/scripts/seats.js</pre>';
    else if (path === seatPage) text += '<label>本地脚本</label><pre class="declaration"></pre>';
    else text += '<label>此页面未引用独立脚本</label>';
    if (!['blocked','script','missing'].includes(issue)) {
      text += '<details class="readSource"><summary>查看 HTML 源码</summary><pre class="fileSource" aria-label="HTML 源码" tabindex="0"></pre></details>';
    }
    if (block) actions.push(button('编辑引用', () => editReference(block), 'primary'));
    else actions.push(button('插入正文', () => { info.close(); insert(path); }, 'primary'));
  }
  inspect(path, text, actions);
  if($('#detail .declaration'))showSource($('#detail .declaration'),'script');
  if($('#detail .fileSource'))showSource($('#detail .fileSource'),path);
  if (script || (path === seatPage && issue !== 'script' && issue !== 'blocked')) {
    const row = button('', () => inspectFile(script ? seatPage : scriptFile,block), 'fileRow');
    row.innerHTML = icon(script ? 'code' : 'braces') + '<span>' + (script ? seatPage : scriptFile) + '</span>' + icon('right');
    $('#detail').append(row);
  }
}
for (const file of all('[data-file]')) {
  file.onclick = () => { if(android || innerWidth < 860) layout(); inspectFile(file.dataset.file); };
  file.draggable = pages.includes(file.dataset.file);
  file.ondragstart = e => e.dataTransfer.setData('application/x-starmd-example', file.dataset.file);
}
let insertionAnchor = null;
function anchorFor(target) {
  const node = target.closest('article > p, article > h1, article > h2, article > ul, article > section, .reference');
  return node === $('#intro') ? null : node;
}
$('article').addEventListener('focusin', e => {
  if (e.target.isContentEditable) insertionAnchor = anchorFor(e.target);
});
// 样稿只识别单独占一行的演示引用。其他内容按原文保留。
$('article').addEventListener('keydown', e => {
  if (!e.target.isContentEditable || e.key !== 'Enter' || e.isComposing) return;
  const lines = e.target.innerText.trimEnd().split('\n');
  const path = pages.find(p => markup(p) === lines.at(-1).trim());
  if (!path) return;
  e.preventDefault();
  lines.pop();
  e.target.innerText = lines.join('\n');
  insertionAnchor = anchorFor(e.target);
  insert(path);
});
const dragType = 'application/x-starmd-example';
$('article').ondragover = e => { if (e.dataTransfer.types.includes(dragType)) e.preventDefault(); };
$('article').ondrop = e => {
  e.preventDefault();
  const path = e.dataTransfer.getData(dragType);
  if (pages.includes(path)) { insertionAnchor = anchorFor(e.target); insert(path); }
};
function choose(replacing = null) {
  const filter = $('#filter');
  const choices = $('#choices'), crumbs = $('#crumbs'), folders = $('#folders');
  const dirs = all('#tree [data-folder]').map(el => el.dataset.folder);
  const original = replacing?.dataset.path;
  let dir = original && dirs.includes(parentDir(original)) ? parentDir(original) : '';
  let choice = pages.includes(original) ? original : null;
  filter.value = '';
  $('#pickerTitle').textContent = replacing ? '更换 HTML 引用' : '引用 HTML';
  $('.destination b').textContent = documentPath;
  $('#apply').textContent = replacing ? '替换引用' : '插入';

  function enter(path) {
    dir = path;
    filter.value = '';
    choice = null;
    render();
  }
  function directoryButton(path) {
    const item = button(leaf(path), () => enter(path));
    item.dataset.dir = path;
    item.insertAdjacentHTML('afterbegin',icon('folder'));
    return item;
  }
  function select(path) {
    choice = path;
    for (const file of all('[data-page]',choices)) {
      const selected = file.dataset.page === path;
      file.setAttribute('aria-pressed', selected);
      $('.end',file).hidden = !selected;
    }
    $('#previewLine code').textContent = path ? markup(path) : '请选择 HTML 文件';
    $('#apply').disabled = !path || (path === original && !replacing?.dataset.issue);
  }
  function showPath(query) {
    crumbs.replaceChildren();
    $('#upDir').disabled = !dir && !query;
    $('#upDir').onclick = () => enter(query ? dir : parentDir(dir));
    for (const item of folders.children) {
      if (!query && dir === item.dataset.dir) item.setAttribute('aria-current','location');
      else item.removeAttribute('aria-current');
    }
    const trail = [''];
    if (dir && !query) {
      for (const part of dir.split('/')) trail.push([trail.at(-1),part].filter(Boolean).join('/'));
    }
    for (const path of trail) {
      const crumb = button(leaf(path), () => enter(path));
      crumb.dataset.dir = path;
      crumbs.append(crumb);
      if (query || path !== dir) crumbs.insertAdjacentHTML('beforeend',icon('right'));
      else crumb.setAttribute('aria-current','location');
    }
    if (query) crumbs.append('全项目搜索');
  }
  function render() {
    const query = filter.value.trim().toLowerCase();
    showPath(query);
    choices.replaceChildren();
    choices.scrollTop = 0;
    if (!query) {
      for (const sub of dirs.filter(path => path && parentDir(path) === dir)) {
        const item = directoryButton(sub);
        const badge = document.createElement('small');
        badge.className = 'end';
        const count = pages.filter(p => p.startsWith(sub + '/')).length;
        badge.textContent = sub === parentDir(documentPath) ? '当前文档所在目录' :
          count ? count + ' 个 HTML 文件' : '无 HTML 文件';
        item.append(badge);
        item.insertAdjacentHTML('beforeend',icon('right'));
        choices.append(item);
      }
    }
    const matches = pages.filter(path => query ? path.toLowerCase().includes(query) : parentDir(path) === dir);
    for (const path of matches) {
      const file = button('', () => select(path));
      file.dataset.page = path;
      file.innerHTML = icon('code') + '<span><b></b><small></small></span><i class="end">' + icon('check') + '</i>';
      $('b',file).textContent = leaf(path);
      const layoutHint = pageFiles.get(path).width ? (android ? 'PC 页面 · 横向显示' : 'PC 页面') : '自适应';
      $('small',file).textContent = query ? path : layoutHint + (path === seatPage ? ' · 引用 scripts/seats.js' : '');
      choices.append(file);
    }
    if (!choices.childElementCount) {
      const empty = document.createElement('p');
      empty.textContent = query ? '项目中没有匹配的 HTML 文件' : '此目录没有 HTML 文件';
      choices.append(empty,button(query ? '清除搜索' : '返回上一级', () => enter(query ? dir : parentDir(dir))));
    }
    select(choice);
  }
  folders.replaceChildren();
  for (const path of dirs) {
    const item = directoryButton(path);
    item.style.paddingLeft = (10 + (path ? path.split('/').length * 18 : 0)) + 'px';
    folders.append(item);
  }
  filter.oninput = () => { choice = null; render(); };
  $('#apply').onclick = () => {
    picker.close();
    if (replacing) replace(replacing,choice);
    else insert(choice);
  };
  render();
  openDialog(picker);
  if (innerWidth >= 860) filter.focus();
}
function editReference(block) {
  inspect('编辑引用', '<p>以 ' + documentPath + ' 所在的目录为起点。</p><label for="refText">Markdown 引用</label><input id="refText" spellcheck="false"><p class="error" role="alert"></p>', [
    button('选择文件', () => choose(block)),
    button('应用', () => {
      const value = $('#refText').value.trim();
      const path = pages.find(p => markup(p) === value);
      if (!path) {
        $('#detail .error').textContent = '请选择示例项目内的 HTML 文件，外部网址不可用。';
        return;
      }
      info.close();
      replace(block,path);
    },'primary')
  ]);
  $('#refText').value = markup(block.dataset.path);
  $('#refText').focus();
}
function insert(path) {
  const block = embed(path);
  if (insertionAnchor?.isConnected) insertionAnchor.after(block);
  else $('#examples').prepend(block);
  insertionAnchor = block;
  block.scrollIntoView({block:'nearest'});
  markDirty();
  tell('已插入 ' + path, () => { block.remove(); markDirty(); });
}
function replace(block,path) {
  if (block.dataset.path === path && !block.dataset.issue) return;
  const newBlock = embed(path);
  block.replaceWith(newBlock);
  markDirty();
  tell('已更换引用', () => { newBlock.replaceWith(block); markDirty(); });
}
function remove(block) {
  const marker = document.createComment('原型位置');
  block.replaceWith(marker);
  markDirty();
  tell('已移除引用，保留原文件', () => { marker.replaceWith(block); markDirty(); });
}
function showMenu(x,y,items) {
  menu.replaceChildren();
  for (const [symbol,label,action] of items) {
    const item = button(label, () => { menu.hidden = true; action(); });
    item.insertAdjacentHTML('afterbegin', icon(symbol));
    menu.append(item);
  }
  menu.hidden = false;
  menu.style.left = Math.max(6, Math.min(innerWidth-menu.offsetWidth-8,x)) + 'px';
  menu.style.top = Math.max(6, Math.min(innerHeight-menu.offsetHeight-8,y)) + 'px';
  $('button',menu).focus({preventScroll:true});
}
document.addEventListener('pointerdown',e => { if (!menu.contains(e.target)) menu.hidden = true; });
scrollArea.addEventListener('scroll', () => { menu.hidden = true; });
function setExpandLabel(block) {
  const expanded = block.classList.contains('zoom');
  const landscape = block.classList.contains('landscape');
  const control = $('.expand',block);
  control.title = expanded ? '返回文档' : landscape ? '横屏查看' : '放大查看';
  control.setAttribute('aria-label',control.title);
  control.innerHTML = landscape
    ? icon(expanded ? 'back' : 'landscape') + (expanded ? '<span>返回文档</span>' : '<span>横屏</span>')
    : icon(expanded ? 'restore' : 'expand');
}
function zoom(block) {
  if (!block.classList.contains('zoom')) block.dataset.scroll = scrollArea.scrollTop;
  const expanded = block.classList.toggle('zoom');
  setExpandLabel(block);
  if (block.classList.contains('landscape') && preview.has('compare') && parent !== window) {
    parent.postMessage(expanded ? 'landscape' : 'portrait','*');
  }
  $('.path',block).disabled = expanded && block.classList.contains('landscape');
  $('.expand',block).focus({preventScroll:true});
  if (!expanded) scrollArea.scrollTop = Number(block.dataset.scroll);
}
// 固定宽度样例的最小画布来自样稿清单。只调整宿主视口，保留同一个页面实例。
const fitLandscape = new ResizeObserver(entries => {
  for (const {target,contentRect:{width,height}} of entries) {
    if (!width || !height) continue;
    const frame = $('iframe',target);
    const size = pageFiles.get(frame.title);
    const scale = Math.min(1, width / size.width, height / size.height);
    frame.style.width = Math.max(size.width, Math.round(width / scale)) + 'px';
    frame.style.height = Math.max(size.height, Math.round(height / scale)) + 'px';
    frame.style.transform = 'scale(' + scale + ')';
  }
});
const issues = {
  missing:['link','找不到引用的 HTML','原型/旧版选座.html 已移动或删除。文档中的引用仍然保留。','重新选择'],
  script:['warn','找不到本地脚本','选座.html 引用了 scripts/seats.js。请恢复脚本或在 HTML 中修正路径。','查看依赖'],
  blocked:['shield','已阻止外部资源','选座.html 尝试加载外部脚本。请改用项目内的本地版本。','查看依赖'],
  trust:['shield','此原型包含脚本','脚本来源尚未确认。请先核对选座.html 和 scripts/seats.js 的内容。','查看依赖']
};
function embed(path, issue) {
  if (path === seatPage && ['blocked','trust','script'].includes(scenario)) issue = scenario;
  const block = $('#prototype').content.firstElementChild.cloneNode(true);
  const view = $('.view',block);
  block.dataset.path = path;
  icons(block);
  $('.path b',block).textContent = path;
  $('.path',block).onclick = () => editReference(block);
  const deps = $('.deps',block);
  deps.hidden = path !== seatPage;
  deps.textContent = '1 个脚本';
  deps.onclick = () => inspectFile(path,block);
  const reload = $('.reload',block);
  const expand = $('.expand',block);
  expand.onclick = () => zoom(block);
  $('.more',block).onclick = e => {
    const rect = e.currentTarget.getBoundingClientRect();
    const actions = [['edit','编辑引用',() => editReference(block)],['swap','更换引用',() => choose(block)]];
    if (pages.includes(path)) actions.push(['braces','查看依赖',() => inspectFile(path,block)]);
    actions.push(['reload','重新加载',() => reload.click()],['remove','移除引用',() => { if (block.classList.contains('zoom')) zoom(block); remove(block); }]);
    showMenu(rect.right-192,rect.bottom+4,actions);
  };
  if (issue) {
    block.dataset.issue = issue;
    expand.hidden = true;
    const [symbol,title,text,label] = issues[issue];
    const note = document.createElement('div');
    note.className = 'issue';
    note.innerHTML = icon(symbol) + '<strong>' + title + '</strong><p>' + text + '</p>';
    note.append(button(label, () => issue === 'missing' ? choose(block) : inspectFile(path,block), 'primary'));
    view.append(note);
    reload.onclick = () => tell('当前为异常演示，点击右上角更多可切换场景');
  } else {
    // Only bundled examples may load. No user text is used as a URL.
    const frame = document.createElement('iframe');
    frame.title = path;
    // file: 下需保留原始来源才能装入同目录脚本。这里只演示随附的固定样例。
    frame.setAttribute('sandbox','allow-scripts allow-same-origin');
    frame.src = path;
    view.append(frame);
    const size = pageFiles.get(path);
    if (android && size.width) {
      block.classList.add('landscape');
      view.style.setProperty('--page-ratio',size.width + ' / ' + size.height);
      setExpandLabel(block);
      fitLandscape.observe(view);
    }
    reload.onclick = () => { frame.src = path; };
  }
  return block;
}
document.addEventListener('keydown',e => {
  if ($('dialog[open]')) return;
  if (e.key === 'Escape') {
    if (!menu.hidden) menu.hidden = true;
    else if ($('.zoom')) zoom($('.zoom'));
    else if (!$('#shade').hidden) layout();
    else if (!$('#findbar').hidden) $('#findbar button').click();
  }
  if (!e.ctrlKey && !e.metaKey) return;
  switch (e.key.toLowerCase()) {
    case 'p': e.preventDefault(); if (files.hidden) sidePane(files); $('#query').focus(); break;
    case 's': e.preventDefault(); $('#save').click(); break;
    case 'f': e.preventDefault(); $('#find').click(); break;
  }
});
if (scenario === 'script' || scenario === 'blocked') {
  $('[data-file="原型/scripts/seats.js"]').closest('details').remove();
}
if (scenario === 'insert') choose();
else if (scenario === 'menu') {
  if (preview.has('review')) {
    files.hidden = outline.hidden = true;
    $('#rail').hidden = true;
  }
}
else if (scenario === 'files') {
  if (files.hidden) sidePane(files);
} else {
  const issue = Object.hasOwn(issues, scenario) ? scenario : null;
  const path = scenario === 'desktop' ? '原型/售票台.html' : seatPage;
  const block = embed(issue === 'missing' ? '原型/旧版选座.html' : path, issue);
  $('#examples').append(block);
  if (scenario === 'reference') editReference(block);
  if (scenario === 'dark') theme();
}
progress();
