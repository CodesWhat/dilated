import assert from 'node:assert/strict';
import test from 'node:test';
const demo = await import('../dist/demo-state.mjs').catch(() => ({}));

const MIN = 60000;
const run = (state, ...steps) => steps.reduce((current, [action, now]) => demo.transition(current, action, now), state);
const find = (items, key) => items.flatMap(item => item.kind === 'submenu' ? [item, ...item.items] : [item]).find(item => item.key === key);
const labels = items => items.filter(item => item.label).map(item => item.label);

test('status text covers no holds, an indefinite hold and timed holds', () => {
  assert.equal(typeof demo.transition, 'function');
  const idle = demo.initialState();
  assert.equal(demo.statusText(idle, 0), 'Sleeping normally');
  const timed = run(idle, [{ type: 'start', minutes: 30 }, 0]);
  assert.equal(demo.statusText(timed, 0), 'Awake for 30m more');
  assert.equal(demo.statusText(timed, 29 * MIN + 1000), 'Awake for 59s more');
  assert.equal(demo.statusText(run(timed, [{ type: 'start', minutes: 120 }, 0]), 0), 'Awake for 2h 0m more');
  assert.equal(demo.statusText(run(timed, [{ type: 'start' }, 0]), 0), 'Awake indefinitely');
});

test('manual holds carry the labels the app uses', () => {
  const state = run(demo.initialState(), [{ type: 'start' }, 0], [{ type: 'start', minutes: 15 }, 0]);
  assert.deepEqual(state.holds.map(hold => hold.label), ['Keep awake', 'Manual timer']);
  assert.equal(state.holds[1].expiry, 15 * MIN);
  assert.throws(() => demo.transition(demo.initialState(), { type: 'start', minutes: 0 }, 0), RangeError);
});

test('Stop ends every hold and pauses automation until Resume', () => {
  const started = run(demo.initialState(), [{ type: 'start' }, 0], [{ type: 'start', minutes: 15 }, 0]);
  const idle = demo.menuModel(demo.initialState(), 0);
  assert.equal(find(idle, 'toggle').label, 'Keep Awake');
  assert.equal(find(demo.menuModel(started, 0), 'toggle').label, 'Stop all & pause automation');
  const stopped = run(started, [{ type: 'stop' }, 1]);
  assert.deepEqual(stopped.holds, []);
  assert.equal(stopped.automationPaused, true);
  const model = demo.menuModel(stopped, 1);
  assert.equal(labels(model)[0], 'Sleeping normally');
  assert.ok(find(model, 'paused'));
  assert.equal(find(model, 'resume').label, 'Resume automation');
  const preset = find(model, 'duration').items.find(item => item.key === 'preset-15');
  const manual = run(stopped, [preset.action, 2000]);
  assert.equal(manual.holds[0].expiry, 2000 + 15 * MIN);
  assert.equal(manual.automationPaused, true);
  const resumed = run(manual, [{ type: 'resume' }, 3000]);
  assert.equal(resumed.automationPaused, false);
  const after = demo.menuModel(resumed, 3000);
  assert.equal(find(after, 'paused'), undefined);
  assert.equal(find(after, 'resume'), undefined);
});

test('the duration submenu keeps presets playable and labels dialog items as app only', () => {
  const duration = find(demo.menuModel(demo.initialState(), 0), 'duration');
  assert.deepEqual(labels(duration.items), [
    '15 minutes', '30 minutes', '1 hour', '2 hours', '4 hours', '8 hours',
    'For a duration… (App only)', 'Until a time… (App only)', 'Indefinitely',
    'While a file downloads… (App only)', 'While a folder downloads… (App only)',
    'While an app runs (App only)',
  ]);
  assert.deepEqual(duration.items.map(item => item.kind === 'separator'), [
    false, false, false, false, false, false, true, false, false, false, true, false, false, false,
  ]);
  for (const key of ['for-duration', 'until-time', 'file-download', 'folder-download', 'app-runs']) {
    const item = find(duration.items, key);
    assert.equal(item.appOnly, true);
    assert.equal(item.action, undefined);
  }
  assert.deepEqual(find(duration.items, 'preset-480').action, { type: 'start', minutes: 480 });
  assert.deepEqual(find(duration.items, 'indefinitely').action, { type: 'start' });
});

