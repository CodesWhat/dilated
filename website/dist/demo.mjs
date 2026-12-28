import { initialState, menuModel, statusText, transition } from './demo-state.mjs';
import { remainingTime } from './state.mjs';

const rowSelector = ':scope > [role^="menuitem"]:not(.sample-info), :scope > .sample-host > [role^="menuitem"]';

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function buildRow(item) {
  const row = el('button', null);
  row.type = 'button';
  row.dataset.key = item.key;
  row.setAttribute('role', item.kind === 'checkbox' ? 'menuitemcheckbox' : 'menuitem');
  if (item.kind === 'checkbox') row.setAttribute('aria-checked', String(item.checked));
  if (item.appOnly) {
    row.setAttribute('aria-disabled', 'true');
    row.tabIndex = -1;
  }
  const check = el('span', 'sample-check', item.checked ? '✓' : '');
  check.setAttribute('aria-hidden', 'true');
  row.append(check, el('span', 'sample-label', item.label));
  if (item.shortcut) row.append(el('kbd', null, item.shortcut));
  return row;
}

function buildMenu(parent, items) {
  parent.replaceChildren();
  items.forEach(item => {
    if (item.kind === 'separator') {
      const rule = el('div', 'sample-separator');
      rule.setAttribute('role', 'separator');
      parent.append(rule);
    } else if (item.kind === 'header') {
      const header = el('div', 'sample-header', item.label);
      header.dataset.key = item.key;
      parent.append(header);
    } else if (item.kind === 'info') {
      const info = el('div', 'sample-info');
      info.dataset.key = item.key;
      info.setAttribute('role', 'menuitem');
      info.setAttribute('aria-disabled', 'true');
      const gutter = el('span', 'sample-check');
      gutter.setAttribute('aria-hidden', 'true');
      info.append(gutter, el('span', 'sample-label', item.label));
      parent.append(info);
    } else if (item.kind === 'submenu') {
      const host = el('div', 'sample-host');
      host.setAttribute('role', 'none');
      host.dataset.hostKey = item.key;
      const row = buildRow(item);
      row.setAttribute('aria-haspopup', 'menu');
      row.setAttribute('aria-expanded', 'false');
      row.dataset.submenu = item.key;
      const chevron = el('span', 'sample-chevron', '›');
      chevron.setAttribute('aria-hidden', 'true');
      row.append(chevron);
      const sub = el('div', 'sample-submenu');
      sub.setAttribute('role', 'menu');
      sub.setAttribute('aria-label', item.label);
      sub.hidden = true;
      buildMenu(sub, item.items);
      host.append(row, sub);
      parent.append(host);
    } else {
      parent.append(buildRow(item));
    }
  });
}

function flatten(items) {
  return items.flatMap(item => item.kind === 'submenu' ? [item, ...flatten(item.items)] : [item]);
}

