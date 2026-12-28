import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';

const css = readFileSync(new URL('../dist/styles.css', import.meta.url), 'utf8');

const color = text => {
  if (text.startsWith('#')) {
    const hex = text.length === 4 ? [...text.slice(1)].map(c => c + c).join('') : text.slice(1);
    return [0, 2, 4].map(i => parseInt(hex.slice(i, i + 2), 16)).concat(1);
  }
  const parts = text.match(/^rgba?\(([^)]+)\)$/)[1].split(',').map(Number);
  return parts.length === 3 ? parts.concat(1) : parts;
};
const over = (top, bottom) => [0, 1, 2].map(i => top[3] * top[i] + (1 - top[3]) * bottom[i]).concat(1);
const luminance = rgb => {
  const [r, g, b] = rgb.slice(0, 3).map(v => v / 255)
    .map(v => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
const ratio = (ink, background) => {
  const [high, low] = [luminance(over(ink, background)), luminance(background)].sort((a, b) => b - a);
  return (high + 0.05) / (low + 0.05);
};
// The CSS saturate() matrix, applied by the menu's backdrop filter.
const saturate = ([r, g, b], s) => [
  [0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s],
  [0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s],
  [0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s],
].map(([x, y, z]) => Math.max(0, Math.min(255, x * r + y * g + z * b))).concat(1);

const variables = rule => Object.fromEntries([...rule.matchAll(/(--m-[a-z]+):([^;}]+)/g)].map(m => [m[1], color(m[2])]));
const light = css.match(/\n\.sample-menu\{([^}]+)\}/)[1];
const dark = css.match(/@media\(prefers-color-scheme:dark\)\{\.sample-menu\{([^}]+)\}/)[1];
// The blur only averages the preview's gradient, so its stops bound what can sit behind the menu.
const gradient = css.match(/\.menu-demo\{[^}]*background:radial-gradient\(([^)]+)\)/)[1];
const amount = Number(light.match(/backdrop-filter:blur\(30px\) saturate\(([\d.]+)\)/)[1]);
const behind = gradient.match(/#[0-9a-f]{6}/g).map(stop => saturate(color(stop), amount));
const highlighted = color(css.match(/\.sample-chevron\{color:(#fff)\}/)[1]);

for (const [mode, vars] of [['light', variables(light)], ['dark', variables(dark)]]) {
  test(`preview menu text reaches 4.5:1 in ${mode} mode`, () => {
    const menu = behind.map(stop => over(vars['--m-bg'], stop));
    const backgrounds = [...menu, ...[...menu, ...behind].map(under => over(vars['--m-sub'], under))];
    for (const background of backgrounds) {
      // Rows use --m-text. The header, info rows and shortcuts use --m-dim.
      assert.ok(ratio(vars['--m-text'], background) >= 4.5, '--m-text');
      assert.ok(ratio(vars['--m-dim'], background) >= 4.5, `--m-dim ${ratio(vars['--m-dim'], background)}`);
    }
    // A highlighted row, its shortcut and its chevron.
    assert.ok(ratio(highlighted, vars['--m-accent']) >= 4.5, '--m-accent');
  });
}