test('Awake reasons stops one hold at a time and only appears with holds', () => {
  assert.equal(find(demo.menuModel(demo.initialState(), 0), 'reasons'), undefined);
  const state = run(demo.initialState(), [{ type: 'start' }, 0], [{ type: 'start', minutes: 90 }, 0]);
  const reasons = find(demo.menuModel(state, 0), 'reasons');
  assert.deepEqual(labels(reasons.items), ['End Keep awake (Indefinite)', 'End Manual timer (1h 30m left)']);
  const [keep, timer] = state.holds;
  const left = run(state, [reasons.items[0].action, 1]);
  assert.deepEqual(left.holds.map(hold => hold.id), [timer.id]);
  assert.equal(left.automationPaused, false);
  assert.equal(find(demo.menuModel(left, 1), 'reasons').items[0].label, 'End Manual timer (1h 30m left)');
  assert.notEqual(keep.id, timer.id);
});

test('Extend adds time to timed holds and prefixes labels only with several', () => {
  const none = run(demo.initialState(), [{ type: 'start' }, 0]);
  assert.equal(find(demo.menuModel(none, 0), 'extend'), undefined);
  const one = run(none, [{ type: 'start', minutes: 30 }, 0]);
  const extend = find(demo.menuModel(one, 0), 'extend');
  assert.deepEqual(labels(extend.items), ['+15 minutes', '+1 hour']);
  const longer = run(one, [extend.items[0].action, 0], [extend.items[1].action, 0]);
  assert.equal(longer.holds[1].expiry, (30 + 15 + 60) * MIN);
  assert.equal(longer.holds[0].expiry, null);
  const two = run(one, [{ type: 'start', minutes: 60 }, 0]);
  assert.deepEqual(labels(find(demo.menuModel(two, 0), 'extend').items), [
    'Manual timer: +15 minutes', 'Manual timer: +1 hour', 'Manual timer: +15 minutes', 'Manual timer: +1 hour',
  ]);
});

test('display sleep starts allowed and the lid checkbox only flips its mark', () => {
  assert.equal(find(demo.menuModel(demo.initialState(), 0), 'display'), undefined);
  const state = run(demo.initialState(), [{ type: 'start' }, 0]);
  const model = demo.menuModel(state, 0);
  assert.equal(find(model, 'display').label, 'Allow display sleep for Keep awake');
  assert.equal(find(model, 'display').checked, true);
  assert.equal(find(model, 'lid').label, 'Work with lid closed for Keep awake');
  assert.equal(find(model, 'lid').checked, false);
  const toggled = run(state, [find(model, 'display').action, 0], [find(model, 'lid').action, 0]);
  const after = demo.menuModel(toggled, 0);
  assert.equal(find(after, 'display').checked, false);
  assert.equal(find(after, 'lid').checked, true);
  const timed = run(state, [{ type: 'start', minutes: 15 }, 0]);
  assert.equal(find(demo.menuModel(timed, 0), 'display').label, 'Allow display sleep for Manual timer');
});

test('a timer expires at its original deadline, including after a hidden tab', () => {
  const state = run(demo.initialState(), [{ type: 'start', minutes: 30 }, 1000]);
  assert.equal(demo.transition(state, { type: 'tick' }, 1800999).holds.length, 1);
  const ended = demo.transition(state, { type: 'tick' }, 1801000);
  assert.deepEqual(ended.holds, []);
  assert.equal(ended.automationPaused, false);
});

test('Quit ends the holds without pausing automation; Settings and About just close', () => {
  const state = run(demo.initialState(), [{ type: 'start' }, 0]);
  const quit = run(state, [{ type: 'quit' }, 1]);
  assert.deepEqual(quit.holds, []);
  assert.equal(quit.automationPaused, false);
  const model = demo.menuModel(state, 0);
  assert.deepEqual(labels(model).slice(-5), ['Settings…', 'Check for Updates…', 'About Dilated', 'Support Dilated', 'Quit Dilated']);
  assert.deepEqual(find(model, 'settings').action, { type: 'close' });
  assert.deepEqual(find(model, 'updates').action, { type: 'close' });
  assert.deepEqual(find(model, 'about').action, { type: 'close' });
  assert.equal(find(model, 'settings').shortcut, '⌘ ,');
  assert.equal(find(model, 'quit').shortcut, '⌘ Q');
});

