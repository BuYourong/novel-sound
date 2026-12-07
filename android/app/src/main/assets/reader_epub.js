(function () {
  'use strict';
  if (window.__fqEpub) return;
  let options = {}, page = 0, pages = 1, nodes = [], length = 0, busy = false;
  let generation = 0;
  let savedOffset = 0, style, original = new Map(), timer, viewportWidth = 1, viewportHeight = 1;
  function send(value) { try { FqReader.event(JSON.stringify(value)); } catch (_) {} }
  function indexText() {
    nodes = []; length = 0;
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        const parent = node.parentElement;
        if (!parent || parent.closest('script,style,noscript,nav') || !node.data.length) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    while (walker.nextNode()) { const node = walker.currentNode; nodes.push({ node, start: length }); length += node.data.length; }
  }
  function point(offset) {
    offset = Math.max(0, Math.min(length, offset));
    for (const entry of nodes) { if (entry.start + entry.node.data.length >= offset) return [entry.node, Math.max(0, offset - entry.start)]; }
    return nodes.length ? [nodes[nodes.length - 1].node, nodes[nodes.length - 1].node.data.length] : null;
  }
  function rangeAt(offset) {
    const at = point(offset); if (!at) return null;
    const range = document.createRange(); range.setStart(at[0], at[1]);
    if (at[1] < at[0].length) range.setEnd(at[0], at[1] + 1); else range.collapse(true);
    return range;
  }
  function offsetFor(node, offset) {
    if (node.nodeType === Node.TEXT_NODE) { const found = nodes.find(entry => entry.node === node); return found ? found.start + offset : 0; }
    const range = document.createRange(); range.selectNodeContents(document.body);
    try { range.setEnd(node, offset); return Math.min(length, range.toString().length); } catch (_) { return 0; }
  }
  function visibleOffset() {
    for (const entry of nodes) {
      const whole = document.createRange(); whole.selectNodeContents(entry.node);
      const boxes = Array.from(whole.getClientRects());
      if (!boxes.some(box => box.width > 0 && box.height > 0 && box.right > 0 && box.bottom > 0 && box.left < innerWidth && box.top < innerHeight)) continue;
      let low = 0, high = entry.node.length;
      while (low < high) {
        const mid = Math.floor((low + high) / 2), range = document.createRange();
        range.setStart(entry.node, mid); range.setEnd(entry.node, Math.min(entry.node.length, mid + 1));
        const box = range.getBoundingClientRect();
        const before = options.paged ? box.right <= 0 : box.bottom <= 0;
        if (before) low = mid + 1; else high = mid;
      }
      return entry.start + low;
    }
    return savedOffset;
  }
  function dimensions() {
    viewportWidth = Math.max(1, innerWidth); viewportHeight = Math.max(1, innerHeight);
    pages = options.paged ? Math.max(1, Math.ceil((document.documentElement.scrollWidth - 1) / viewportWidth)) : Math.max(1, Math.ceil(document.documentElement.scrollHeight / viewportHeight));
  }
  function report() {
    if (busy) return;
    dimensions(); page = options.paged ? Math.round(scrollX / viewportWidth) : Math.floor(scrollY / viewportHeight);
    savedOffset = visibleOffset();
    send({ type: 'position', offset: savedOffset, pageIndex: Math.min(pages - 1, page), pageCount: pages, textLength: length });
  }
  function go(offset) {
    dimensions();
    if (offset < 0) {
      scrollTo(options.paged ? (pages - 1) * viewportWidth : 0, options.paged ? 0 : document.documentElement.scrollHeight);
    } else {
      const range = rangeAt(offset), rect = range && range.getBoundingClientRect();
      if (rect) {
        if (options.paged) scrollTo(Math.floor((rect.left + scrollX) / viewportWidth) * viewportWidth, 0);
        else scrollTo(0, Math.max(0, rect.top + scrollY - Number(options.paddingTop || 0)));
      }
    }
    requestAnimationFrame(report);
  }
  function readerStyles() {
    const o = options, f = o.features || {}, override = !f.publisher;
    const off = key => override || f[key] === false;
    const family = o.fontPath ? 'fq-reader-body' : o.fontFamily || 'sans-serif';
    const titleFamily = o.titleFontPath ? 'fq-reader-title' : family;
    let css = '@font-face{font-family:fq-reader-body;src:url("/__reader_font/body")}@font-face{font-family:fq-reader-title;src:url("/__reader_font/title")}';
    const root = document.documentElement, body = document.body;
    for (const [element, attr] of original) { if (attr === null) element.removeAttribute('style'); else element.setAttribute('style', attr); }
    const set = (el, key, value) => el.style.setProperty(key, String(value), 'important');
    const all = Array.from(body.querySelectorAll('*')).concat(body);
    body.style.setProperty('box-sizing', 'border-box', 'important');
    set(root, 'margin', '0'); set(root, 'padding', '0');
    set(root, 'background', o.background || '#fff');
    set(body, 'margin', '0');
    set(body, 'padding', `${o.paddingTop || 0}px ${o.paddingRight || 0}px ${o.paddingBottom || 0}px ${o.paddingLeft || 0}px`);
    set(body, 'min-height', `${innerHeight}px`);
    set(root, 'font-family', family); set(root, 'font-size', `${o.fontSize}px`);
    set(root, 'color', o.color); set(root, 'line-height', o.lineHeight);
    set(body, 'overflow-wrap', 'anywhere');
    for (const el of all) {
      if (off('font')) { set(el, 'font-family', family); set(el, 'font-weight', o.fontWeight); set(el, 'font-style', 'normal'); }
      if (off('size')) set(el, 'font-size', `${o.fontSize}px`);
      if (off('color')) set(el, 'color', o.color);
      if (off('decoration')) {
        for (const key of ['background','background-image','box-shadow','text-shadow','border','text-decoration']) set(el, key, 'none');
        set(el, 'background-color', 'transparent');
      }
      if (off('paragraph') && /^(P|DIV|SECTION|ARTICLE|LI|BLOCKQUOTE|H[1-6])$/.test(el.tagName)) {
        set(el, 'margin-top', '0'); set(el, 'margin-bottom', `${o.paragraphSpacing}em`);
        set(el, 'line-height', o.lineHeight); set(el, 'letter-spacing', `${o.letterSpacing}em`);
        set(el, 'text-align', o.justify ? 'justify' : 'start'); set(el, 'text-indent', `${o.indent}em`);
        set(el, 'padding', '0');
      }
    }
    if (off('title')) {
      for (const el of body.querySelectorAll('h1,h2,h3,h4,h5,h6')) {
        set(el, 'font-family', titleFamily); set(el, 'font-size', `${o.titleSize}px`);
        set(el, 'font-weight', o.titleWeight); set(el, 'color', o.titleColor);
        set(el, 'line-height', o.titleLineHeight); set(el, 'text-align', o.titleAlign);
        set(el, 'margin-top', `${o.titleTop}px`); set(el, 'margin-bottom', `${o.titleBottom}px`);
        set(el, 'text-indent', '0'); if (o.titleHidden) set(el, 'display', 'none');
      }
    }
    if (off('initial')) {
      css += 'body *::first-letter{initial-letter:normal!important;float:none!important;font-size:inherit!important;font-family:inherit!important;font-weight:inherit!important;line-height:inherit!important;color:inherit!important;margin:0!important;padding:0!important;background:none!important;vertical-align:baseline!important;}';
      for (const el of body.querySelectorAll('[class*="dropcap"],[class*="drop-cap"],[class*="initial"],[epub\\:type="z3998:initialism"]')) {
        for (const key of ['float','font-size','font-family','font-weight','line-height','color','margin','padding']) set(el, key, key === 'float' ? 'none' : key === 'margin' || key === 'padding' ? '0' : 'inherit');
      }
    }
    css += `body img,body svg{max-width:100%!important;max-height:${Math.max(1, innerHeight - Number(o.paddingTop || 0) - Number(o.paddingBottom || 0))}px!important;object-fit:contain}a{color:${o.accentColor}}`;
    if (o.paged) {
      const count = Number(o.columns) === 2 ? 2 : 1, gap = Number(o.paddingLeft || 0) + Number(o.paddingRight || 0);
      set(root, 'height', `${innerHeight}px`); set(root, 'overflow', 'hidden');
      set(body, 'height', `${innerHeight}px`); set(body, 'width', `${innerWidth}px`);
      set(body, 'column-count', count); set(body, 'column-gap', `${gap}px`);
      set(body, 'column-fill', 'auto'); set(body, 'overflow', 'visible');
      css += 'body p,body li{orphans:2;widows:2}';
    } else {
      set(root, 'overflow-x', 'hidden'); set(root, 'overflow-y', 'auto');
      set(body, 'height', 'auto'); set(body, 'width', '100%'); set(body, 'column-count', 'auto');
    }
    style.textContent = css;
  }
  async function apply(next, initialOffset) {
    const target = initialOffset === undefined ? visibleOffset() : initialOffset;
    const mine = ++generation;
    busy = true; options = next || options;
    readerStyles(); indexText();
    try { await document.fonts.ready; } catch (_) {}
    await Promise.all(Array.from(document.images).filter(image => !image.complete).map(image => new Promise(resolve => { image.onload = resolve; image.onerror = resolve; setTimeout(resolve, 1500); })));
    if (mine !== generation) return;
    requestAnimationFrame(() => requestAnimationFrame(() => { if (mine !== generation) return; busy = false; go(target); }));
  }
  function next() {
    dimensions();
    if (options.paged ? scrollX + viewportWidth >= (pages - 1) * viewportWidth + .5 : scrollY + viewportHeight >= document.documentElement.scrollHeight - 1) {
      send({ type: 'boundary', direction: 1 });
    } else { scrollBy(options.paged ? viewportWidth : 0, options.paged ? 0 : viewportHeight * .85); requestAnimationFrame(report); }
  }
  function previous() {
    if (options.paged ? scrollX < 1 : scrollY < 1) send({ type: 'boundary', direction: -1 });
    else { scrollBy(options.paged ? -viewportWidth : 0, options.paged ? 0 : -viewportHeight * .85); requestAnimationFrame(report); }
  }
  function boot(next, offset) {
    for (const el of document.querySelectorAll('*')) original.set(el, el.getAttribute('style'));
    style = document.createElement('style'); style.id = 'fq-reader-runtime'; document.head.appendChild(style);
    indexText(); apply(next, offset || 0);
    addEventListener('scroll', () => { clearTimeout(timer); timer = setTimeout(report, 90); }, { passive: true });
    addEventListener('resize', () => apply(options, savedOffset));
    document.addEventListener('selectionchange', () => {
      const selection = getSelection(); if (!selection || selection.isCollapsed) return;
      const a = offsetFor(selection.anchorNode, selection.anchorOffset), b = offsetFor(selection.focusNode, selection.focusOffset);
      send({ type: 'selection', text: selection.toString(), start: Math.min(a,b), end: Math.max(a,b) });
    });
    let downX = 0, downY = 0, downTime = 0;
    document.addEventListener('touchstart', event => { downX = event.touches[0].clientX; downY = event.touches[0].clientY; downTime = Date.now(); }, { passive: true });
    document.addEventListener('touchend', event => {
      if (!options.paged || !getSelection().isCollapsed || Date.now() - downTime > 600) return;
      const dx = event.changedTouches[0].clientX - downX, dy = event.changedTouches[0].clientY - downY;
      if (Math.abs(dx) > 45 && Math.abs(dx) > Math.abs(dy) * 1.5) { dx < 0 ? next() : previous(); }
    }, { passive: true });
    document.addEventListener('click', event => {
      if (!getSelection().isCollapsed) return;
      const image = event.target.closest('img');
      if (image && options.imageClick) { event.preventDefault(); send({ type: 'image', url: image.currentSrc || image.src }); return; }
      if (event.target.closest('a')) return;
      if (Date.now() - downTime > 600) return;
      if (options.paged && event.clientX < innerWidth * .25) previous();
      else if (options.paged && event.clientX > innerWidth * .75) next();
      else send({ type: 'menu' });
    });
  }
  window.__fqEpub = { boot, apply, go, next, previous };
})();
