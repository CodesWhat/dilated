import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';

const html = await readFile(new URL('../dist/index.html', import.meta.url), 'utf8');

test('the page pitches lid-closed, agents and triggers', () => {
  for (const heading of ['Lid closed', 'Agents', 'Triggers']) {
    assert.match(html, new RegExp(`<h3>${heading}</h3>`), heading);
  }
  assert.match(html, /Control Center/);
  assert.match(html, /the Awake page/);
  assert.match(html, /Claude Code, Codex, OpenCode, Gemini CLI, Copilot CLI, Cursor and Grok Build CLI/);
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

test('the example distinguishes stopping a hold from stopping the command', () => {
  const example = html.match(/class="command-example">([\s\S]*?)<\/p>/)[1];
  assert.match(example, /normally lasts until the command finishes/i);
  assert.match(example, /command keeps running/i);
});

test('the companion page explains both editions before the download', async () => {
  const page = await readFile(new URL('../dist/closed-lid-setup.html', import.meta.url), 'utf8');
  const download = page.indexOf('data-cta="closed_lid_setup_download"');
  assert.ok(download > 0);
  const intro = page.slice(page.indexOf('<main'), download);
  assert.match(intro, /Mac App Store edition isn't available yet/);
  assert.match(intro, /direct download[\s\S]*open <strong>Closed lid<\/strong>/);
});
