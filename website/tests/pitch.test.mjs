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
  assert.match(html, /Claude Code, Codex, OpenCode, Gemini CLI, Antigravity, Copilot CLI, Cursor and Grok Build CLI/);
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

test('the retired closed-lid setup addresses redirect to the installation guide', async () => {
  const config = JSON.parse(await readFile(new URL('../vercel.json', import.meta.url), 'utf8'));
  const route = config.routes.find(item => item.headers?.Location?.endsWith('INSTALLATION.md#closed-lid-permission'));
  assert.equal(route?.status, 308);
  const pattern = new RegExp(route.src);
  for (const path of ['/closed-lid-setup', '/closed-lid-setup/', '/closed-lid-setup.html']) assert.match(path, pattern);
  assert.doesNotMatch('/closed-lid-setup-other', pattern);
  assert.doesNotMatch(html, /closed-lid-setup/);
});
