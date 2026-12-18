// Markdown 正文的交互样稿，剪贴板和修改均只在本页有效。
(() => {
  const doc = $('article'), root = $('#editMenu'), sub = $('#editSub'), shade = $('#editShade');
  const styleKeys = ['bold','italic','strike','code','link'];
  const paragraphs = ['text','h1','h2','h3','list'];
  const inserts = ['table','fence','quote','html'];
  const edits = ['cut','copy','paste','all'];
  const cellKeys = ['above','below','left','right','dropRow','dropColumn'];
  const names = {
    bold:'加粗',italic:'斜体',strike:'删除线',code:'行内代码',link:'链接',
    cut:'剪切',copy:'复制',paste:'粘贴',all:'全选',paragraph:'段落',insert:'插入',
    text:'正文',h1:'一级标题',h2:'二级标题',h3:'三级标题',list:'无序列表',
    table:'表格',fence:'代码块',quote:'引用块',html:'引用 HTML',
    above:'在上方插入行',below:'在下方插入行',left:'在左侧插入列',right:'在右侧插入列',
    dropRow:'删除当前行',dropColumn:'删除当前列',language:'代码语言',preview:'运行预览'
  };
  const shortcuts = {cut:'X',copy:'C',paste:'V',all:'A',bold:'B',italic:'I',link:'K'};
  const tags = {bold:'strong',italic:'em',strike:'s',code:'code',link:'a'};
  Object.assign(paths,{
    above:'M3 11h18v9H3zM12 2v6M9 5h6M9 11v9',
    below:'M3 4h18v9H3zM12 16v6m-3-3h6M9 4v9',
    left:'M11 3h9v18h-9zM2 12h6M5 9v6M11 9h9',
    columnRight:'M4 3h9v18H4zM16 12h6m-3-3v6M4 9h9'
  });
  let target, range, articleBlock, cell, codeBlock;
  let clipboard = '选座说明';
  const selected = () => range && !range.collapsed && !!range.toString();
  const element = node => node.nodeType === 1 ? node : node.parentElement;
  const activeTag = name => element(range.startContainer)?.closest(tags[name]);
  const glyph = name => {
    if (/^h[123]$/.test(name)) return '<span class="glyph">' + name.toUpperCase() + '</span>';
    if (['above','below','left','right'].includes(name)) return icon(name==='right'?'columnRight':name);
    const alias = {dropRow:'remove',dropColumn:'remove',language:'code'};
    return '<i class="mi mi-' + (alias[name] || name) + '" aria-hidden="true"></i>';
  };
  const divider = () => {
    const rule = document.createElement('div');
    rule.className = 'rule';
    return rule;
  };
  function close() {
    root.hidden = sub.hidden = shade.hidden = true;
    CSS.highlights?.delete('editor-selection');
    all('.handleMark').forEach(mark => mark.remove());
    cell?.classList.remove('hit-cell');
    root.style.transform = '';
  }
  function showSelection() {
    if (cell) return;
    if (!selected()) {
      const rc = range.getBoundingClientRect();
      if (!rc.height) return;
      const caret = document.createElement('i');
      caret.className = 'handleMark caret';
      caret.style.cssText = 'left:'+rc.left+'px;top:'+rc.top+'px;height:'+rc.height+'px';
      document.body.append(caret);
      return;
    }
    if (CSS.highlights) CSS.highlights.set('editor-selection',new Highlight(range));
    if (!android) return;
    const rects = [...range.getClientRects()];
    if (!rects.length) return;
    for (const start of [true,false]) {
      const rect = start ? rects[0] : rects.at(-1);
      const mark = document.createElement('i');
      mark.className = 'handleMark' + (start?' start':'');
      mark.style.cssText = 'left:' + (start?rect.left:rect.right) + 'px;top:' + rect.top + 'px;height:' + rect.height + 'px';
      document.body.append(mark);
    }
  }
  function select(node, offset, length) {
    const r = document.createRange();
    r.selectNodeContents(node);
    if (offset !== undefined) {
      r.setStart(node,offset);
      r.setEnd(node,offset + length);
    }
    return r;
  }
  function restore(r) {
    getSelection().removeAllRanges();
    getSelection().addRange(r);
  }
  function caretAt(el,x,y) {
    const selection = getSelection();
    if (selection.rangeCount && !selection.isCollapsed) {
      const r = selection.getRangeAt(0);
      if (el.contains(r.commonAncestorContainer) &&
          [...r.getClientRects()].some(rc => x>=rc.left-2 && x<=rc.right+2 && y>=rc.top-2 && y<=rc.bottom+2)) return r.cloneRange();
    }
    const r = document.caretRangeFromPoint(x,y);
    if (!r || !el.contains(r.startContainer)) {
      const fallback = select(el);
      fallback.collapse(false);
      return fallback;
    }
    if (android && r.startContainer.nodeType === 3) {
      const parts = new Intl.Segmenter('zh-CN',{granularity:'word'}).segment(r.startContainer.data);
      const word = parts.containing(r.startOffset);
      if (word?.isWordLike) return select(r.startContainer,word.index,word.segment.length);
    }
    return r;
  }
  function command(name) {
    const item = button('',() => run(name));
    item.dataset.cmd = name;
    const label = names[name];
    item.setAttribute('aria-label',label);
    item.innerHTML = glyph(name) + '<span class="caption">' + label + '</span>';
    if (!android && (styleKeys.includes(name) || shortcuts[name])) {
      item.title = label + (shortcuts[name] ? '  Ctrl+' + shortcuts[name] : '');
    }
    if (styleKeys.includes(name)) item.setAttribute('aria-pressed',!!activeTag(name));
    if (paragraphs.includes(name)) {
      const current = (articleBlock.dataset.heading || 'text') === name;
      item.setAttribute('aria-pressed',current);
      if (current && !android) item.insertAdjacentHTML('beforeend','<i class="trailing">'+glyph('check')+'</i>');
    }
    if (name.startsWith('drop')) item.className = 'danger';
    item.disabled = ((name==='cut'||name==='copy'||styleKeys.includes(name)) && !selected()) ||
      (name==='paste' && !clipboard);
    return item;
  }
  function buttons(className,keys) {
    const group = document.createElement('div');
    group.className = className;
    group.append(...keys.map(command));
    return group;
  }
  function grip() {
    const handle = document.createElement('div');
    handle.className = 'grip';
    handle.onpointerdown = e => {
      handle.setPointerCapture(e.pointerId);
      const start = e.clientY;
      handle.onpointermove = ev => root.style.transform = 'translateY('+Math.max(0,ev.clientY-start)+'px)';
      handle.onpointerup = ev => {
        if (ev.clientY-start>48) close();
        root.style.transform = '';
        handle.onpointermove = null;
      };
      handle.onpointercancel = () => { root.style.transform = ''; handle.onpointermove = null; };
    };
    return handle;
  }
  function groupButton(name) {
    const item = button('',() => openSub(item));
    item.dataset.group = name;
    item.setAttribute('aria-expanded','false');
    item.innerHTML = glyph(name) + names[name] + '<i class="trailing">'+glyph('next')+'</i>';
    item.onpointerenter = e => { if (e.pointerType==='mouse') openSub(item); };
    return item;
  }
  const fit = (pos,limit,size) => Math.max(6,Math.min(pos,limit-size-6));
  function hideSub() {
    sub.hidden = true;
    root.removeAttribute('data-popup-side');
    for (const el of all('[data-group]',root)) el.setAttribute('aria-expanded','false');
  }
  function openSub(item) {
    const group = item.dataset.group;
    if (!sub.hidden && item.getAttribute('aria-expanded')==='true') return;
    hideSub();
    item.setAttribute('aria-expanded','true');
    sub.setAttribute('aria-label',names[group]);
    sub.replaceChildren();
    for (const key of group==='insert'?inserts:paragraphs) {
      if (key==='html' || key==='list') sub.append(divider());
      sub.append(command(key));
    }
    sub.hidden = false;
    sub.scrollTop = 0;
    const anchor = item.getBoundingClientRect();
    const panel = root.getBoundingClientRect();
    const left = panel.left - sub.offsetWidth - 2;
    const right = panel.right + 2;
    const fitsRight = right + sub.offsetWidth + 6 <= innerWidth;
    sub.style.maxHeight = '';
    if (fitsRight || left >= 6) {
      root.dataset.popupSide = fitsRight ? 'right' : 'left';
      sub.style.left = (fitsRight ? right : left)+'px';
      sub.style.top = fit(anchor.top-6,innerHeight,sub.offsetHeight)+'px';
    } else {
      // 在窄窗口中让两个菜单上下相接，保留返回主菜单的入口。
      const above = panel.top - 8, below = innerHeight - panel.bottom - 8;
      const upwards = below < sub.offsetHeight && above > below;
      root.dataset.popupSide = upwards ? 'up' : 'down';
      sub.style.maxHeight = Math.max(46,upwards ? above : below)+'px';
      sub.style.left = fit(panel.right-sub.offsetWidth,innerWidth,sub.offsetWidth)+'px';
      sub.style.top = (upwards ? panel.top-2-sub.offsetHeight : panel.bottom+2)+'px';
    }
  }
  function touchPanel() {
    const content = document.createElement('div');
    content.className = 'touchContent';
    const tools = document.createElement('div');
    const tabs = document.createElement('div');
    tabs.className = 'tabs';
    const formats = button('文字样式',() => switchTab(false));
    const paras = button('段落',() => switchTab(true));
    function switchTab(showParagraphs) {
      formats.setAttribute('aria-selected',!showParagraphs);
      paras.setAttribute('aria-selected',showParagraphs);
      tools.replaceChildren(tabs,buttons('toolgrid',showParagraphs ? paragraphs : styleKeys));
    }
    tabs.append(formats,paras);
    if (selected()) switchTab(false);
    else {
      tools.innerHTML = '<div class="sectionTitle">段落</div>';
      tools.append(buttons('toolgrid',paragraphs));
    }
    const add = document.createElement('div');
    add.innerHTML = '<div class="sectionTitle">插入</div>';
    add.append(buttons('insertGrid',inserts));
    content.append(tools,add);
    root.append(content);
  }
  function open(el,x,y,preset) {
    close();
    menu.hidden = true;
    cell = el.closest('td,th');
    codeBlock = el.closest('.demoCode');
    articleBlock = el.closest('article > *, .reference') || $('#intro');
    target = el.closest('[contenteditable]') || articleBlock;
    range = preset || caretAt(target,x,y);
    insertionAnchor = articleBlock === $('#intro') ? null : articleBlock;
    cell?.classList.add('hit-cell');
    root.replaceChildren();
    if (android) root.append(grip());
    if (cell) {
      if (android) root.insertAdjacentHTML('beforeend','<div class="sectionTitle">表格</div>');
      if (android) root.append(buttons('cellGrid',cellKeys));
      else {
        for (const key of cellKeys) {
          if (key === 'left' || key === 'dropRow') root.append(divider());
          root.append(command(key));
        }
      }
    } else {
      root.append(buttons('clipboard',edits),divider());
      if (!android && selected() && !codeBlock) root.append(buttons('toolgrid',styleKeys),divider());
      if (codeBlock) {
        root.append(command('language'));
        if (codeBlock.dataset.language === 'html') root.append(command('preview'));
      } else if (android) touchPanel();
      else root.append(groupButton('paragraph'),groupButton('insert'));
    }
    root.hidden = shade.hidden = false;
    root.scrollTop = 0;
    if (android) {
      const bottom = root.getBoundingClientRect().top - 26;
      const rc = cell?.getBoundingClientRect() || range.getBoundingClientRect();
      if (rc.bottom>bottom) scrollArea.scrollTop += rc.bottom-bottom;
    } else {
      root.style.left = fit(x+2,innerWidth,root.offsetWidth)+'px';
      root.style.top = fit(y+5,innerHeight,root.offsetHeight)+'px';
    }
    showSelection();
    if (!android) {
      for (const item of all('button[data-cmd]',root)) item.onpointerenter = hideSub;
    }
  }
  function table() {
    const grid = document.createElement('table');
    grid.innerHTML = '<thead><tr><th>第一列</th><th>第二列</th></tr></thead><tbody><tr><td></td><td></td></tr></tbody>';
    all('td,th',grid).forEach(c => c.contentEditable='plaintext-only');
    return grid;
  }
  function editTable(name) {
    const grid = cell.closest('table'), row = cell.parentElement, col = cell.cellIndex;
    if (name==='dropColumn') {
      for (const tr of grid.rows) tr.deleteCell(col);
      if (!row.cells.length) grid.remove();
    } else if (name==='dropRow') {
      if (row.rowIndex===0 && grid.rows.length>1) {
        const next = grid.rows[1];
        [...row.cells].forEach((c,i) => c.textContent=next.cells[i].textContent);
        next.remove();
      } else row.remove();
      if (!grid.rows.length) grid.remove();
    } else if (name==='above'||name==='below') {
      const extra = grid.tBodies[0].insertRow(Math.max(0,row.rowIndex-(name==='above'?1:0)));
      for (const c of row.cells) {
        const add = extra.insertCell();
        add.contentEditable = 'plaintext-only';
        if (name==='above' && row.rowIndex===0) { add.textContent = c.textContent; c.textContent = ''; }
      }
    } else {
      for (const tr of grid.rows) {
        const extra = document.createElement(tr.rowIndex ? 'td' : 'th');
        extra.contentEditable = 'plaintext-only';
        tr.cells[col][name==='left'?'before':'after'](extra);
      }
    }
    markDirty();
  }
  function insertText(text) {
    range.deleteContents();
    const added = document.createTextNode(text);
    range.insertNode(added);
    range.setStartAfter(added);range.collapse(true);
    restore(range);
    markDirty();
  }
  function format(name) {
    const old = activeTag(name);
    if (old) {
      old.replaceWith(...old.childNodes);
    } else {
      const wrap = document.createElement(tags[name]);
      if (name==='link') wrap.dataset.demoLink = '#rules';
      wrap.append(range.extractContents());
      range.insertNode(wrap);
      restore(select(wrap));
    }
    markDirty();
  }
  function run(name) {
    close();
    if (cell) { editTable(name); return; }
    if (name==='html') { choose(); return; }
    if (name==='all') { restore(select(doc)); return; }
    if (name==='cut' || name==='copy') {
      clipboard = range.toString();
      if (name==='cut') insertText('');
      else restore(range);
      tell(name==='copy'?'已复制到样稿剪贴板':'已剪切到样稿剪贴板');
      return;
    }
    if (name==='paste') { insertText(clipboard); return; }
    if (name==='link' && !activeTag(name)) {
      inspect('添加链接','<p>链接到本文的章节</p>',all('article h2').map(h=>button(h.textContent,()=>{
        info.close(); format(name);
        const a = element(getSelection().anchorNode).closest('a');
        a.dataset.demoLink = '#'+h.id;
        a.href = '#'+h.id;
      })));
      return;
    }
    if (styleKeys.includes(name)) { format(name); return; }
    if (paragraphs.includes(name)) {
      articleBlock.dataset.heading = name;
      articleBlock.classList.toggle('added-title',/^h/.test(name));
      markDirty();
      return;
    }
    if (name==='language') {
      inspect('代码语言','<p>选择代码块的语言</p>',['text','html','javascript'].map(lang=>button(lang,()=>{
        info.close(); codeBlock.dataset.language = lang; $('small',codeBlock).textContent = lang; markDirty();
      })));
      return;
    }
    if (name==='preview') {
      inspect('HTML 预览','<p>样稿只运行随附的本地示例。可使用「插入」选择 HTML 文件。</p>',[button('选择文件',()=>choose(),'primary')]);
      return;
    }
    const node = name==='table' ? table() : document.createElement(name==='quote'?'blockquote':'div');
    if (name==='quote') node.contentEditable = 'plaintext-only';
    if (name==='fence') {
      node.className = 'demoCode'; node.dataset.language = 'text';
      node.innerHTML = '<small>text</small><div contenteditable="plaintext-only"></div>';
    }
    articleBlock.after(node);
    (node.matches('[contenteditable]')?node:$('[contenteditable]',node)).focus({preventScroll:true});
    node.scrollIntoView({block:'nearest'});
    markDirty();
    tell('已插入'+names[name],()=>node.remove());
  }
  shade.onpointerdown = close;
  shade.oncontextmenu = e => e.preventDefault();
  for (const panel of [root,sub]) {
    panel.oncontextmenu = e => e.preventDefault();
    panel.onmousedown = e => e.preventDefault();
  }
  doc.oncontextmenu = event => {
    if (event.target.closest('.embed')) return;
    event.preventDefault();
    if (root.hidden) open(event.target,event.clientX,event.clientY);
  };
  if (android) {
    let hold, start;
    function cancelHold() { clearTimeout(hold); start = null; }
    doc.addEventListener('pointerdown',e => {
      if (e.target.closest('.embed')||e.button!==0) return;
      cancelHold();
      start = {x:e.clientX, y:e.clientY};
      hold = setTimeout(() => {
        start = null;
        if (root.hidden) open(e.target,e.clientX,e.clientY);
      },480);
    });
    document.addEventListener('pointermove',e => {
      if (start && Math.hypot(e.clientX-start.x,e.clientY-start.y)>8) cancelHold();
    });
    for (const name of ['pointerup','pointercancel']) document.addEventListener(name,cancelHold);
  }
  document.addEventListener('keydown',e=>{
    if (root.hidden) return;
    const panel = sub.contains(document.activeElement) && !sub.hidden ? sub : root;
    const keys = all('button:not(:disabled)',panel);
    const index = keys.indexOf(document.activeElement);
    if (e.key==='Escape') close();
    else if (e.key==='ArrowLeft' && !sub.hidden) {
      $('[aria-expanded=true]',root).focus();hideSub();
    } else if (e.key==='ArrowRight' && document.activeElement?.dataset.group) {
      openSub(document.activeElement); $('button',sub).focus();
    } else if (['ArrowDown','ArrowUp','Tab'].includes(e.key)) {
      const delta = e.key==='ArrowUp' || e.shiftKey ? -1 : 1;
      keys[index<0 ? (delta===1?0:keys.length-1) : (index+delta+keys.length)%keys.length].focus();
    } else if (e.key==='Enter' && index>=0) document.activeElement.click();
    else if (e.ctrlKey && Object.values(shortcuts).includes(e.key.toUpperCase())) {
      const name = Object.keys(shortcuts).find(n=>shortcuts[n]===e.key.toUpperCase());
      $('[data-cmd="'+name+'"]',root)?.click();
    } else { close();return; }
    e.preventDefault();e.stopImmediatePropagation();
  },true);
  window.addEventListener('resize',close);
  if (scenario==='menu') {
    $('#menuReview').hidden = preview.has('review');
    const intro = $('#intro'), text = intro.firstChild;
    const index = text.data.indexOf('座位图');
    const mode = preview.get('case');
    let el = intro, selectedRange = select(text,index,mode==='caret'?0:3);
    if (mode === 'table') {
      const grid = table();
      ['场次','票价','周六 19:30','38 元'].forEach((value,i)=>all('th,td',grid)[i].textContent=value);
      intro.after(grid);
      el = $('td',grid);selectedRange = select(el);
    }
    if (mode==='fence') {
      const node = document.createElement('div');
      node.className = 'demoCode';node.dataset.language = 'html';
      node.innerHTML = '<small>html</small><div contenteditable="plaintext-only">&lt;button&gt;确认选座&lt;/button&gt;</div>';
      intro.after(node);el = $('div',node);selectedRange = select(el);
    }
    const rect = selectedRange.getBoundingClientRect();
    open(el,rect.right-4,rect.bottom+2,selectedRange);
    if (!android && !mode) openSub($('[data-group=insert]',root));
  }
})();