export function mountMenuDemos(announce) {
  const demos = [...document.querySelectorAll('[data-demo-mount]')].map((mount, index) => {
    mount.append(document.querySelector('#awake-demo').content.cloneNode(true));
    const demo = mount.querySelector('.menu-demo');
    const menu = demo.querySelector('[data-sample-menu]');
    menu.id = `dilated-preview-menu-${index}`;
    demo.querySelector('[data-sample-trigger]').setAttribute('aria-controls', menu.id);
    return demo;
  });
  let state = initialState();
  let active = null;
  let signature = '';
  let timer;
  let pointerAt;
  const actions = new Map();
  const position = event => `${event.clientX},${event.clientY}`;

  const hasTimer = () => state.holds.some(hold => hold.expiry !== null);

  function menuEl(demo) { return demo.querySelector('[data-sample-menu]'); }
  function rows(menu) { return [...menu.querySelectorAll(rowSelector)]; }

  function clearActive(menu) { menu.querySelectorAll('[data-active]').forEach(row => row.removeAttribute('data-active')); }

  // The stylesheet decides whether a submenu flies out or, in a narrow preview, lists inside the menu.
  function isInline(menu) { return getComputedStyle(menu.querySelector('.sample-submenu')).position === 'static'; }

  // Scrolls the menu, never the page, far enough to show a row.
  function reveal(row) {
    const menu = row.closest('[data-sample-menu]');
    const view = menu.getBoundingClientRect();
    const box = row.getBoundingClientRect();
    const above = view.top + 6 - box.top;
    const below = box.bottom + 6 - view.bottom;
    if (above > 0) menu.scrollTop -= above;
    else if (below > 0) menu.scrollTop += below;
  }

  function setActive(row, { scroll = true } = {}) {
    clearActive(row.closest('[data-sample-menu]'));
    row.setAttribute('data-active', '');
    row.focus({ preventScroll: true });
    if (scroll) reveal(row);
  }

  function openSub(host) {
    const row = host.querySelector(':scope > [role^="menuitem"]');
    const sub = host.querySelector(':scope > .sample-submenu');
    host.parentElement.querySelectorAll(':scope > .sample-host').forEach(other => { if (other !== host) closeSub(other); });
    sub.hidden = false;
    row.setAttribute('aria-expanded', 'true');
    place(host);
    watchScroll();
  }

  // Flyouts that hover opened and nothing has pinned by click, touch or key since.
  function hoverHosts(menu) {
    return [...menu.querySelectorAll('.sample-host:not([data-pinned])')]
      .filter(host => !host.querySelector(':scope > .sample-submenu').hidden);
  }

  // Listens for scrolls only while such a flyout is open.
  function watchScroll() {
    const on = active !== null && hoverHosts(menuEl(active)).length > 0;
    window[on ? 'addEventListener' : 'removeEventListener']('scroll', leaveByScroll, { capture: true, passive: true });
  }

  // A scroll can take the menu from under a still pointer, which pointerleave ignores.
  function leaveByScroll() {
    if (!active || !pointerAt) return;
    const menu = menuEl(active);
    const hosts = hoverHosts(menu);
    if (hosts.length === 0 || isInline(menu)) return;
    if (menu.contains(document.elementFromPoint(...pointerAt.split(',').map(Number)))) return;
    const focusHidden = hosts.some(host => host.querySelector(':scope > .sample-submenu').contains(document.activeElement));
    hosts.forEach(closeSub);
    clearActive(menu);
    // Focus stays put unless it would disappear with the flyout.
    if (focusHidden) menu.focus({ preventScroll: true });
  }

  function place(host) {
    const sub = host.querySelector(':scope > .sample-submenu');
    delete host.dataset.flip;
    const bounds = host.closest('.menu-demo').getBoundingClientRect();
    if (sub.getBoundingClientRect().right > bounds.right - 4) host.dataset.flip = 'left';
  }

  // Opening by click or key moves focus to the first choice.
  function enterSub(host) {
    host.dataset.pinned = '';
    openSub(host);
    const sub = host.querySelector(':scope > .sample-submenu');
    const first = sub.querySelector('[role^="menuitem"]:not([aria-disabled])');
    if (first) setActive(first);
    // In a narrow preview the choices open inside the menu, which scrolls to show them.
    const menu = host.closest('.sample-menu');
    const hidden = sub.getBoundingClientRect().bottom + 6 - menu.getBoundingClientRect().bottom;
    if (hidden > 0) menu.scrollTop += hidden;
  }

  function closeSub(host) {
    host.querySelector(':scope > .sample-submenu').hidden = true;
    host.querySelector(':scope > [role^="menuitem"]').setAttribute('aria-expanded', 'false');
    delete host.dataset.pinned;
    watchScroll();
  }

  function closeAllSubs(menu) { menu.querySelectorAll('.sample-host').forEach(closeSub); }

  function patch(menu, items) {
    flatten(items).forEach(item => {
      if (!item.key) return;
      const node = menu.querySelector(`[data-key="${item.key}"]`);
      if (!node) return;
      const label = node.querySelector(':scope > .sample-label');
      if (label) label.textContent = item.label;
      else node.textContent = item.label;
      if (item.kind === 'checkbox') {
        node.setAttribute('aria-checked', String(item.checked));
        node.querySelector('.sample-check').textContent = item.checked ? '✓' : '';
      }
    });
  }

  function renderMenu(demo) {
    const menu = menuEl(demo);
    const items = menuModel(state, Date.now());
    actions.clear();
    flatten(items).forEach(item => { if (item.action) actions.set(item.key, item); });
    const next = flatten(items).map(item => item.key ?? '-').join('|');
    if (next === signature && menu.childElementCount > 0) { patch(menu, items); return; }
    const focusedKey = menu.contains(document.activeElement) ? document.activeElement.dataset.key : null;
    const openKeys = [...menu.querySelectorAll('.sample-host')]
      .filter(host => !host.querySelector(':scope > .sample-submenu').hidden)
      .map(host => ({ key: host.dataset.hostKey, pinned: 'pinned' in host.dataset }));
    buildMenu(menu, items);
    signature = next;
    openKeys.forEach(({ key, pinned }) => {
      const host = menu.querySelector(`[data-host-key="${key}"]`);
      if (!host) return;
      if (pinned) host.dataset.pinned = '';
      openSub(host);
    });
    if (focusedKey) (menu.querySelector(`[data-key="${focusedKey}"]`) ?? rows(menu)[0])?.focus({ preventScroll: true });
  }

  function render() {
    state = transition(state, { type: 'tick' }, Date.now());
    const now = Date.now();
    const status = statusText(state, now);
    const awake = state.holds.length > 0;
    const indefinite = state.holds.some(hold => hold.expiry === null);
    const clock = indefinite ? '∞' : remainingTime(Math.max(...state.holds.map(hold => hold.expiry), now), now);
    demos.forEach(demo => {
      demo.dataset.awake = String(awake);
      demo.querySelector('[data-sample-eyes]').setAttribute('href', `./assets/symbols.svg#${awake ? 'eyes' : 'eyes-closed'}`);
      demo.querySelector('[data-sample-countdown]').textContent = awake ? clock : '';
      demo.querySelector('[data-sample-trigger]').setAttribute('aria-label', `Dilated preview: ${status}. Open menu`);
    });
    if (active) renderMenu(active);
    if (!hasTimer()) { clearInterval(timer); timer = undefined; }
  }

  function dispatch(action) {
    state = transition(state, action, Date.now());
    clearInterval(timer);
    timer = hasTimer() ? setInterval(render, 1000) : undefined;
    render();
  }

  function close(restoreFocus = false) {
    if (!active) return;
    const demo = active;
    closeAllSubs(menuEl(demo));
    menuEl(demo).hidden = true;
    demo.querySelector('[data-sample-trigger]').setAttribute('aria-expanded', 'false');
    demo.dataset.open = 'false';
    active = null;
    if (restoreFocus) demo.querySelector('[data-sample-trigger]').focus({ preventScroll: true });
  }

  function open(demo, { last = false, keyboard = false } = {}) {
    close();
    active = demo;
    signature = '';
    menuEl(demo).replaceChildren();
    render();
    menuEl(demo).hidden = false;
    demo.querySelector('[data-sample-trigger]').setAttribute('aria-expanded', 'true');
    demo.dataset.open = 'true';
    const all = rows(menuEl(demo));
    const first = last ? all.at(-1) : all[0];
    if (keyboard && first) setActive(first);
    else menuEl(demo).focus({ preventScroll: true });
  }

  function run(row) {
    const item = actions.get(row.dataset.key);
    if (!item) return;
    const { action } = item;
    if (action.type !== 'close') dispatch(action);
    if (item.say) announce(item.say);
    if (item.kind === 'checkbox') return;
    close(true);
  }

  demos.forEach(demo => {
    const trigger = demo.querySelector('[data-sample-trigger]');
    const menu = menuEl(demo);
    trigger.addEventListener('click', event => active === demo ? close() : open(demo, { keyboard: event.detail === 0 }));
    trigger.addEventListener('keydown', event => {
      if (['ArrowDown', 'ArrowUp'].includes(event.key)) {
        event.preventDefault();
        open(demo, { last: event.key === 'ArrowUp', keyboard: true });
      }
    });
    menu.addEventListener('click', event => {
      const row = event.target.closest('[role^="menuitem"]');
      if (!row || row.getAttribute('aria-disabled') === 'true') return;
      const host = row.closest('.sample-host');
      if (host && row === host.querySelector(':scope > [role^="menuitem"]')) {
        if (isInline(menu) && row.getAttribute('aria-expanded') === 'true') { closeSub(host); setActive(row); }
        else enterSub(host);
        return;
      }
      run(row);
    });
    menu.addEventListener('pointerover', event => {
      // Scrolling or resizing can slide rows under a still pointer. Only a real move counts as hover.
      if (event.pointerType !== 'mouse' || position(event) === pointerAt) return;
      const row = event.target.closest('[role^="menuitem"]');
      const host = event.target.closest('.sample-host');
      if (row && row.getAttribute('aria-disabled') !== 'true') setActive(row, { scroll: false });
      else if (event.target !== menu && !event.target.closest('.sample-submenu')) clearActive(menu);
      // Inline lists move the rows under a still pointer, so there hover only highlights.
      if (isInline(menu)) return;
      if (!host) { if (event.target !== menu) menu.querySelectorAll(':scope > .sample-host').forEach(closeSub); }
      else if (!event.target.closest('.sample-submenu')) openSub(host);
    });
    menu.addEventListener('pointerleave', event => {
      if (event.pointerType !== 'mouse' || position(event) === pointerAt) return;
      if (!isInline(menu)) {
        // A flyout opened by click, touch or key stays wherever the mouse goes.
        if (menu.querySelector('.sample-host[data-pinned]')) return;
        closeAllSubs(menu);
      }
      clearActive(menu);
      menu.focus({ preventScroll: true });
    });
    menu.addEventListener('focusin', event => {
      const row = event.target.closest('[role^="menuitem"]');
      if (row && !row.hasAttribute('data-active')) { clearActive(menu); row.setAttribute('data-active', ''); }
    });
    menu.addEventListener('keydown', event => {
      const current = document.activeElement?.closest('[role="menu"]') ?? menu;
      const available = rows(current);
      const index = available.indexOf(document.activeElement);
      const host = document.activeElement?.closest('.sample-host');
      const inSub = current !== menu;
      // Using a key on an open flyout or its item pins it, however it was opened.
      if (host && !host.querySelector(':scope > .sample-submenu').hidden) host.dataset.pinned = '';
      if (event.key === 'Escape') {
        event.preventDefault();
        if (inSub) { const owner = current.parentElement; closeSub(owner); setActive(owner.querySelector(':scope > [role^="menuitem"]')); }
        else close(true);
      } else if (event.key === 'ArrowLeft') {
        event.preventDefault();
        if (inSub) { const owner = current.parentElement; closeSub(owner); setActive(owner.querySelector(':scope > [role^="menuitem"]')); }
      } else if (event.key === 'ArrowRight') {
        event.preventDefault();
        const owner = host && document.activeElement === host.querySelector(':scope > [role^="menuitem"]') ? host : null;
        if (owner) enterSub(owner);
      } else if (['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) {
        event.preventDefault();
        const next = event.key === 'Home' ? 0 : event.key === 'End' ? available.length - 1
          : (index + (event.key === 'ArrowDown' ? 1 : -1) + available.length) % available.length;
        if (available[next]) setActive(available[next]);
      }
    });
    demo.addEventListener('focusout', event => {
      if (active === demo && event.relatedTarget && !demo.contains(event.relatedTarget)) close();
    });
    // A resize can turn an open flyout into an inline list and back.
    new ResizeObserver(() => {
      if (active !== demo) return;
      menu.querySelectorAll('.sample-host').forEach(host => {
        if (!host.querySelector(':scope > .sample-submenu').hidden) place(host);
      });
      const focused = document.activeElement;
      if (focused !== menu && menu.contains(focused)) reveal(focused);
    }).observe(demo);
  });
  document.addEventListener('pointerdown', event => { if (active && !active.contains(event.target)) close(); });
  // pointerover and pointerleave come before pointermove, so this holds where the pointer was before them.
  document.addEventListener('pointermove', event => {
    if (event.pointerType === 'mouse') pointerAt = position(event);
  }, { passive: true });
  document.addEventListener('visibilitychange', () => {
    clearInterval(timer);
    timer = undefined;
    if (!document.hidden) dispatch({ type: 'tick' });
  });
  window.addEventListener('pagehide', () => { clearInterval(timer); close(); });
  window.addEventListener('pageshow', event => { if (event.persisted) dispatch({ type: 'tick' }); });
  render();
}