test('When holds finish is app only and sits above the last group, with or without holds', () => {
  const held = run(demo.initialState(), [{ type: 'start' }, 0]);
  for (const state of [demo.initialState(), held]) {
    const items = demo.menuModel(state, 0);
    const item = find(items, 'holds-finish');
    assert.equal(item?.label, 'When holds finish (App only)');
    assert.equal(item.appOnly, true);
    assert.equal(item.action, undefined);
    assert.equal(items[items.indexOf(item) + 1].kind, 'separator');
    assert.equal(items[items.indexOf(item) + 2].key, 'inspector');
  }
});

test('the inspector row mirrors the app without accessing Mac assertions', () => {
  const items = demo.menuModel(demo.initialState(), 0);
  const item = find(items, 'inspector');
  assert.equal(item?.label, 'Why is my Mac awake?');
  assert.deepEqual(item?.action, { type: 'close' });
  assert.ok(items.indexOf(item) < items.indexOf(find(items, 'settings')));
});

test('Support Dilated lists GitHub Sponsors and Donate, which only close the preview', () => {
  const support = find(demo.menuModel(demo.initialState(), 0), 'support');
  assert.equal(support?.kind, 'submenu');
  assert.equal(support.label, 'Support Dilated');
  assert.deepEqual(labels(support.items), ['GitHub Sponsors', 'Donate']);
  for (const item of support.items) assert.deepEqual(item.action, { type: 'close' });
});

test('the menu keeps the app\'s order in every preview state', () => {
  const order = state => demo.menuModel(state, 0).map(item => item.kind === 'separator' ? '---' : item.label);
  const tail = [
    'When holds finish (App only)', '---', 'Why is my Mac awake?', 'Settings…', 'Check for Updates…',
    'About Dilated', 'Support Dilated', 'Quit Dilated',
  ];
  const forHold = name => [`Allow display sleep for ${name}`, `Work with lid closed for ${name}`];
  const idle = demo.initialState();
  assert.deepEqual(order(idle), ['Sleeping normally', '---', 'Keep Awake', 'Keep awake for', ...tail]);
  const timed = run(idle, [{ type: 'start', minutes: 15 }, 0]);
  assert.deepEqual(order(timed), [
    'Awake for 15m more', '---', 'Stop all & pause automation', 'Keep awake for', 'Awake reasons', 'Extend',
    ...forHold('Manual timer'), ...tail,
  ]);
  const indefinite = run(idle, [{ type: 'start' }, 0]);
  assert.deepEqual(order(indefinite), [
    'Awake indefinitely', '---', 'Stop all & pause automation', 'Keep awake for', 'Awake reasons',
    ...forHold('Keep awake'), ...tail,
  ]);
  const several = run(indefinite, [{ type: 'start', minutes: 15 }, 0]);
  assert.deepEqual(order(several), [
    'Awake indefinitely', '---', 'Stop all & pause automation', 'Keep awake for', 'Awake reasons', 'Extend',
    ...forHold('Manual timer'), ...tail,
  ]);
  const paused = run(several, [{ type: 'stop' }, 0]);
  assert.deepEqual(order(paused), [
    'Sleeping normally', 'Automation paused', '---', 'Keep Awake', 'Resume automation', 'Keep awake for', ...tail,
  ]);
  const pausedHeld = run(paused, [{ type: 'start', minutes: 15 }, 0]);
  assert.deepEqual(order(pausedHeld), [
    'Awake for 15m more', 'Automation paused', '---', 'Stop all & pause automation', 'Resume automation',
    'Keep awake for', 'Awake reasons', 'Extend', ...forHold('Manual timer'), ...tail,
  ]);
});

test('arrow keys wrap, and with no row focused go to the first or last row', () => {
  const target = (key, index) => demo.keyTarget(key, index, 4);
  assert.equal(target('ArrowDown', -1), 0);
  assert.equal(target('ArrowUp', -1), 3);
  assert.equal(target('ArrowDown', 3), 0);
  assert.equal(target('ArrowUp', 0), 3);
  assert.equal(target('ArrowUp', 2), 1);
  assert.equal(target('Home', 2), 0);
  assert.equal(target('End', -1), 3);
});
