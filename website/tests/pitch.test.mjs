import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';

const html = await readFile(new URL('../dist/index.html', import.meta.url), 'utf8');

test('the page pitches lid-closed, agents and triggers', () => {
  for (const heading of ['Lid closed', 'Agents', 'Triggers']) {
    assert.match(html, new RegExp(`<h3>${heading}</h3>`), heading);
  }
  assert.match(html, /Control Center/);
  assert.match(html, /Why Awake/);
  assert.match(html, /Claude Code, Codex and OpenCode/);
  assert.match(html, /href="\.\/closed-lid-setup"/);
  assert.match(html, /href="https:\/\/github\.com\/CodesWhat\/dilated\/blob\/main\/docs\/INSTALLATION\.md"/);
});

test('the closed-lid pitch makes no claim about testing or hardware checks', () => {
  const section = html.match(/id="lid-closed">([\s\S]*?)<\/div>/)[1];
  assert.doesNotMatch(section, /experimental|hardware|unverified/i);
  assert.doesNotMatch(section, /\b(tested|verified|proven)\b/i);
});

test('the Homebrew command ships as text with its own copy button', () => {
  assert.match(html, /<code><span>\$<\/span> brew install --cask codeswhat\/tap\/dilated<\/code>/);
  assert.match(html, /<button type="button" id="copy-brew"[^>]*>Copy/);
});

test('new pitch copy keeps the renamed product name out of it', () => {
  assert.doesNotMatch(html, /amphetamine/i);
});
