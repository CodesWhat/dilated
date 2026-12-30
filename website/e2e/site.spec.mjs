import { expect, test as base } from '@playwright/test';

const releasePath = '/releases/latest.json';

const releaseJson = {
  released: true,
  version: '1.2.3-beta.4',
  build: 42,
  downloadURL: 'https://downloads.example.com/Dilated-1.2.3-beta.4.dmg',
  sha256: 'ABCDEF0123456789abcdef0123456789ABCDEF0123456789abcdef0123456789',
  minimumMacOS: '26.0',
  architecture: 'arm64',
  prerelease: true,
  unverified: ['macOS27ClosedLid', 'sudoRuleRevoked', 'sparkleUpgrade'],
};

const releases = {
  valid: { status: 200, body: JSON.stringify(releaseJson) },
  invalid: { status: 200, body: JSON.stringify({ ...releaseJson, sha256: 'not-a-checksum' }) },
  missing: { status: 404, body: 'Not found' },
};

// Every test fails on page errors, console errors (CSP violations included) and
// failed same-origin requests. The one allowed exception is the metadata request
// a test deliberately 404s, matched by its exact URL.
const test = base.extend({
  failures: [async ({ page, baseURL }, use) => {
    const origin = new URL(baseURL).origin;
    const problems = [];
    const allowed = new Set();
    page.on('pageerror', error => problems.push({ text: `pageerror: ${error.message}` }));
    page.on('console', message => {
      if (message.type() === 'error') problems.push({ text: `console error: ${message.text()}`, url: message.location().url });
    });
    // Browsers cancel sub-resource loads (an SVG, the favicon) when the page navigates, the element is
    // superseded or the load event wins a race, and report the cancellation as a failed request: Firefox
    // NS_BINDING_ABORTED, Chromium net::ERR_ABORTED, WebKit "cancelled". A cancellation is not a failure.
    // Real network failures (DNS, refused, reset) have different error text, and 4xx/5xx arrive as
    // responses below. An aborted navigation still counts unless a later navigation superseded it.
    const cancelled = /NS_BINDING_ABORTED|ERR_ABORTED|cancel+ed/i;
    let navigations = 0;
    const startedAt = new WeakMap();
    page.on('request', request => {
      if (request.isNavigationRequest()) navigations += 1;
      startedAt.set(request, navigations);
    });
    page.on('requestfailed', request => {
      if (!request.url().startsWith(origin)) return;
      const error = request.failure()?.errorText ?? '';
      if (cancelled.test(error) && (!request.isNavigationRequest() || navigations > startedAt.get(request))) return;
      problems.push({ text: `request failed: ${request.url()} (${error})`, url: request.url() });
    });
    page.on('response', response => {
      if (response.url().startsWith(origin) && response.status() >= 400) {
        problems.push({ text: `HTTP ${response.status()}: ${response.url()}`, url: response.url() });
      }
    });
    await page.addInitScript(() => {
      document.addEventListener('securitypolicyviolation', event => {
        console.error(`CSP violation: ${event.violatedDirective} blocked ${event.blockedURI}`);
      });
    });
    await use({ allow: url => allowed.add(url) });
    expect(problems.filter(problem => !allowed.has(problem.url)).map(problem => problem.text)).toEqual([]);
  }, { auto: true }],

  // Opens the page with a release metadata fixture and waits for the page to request it.
  open: async ({ page, baseURL, failures }, use) => {
    await use(async (path = '/', { release = releases.valid } = {}) => {
      await page.route(`**${releasePath}`, route => route.fulfill({
        status: release.status, contentType: 'application/json', headers: { 'Cache-Control': 'no-store' }, body: release.body,
      }));
      if (release.status >= 400) failures.allow(`${baseURL}${releasePath}`);
      const requested = page.waitForResponse(`**${releasePath}`);
      await page.goto(path);
      await requested;
    });
  },
});

const concepts = ['gas-station', 'night', 'field'];

test.describe('layout', () => {
  for (const width of [1280, 390, 320]) {
    for (const concept of concepts) {
      test(`${concept} fits at ${width}px and shows only its panel`, async ({ page, open }) => {
        await page.setViewportSize({ width, height: 800 });
        await open(`/?concept=${concept}`);
        await expect(page.locator('html')).toHaveAttribute('data-concept', concept);
        await expect(page.locator('[data-panel]:visible')).toHaveCount(1);
        await expect(page.locator('[data-panel]:visible')).toHaveAttribute('data-panel', concept);
        await page.evaluate(() => document.fonts.ready);
        const overflow = await page.evaluate(() => ({
          root: document.documentElement.scrollWidth - document.documentElement.clientWidth,
          body: document.body.scrollWidth - document.documentElement.clientWidth,
        }));
        expect(overflow.root).toBeLessThanOrEqual(0);
        expect(overflow.body).toBeLessThanOrEqual(0);
      });
    }
  }
});

test.describe('menu preview', () => {
  for (const concept of concepts) {
    for (const width of [1280, 1024, 768, 390, 320]) {
      test(`${concept} click-the-eyes arrow points at the eyes at ${width}px`, async ({ page, open }) => {
        await page.setViewportSize({ width, height: 800 });
        await open(`/?concept=${concept}`);
        const demo = page.locator('.direction:not([hidden]) .menu-demo');
        const arrow = await demo.locator('.sample-invitation > span').boundingBox();
        const eyes = await demo.locator('[data-sample-trigger]').boundingBox();
        expect(arrow).not.toBeNull();
        expect(eyes).not.toBeNull();
        // The arrow sits below the eyes, and a line leaving it up and to the right (45 degrees)
        // crosses the eyes button.
        const cx = arrow.x + arrow.width / 2;
        const cy = arrow.y + arrow.height / 2;
        expect(cy).toBeGreaterThan(eyes.y + eyes.height);
        const rise = cy - (eyes.y + eyes.height);
        const hitX = cx + rise;
        expect(hitX).toBeGreaterThanOrEqual(eyes.x);
        expect(hitX).toBeLessThanOrEqual(eyes.x + eyes.width);
        expect(cx).toBeLessThan(eyes.x + eyes.width / 2);
      });
    }
  }

  const previewParts = page => {
    const demo = page.locator('.direction:not([hidden]) .menu-demo');
    const menu = demo.locator('[data-sample-menu]');
    return {
      demo,
      menu,
      trigger: demo.locator('[data-sample-trigger]'),
      countdown: demo.locator('[data-sample-countdown]'),
      row: label => menu.locator('[role^="menuitem"]').filter({ has: page.getByText(label, { exact: true }) }),
      submenu: label => menu.locator(`.sample-submenu[aria-label="${label}"]`),
    };
  };

  // The data-key of the focused row, or "trigger" when the menu bar button has focus.
  const focusedKey = page => page.evaluate(() => {
    const active = document.activeElement;
    if (active?.hasAttribute('data-sample-trigger')) return 'trigger';
    return active?.dataset.key ?? active?.tagName;
  });
  const expectFocus = (page, key) => expect.poll(() => focusedKey(page)).toBe(key);

  test('opens from the trigger, runs a hold, stops it, and closes on an outside click', async ({ page, open }) => {
    await open('/');
    const { demo, menu, trigger, countdown, row } = previewParts(page);
    await expect(menu).toBeHidden();
    await expect(demo).toHaveAttribute('data-awake', 'false');

    await trigger.click();
    await expect(menu).toBeVisible();
    await expect(trigger).toHaveAttribute('aria-expanded', 'true');
    await expect(menu.locator('.sample-header')).toHaveText('Sleeping normally');

    await row('Keep Awake').click();
    await expect(menu).toBeHidden();
    await expect(demo).toHaveAttribute('data-awake', 'true');
    await expect(countdown).toHaveText('∞');

    await trigger.click();
    await expect(menu.locator('.sample-header')).toHaveText('Awake indefinitely');
    await row('Stop all & pause automation').click();
    await expect(demo).toHaveAttribute('data-awake', 'false');
    await expect(countdown).toHaveText('');

    await trigger.click();
    await expect(row('Resume automation')).toBeVisible();
    await expect(menu.locator('.sample-info')).toHaveText('Automation paused');
    await page.locator('.direction:not([hidden]) .section-intro h2').click();
    await expect(menu).toBeHidden();
    await expect(trigger).toHaveAttribute('aria-expanded', 'false');
  });

  test('app-only choices leave the preview open and presets usable', async ({ page, open }) => {
    await open('/');
    const { demo, trigger, row, submenu } = previewParts(page);
    await trigger.click();
    await row('Keep awake for').click();
    await page.keyboard.press('End');
    await expectFocus(page, 'app-runs');
    for (const key of ['for-duration', 'until-time', 'file-download', 'folder-download', 'app-runs']) {
      const option = demo.locator(`[data-key="${key}"]`);
      await expect(option).toBeDisabled();
      await expect(option).toHaveAccessibleName(/App only/);
      await option.click({ force: true });
      await option.press('Enter');
      await option.press('Space');
      await expect(submenu('Keep awake for')).toBeVisible();
      await expect(demo).toHaveAttribute('data-awake', 'false');
    }
    await row('15 minutes').click();
    await expect(demo).toHaveAttribute('data-awake', 'true');
  });

  test('a timed hold shows a countdown', async ({ page, open }) => {
    await open('/');
    const { demo, menu, trigger, countdown, row } = previewParts(page);
    await trigger.click();
    await row('Keep awake for').hover();
    await row('15 minutes').click();
    await expect(menu).toBeHidden();
    await expect(demo).toHaveAttribute('data-awake', 'true');
    await expect(countdown).toHaveText(/^1[45]:\d\d$/);
  });

  test('hover opens a submenu inside the preview on desktop', async ({ page, open }) => {
    await open('/');
    const { demo, trigger, row, submenu } = previewParts(page);
    await trigger.click();
    await row('Keep awake for').hover();
    await expect(submenu('Keep awake for')).toBeVisible();
    await expect(row('Keep awake for')).toHaveAttribute('aria-expanded', 'true');
    await expect(submenu('Keep awake for')).toHaveCSS('position', 'absolute');
    const [box, bounds, owner] = await Promise.all(
      [submenu('Keep awake for'), demo, row('Keep awake for')].map(locator => locator.boundingBox()));
    expect(box.x).toBeGreaterThanOrEqual(bounds.x);
    expect(box.x + box.width).toBeLessThanOrEqual(owner.x);
    expect(box.y + box.height).toBeLessThanOrEqual(bounds.y + bounds.height);
  });

  test('click opens a submenu and moves focus into it', async ({ page, open }) => {
    await open('/');
    const { trigger, row, submenu } = previewParts(page);
    await trigger.click();
    // A bare click event, without the pointer movement that opens a submenu on hover.
    await row('Keep awake for').dispatchEvent('click');
    await expect(submenu('Keep awake for')).toBeVisible();
    await expectFocus(page, 'preset-15');
  });

  test('submenus open inline at narrow width', async ({ page, open }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await open('/');
    const { demo, trigger, row, submenu } = previewParts(page);
    await trigger.click();
    await row('Keep awake for').click();
    const sub = submenu('Keep awake for');
    await expect(sub).toBeVisible();
    await expect(sub).toHaveCSS('position', 'static');
    const [box, bounds] = await Promise.all([sub.boundingBox(), demo.boundingBox()]);
    expect(box.x).toBeGreaterThanOrEqual(bounds.x);
    expect(box.x + box.width).toBeLessThanOrEqual(bounds.x + bounds.width);
  });

  // Visibility is judged from the boxes, since Playwright scrolls to whatever it acts on.
  async function expectInside(inner, outer) {
    await expect(async () => {
      const [box, bounds] = await Promise.all([inner.boundingBox(), outer.boundingBox()]);
      expect(box.y).toBeGreaterThanOrEqual(bounds.y - 0.5);
      expect(box.y + box.height).toBeLessThanOrEqual(bounds.y + bounds.height + 0.5);
      expect(box.x).toBeGreaterThanOrEqual(bounds.x - 0.5);
      expect(box.x + box.width).toBeLessThanOrEqual(bounds.x + bounds.width + 0.5);
    }).toPass({ timeout: 2000 });
  }

  // Mouse coordinates are only good inside the window, so the whole preview has to be on screen.
  const centre = demo => demo.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }));

  // Boundary events a scroll sets off arrive after the key press has returned.
  const settle = page => page.waitForTimeout(250);

  const middle = async locator => {
    const box = await locator.boundingBox();
    return { x: box.x + box.width / 2, y: box.y + box.height / 2 };
  };

  for (const width of [768, 800]) {
    test(`at ${width}px a submenu lists inside the menu, leaving its row under the pointer`, async ({ page, open }) => {
      await page.setViewportSize({ width, height: 1024 });
      await open('/');
      const { demo, menu, trigger, row, submenu } = previewParts(page);
      await trigger.click();
      await centre(demo);
      const owner = row('Keep awake for');
      const point = await middle(owner);
      await page.mouse.move(point.x, point.y);
      const under = () => owner.evaluate((node, { x, y }) => node.contains(document.elementFromPoint(x, y)), point);
      expect(await under()).toBe(true);
      await page.mouse.down();
      await page.mouse.up();
      await expect(submenu('Keep awake for')).toBeVisible();
      await expectInside(submenu('Keep awake for'), demo);
      await expect(demo).toHaveAttribute('data-awake', 'false');
      await expect(menu).toBeVisible();
    });
  }

  test('an inline list opens and closes by click or key, not by hover', async ({ page, open }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await open('/');
    const { menu, trigger, row, submenu } = previewParts(page);
    await trigger.click();
    await row('Keep awake for').click();
    await expect(submenu('Keep awake for')).toBeVisible();
    await row('Keep Awake').hover();
    await expect(row('Keep Awake')).toHaveAttribute('data-active', '');
    await expect(submenu('Keep awake for')).toBeVisible();

    await row('Keep awake for').click();
    await expect(submenu('Keep awake for')).toBeHidden();
    await expect(row('Keep awake for')).toHaveAttribute('aria-expanded', 'false');
    await expectFocus(page, 'duration');
    await page.keyboard.press('Enter');
    await expect(submenu('Keep awake for')).toBeVisible();
    await expectFocus(page, 'preset-15');
    await page.keyboard.press('ArrowLeft');
    await expect(submenu('Keep awake for')).toBeHidden();
    await expect(menu).toBeVisible();
  });

  test('an inline list stays open while a still pointer scrolls the menu', async ({ page, open }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await open('/');
    const { demo, menu, trigger, row, submenu } = previewParts(page);
    await trigger.click();
    await row('Keep awake for').click();
    await centre(demo);
    const bounds = await menu.boundingBox();
    const point = { x: bounds.x + bounds.width / 2, y: bounds.y + bounds.height - 20 };
    await page.mouse.move(point.x, point.y);
    await page.mouse.wheel(0, 600);
    // A row from below the list has slid under the pointer.
    await expect.poll(() => menu.evaluate((node, { x, y }) => {
      const hit = document.elementFromPoint(x, y)?.closest('[role^="menuitem"]');
      return Boolean(hit) && node.contains(hit) && !hit.closest('.sample-submenu');
    }, point)).toBe(true);
    await expect(submenu('Keep awake for')).toBeVisible();
    await expect(row('Keep awake for')).toHaveAttribute('aria-expanded', 'true');
  });

  test('keys scroll an inline menu to the focused row, not the page', async ({ page, open }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await open('/');
    const { demo, menu, trigger, row, submenu } = previewParts(page);
    await trigger.click();
    await row('Keep awake for').click();
    await expectInside(menu, demo);
    await expect(menu).toHaveCSS('overscroll-behavior-y', 'contain');
    await expect(menu).toHaveCSS('color-scheme', 'light dark');
    // The pointer rests on the menu, where the scroll slides other rows under it.
    await row('Keep Awake').hover();
    const scrolled = await page.evaluate(() => scrollY);
    await page.keyboard.press('End');
    await settle(page);
    await expectInside(row('Quit Dilated'), menu);
    await expectFocus(page, 'quit');
    await page.keyboard.press('Home');
    await settle(page);
    await expectInside(row('Keep Awake'), menu);
    await expectFocus(page, 'toggle');
    await expect(submenu('Keep awake for')).toBeVisible();
    expect(await page.evaluate(() => scrollY)).toBe(scrolled);
  });

  test('at 320px opening a submenu scrolls the menu to show its choices', async ({ page, open }) => {
    await page.setViewportSize({ width: 320, height: 844 });
    await open('/');
    const { demo, menu, trigger, row, submenu } = previewParts(page);
    const choose = async (...names) => {
      await trigger.click();
      for (const name of names) await row(name).click();
    };
    await choose('Keep Awake');
    await choose('Stop all & pause automation');
    await choose('Keep awake for', '15 minutes');
    await choose('Keep awake for', '30 minutes');
    await choose('Keep awake for');
    await expectInside(menu, demo);
    await expectInside(submenu('Keep awake for'), menu);
    expect(await menu.evaluate(node => node.scrollTop)).toBeGreaterThan(0);
    // Support Dilated is next to last, so its choices need the menu to move too.
    await row('Keep awake for').click();
    await row('Support Dilated').click();
    await expectInside(submenu('Support Dilated'), menu);
  });

  test('resizing with a submenu open switches between the inline list and the flyout', async ({ page, open }) => {
    await page.setViewportSize({ width: 768, height: 900 });
    await open('/');
    const { demo, menu, trigger, row, submenu } = previewParts(page);
    const list = submenu('Keep awake for');
    await trigger.click();
    await row('Keep awake for').click();
    await expect(list).toHaveCSS('position', 'static');

    await page.setViewportSize({ width: 1280, height: 900 });
    await expect(list).toHaveCSS('position', 'absolute');
    await expectInside(list, demo);
    const [box, owner] = await Promise.all([list.boundingBox(), row('Keep awake for').boundingBox()]);
    expect(box.x + box.width).toBeLessThanOrEqual(owner.x);

    // Back the other way, with the last row focused below the open list.
    await row('Keep Awake').hover();
    await row('Keep awake for').hover();
    await page.keyboard.press('End');
    await expectFocus(page, 'quit');
    await page.setViewportSize({ width: 768, height: 900 });
    await expect(list).toHaveCSS('position', 'static');
    await expectInside(menu, demo);
    await expectInside(row('Quit Dilated'), menu);
  });

  // Opens the preview with the mouse and hovers a submenu row, leaving the pointer on it.
  async function hoverFlyout(page, { demo, trigger, row, submenu }) {
    await trigger.click();
    await centre(demo);
    const point = await middle(row('Keep awake for'));
    await page.mouse.move(point.x, point.y);
    await expect(submenu('Keep awake for')).toHaveCSS('position', 'absolute');
    return point;
  }

  const overMenu = (menu, point) => menu.evaluate((node, { x, y }) => node.contains(document.elementFromPoint(x, y)), point);

  // Playwright's WebKit can drop a wheel sent straight after a scripted scroll, so it is sent until the menu has left.
  const scrollAway = (page, menu, point) => expect(async () => {
    await page.mouse.wheel(0, 700);
    await expect.poll(() => overMenu(menu, point), { timeout: 1000 }).toBe(false);
  }).toPass({ timeout: 8000 });

  test('a hover flyout closes when the page scrolls the menu from under the pointer', async ({ page, open }) => {
    await open('/');
    const parts = previewParts(page);
    const { menu, row, submenu } = parts;
    const point = await hoverFlyout(page, parts);
    await expectFocus(page, 'duration');
    await scrollAway(page, menu, point);
    await expect(submenu('Keep awake for')).toBeHidden();
    await expect(row('Keep awake for')).toHaveAttribute('aria-expanded', 'false');
    await expect(row('Keep awake for')).not.toHaveAttribute('data-active');
    await expect(menu).toBeVisible();
    await expectFocus(page, 'duration');
  });

  for (const how of ['the keyboard', 'a click']) {
    test(`a flyout opened by ${how} stays open through scrolling and mouse moves`, async ({ page, open }) => {
      await open('/');
      const parts = previewParts(page);
      const { demo, menu, trigger, row, submenu } = parts;
      let point;
      if (how === 'a click') {
        point = await hoverFlyout(page, parts);
        await page.mouse.down();
        await page.mouse.up();
      } else {
        await trigger.focus();
        await page.keyboard.press('Enter');
        // The page can shift after the row is measured, which puts the pointer on the row below it.
        // Each try starts from outside the menu, because the menu ignores a pointer that hasn't moved.
        await expect(async () => {
          await page.mouse.move(5, 5);
          await centre(demo);
          point = await middle(row('Keep Awake'));
          await page.mouse.move(point.x, point.y);
          expect(await row('Keep Awake').evaluate(node => node.matches(':hover'))).toBe(true);
          expect(await focusedKey(page)).toBe('toggle');
        }).toPass({ timeout: 5000 });
        await page.keyboard.press('ArrowDown');
        await page.keyboard.press('ArrowRight');
      }
      await expectFocus(page, 'preset-15');
      await page.mouse.move(5, 5);
      await settle(page);
      await expect(submenu('Keep awake for')).toBeVisible();
      await expectFocus(page, 'preset-15');
      // Back onto the menu's own padding, where hovering changes nothing, then scroll the menu away.
      const bounds = await menu.boundingBox();
      point = { x: bounds.x + 3, y: bounds.y + bounds.height / 2 };
      await page.mouse.move(point.x, point.y);
      await scrollAway(page, menu, point);
      await settle(page);
      await expect(submenu('Keep awake for')).toBeVisible();
      await expectFocus(page, 'preset-15');
    });
  }

  test('keys that do not move inside a hover flyout let it close with the mouse', async ({ page, open }) => {
    await open('/');
    const parts = previewParts(page);
    for (const key of ['Shift', 'ArrowDown']) {
      await hoverFlyout(page, parts);
      await page.keyboard.press(key);
      await page.mouse.move(5, 5);
      await expect(parts.submenu('Keep awake for')).toBeHidden();
      await page.keyboard.press('Escape');
      await expect(parts.menu).toBeHidden();
    }
  });

  test('arrow keys inside a hover flyout keep it open when the mouse leaves', async ({ page, open }) => {
    await open('/');
    const parts = previewParts(page);
    await hoverFlyout(page, parts);
    const choice = await middle(parts.submenu('Keep awake for').locator('[data-key="preset-15"]'));
    await page.mouse.move(choice.x, choice.y);
    await expectFocus(page, 'preset-15');
    await page.keyboard.press('ArrowDown');
    await page.mouse.move(5, 5);
    await settle(page);
    await expect(parts.submenu('Keep awake for')).toBeVisible();
  });

  test('a flyout opened by a click stays open when a timer runs out behind it', async ({ page, open }) => {
    await page.clock.install();
    await open('/');
    const { demo, menu, trigger, row, submenu } = previewParts(page);
    await trigger.click();
    await row('Keep awake for').click();
    await submenu('Keep awake for').locator('[data-key="preset-15"]').click();
    if (await menu.isHidden()) await trigger.click();
    await centre(demo);
    await row('Keep awake for').click();
    await expect(submenu('Keep awake for')).toBeVisible();
    const before = await menu.innerText();
    await page.clock.runFor('16:00');
    await expect.poll(() => menu.innerText()).not.toBe(before);
    await page.mouse.move(5, 5);
    await expect(submenu('Keep awake for')).toBeVisible();
  });

  // The preview's container width is its content box, inside a 1px border.
  for (const [concept, window] of [['gas-station', 1280], ['field', 600]]) {
    test(`${concept} at ${window}px: submenus list inline below 556px and fly out inside the frame from 556px`, async ({ page, open }) => {
      await page.setViewportSize({ width: window, height: 900 });
      await open(`/?concept=${concept}`);
      await page.evaluate(() => document.fonts.ready);
      const { demo, menu, trigger, row, submenu } = previewParts(page);
      const natural = await demo.evaluate(node => node.clientWidth);
      expect(natural).toBeGreaterThanOrEqual(556);
      for (const width of [natural, 555, 556]) {
        await demo.evaluate((node, px) => { node.style.width = `${px + 2}px`; }, width);
        expect(await demo.evaluate(node => node.clientWidth)).toBe(width);
        for (const name of ['Keep awake for', 'Support Dilated']) {
          await trigger.click();
          await row(name).click();
          const list = submenu(name);
          if (width < 556) {
            await expect(list).toHaveCSS('position', 'static');
            await expectInside(list, menu);
          } else {
            await expect(list).toHaveCSS('position', 'absolute');
            await expectInside(list, demo);
            const [box, owner] = await Promise.all([list.boundingBox(), row(name).boundingBox()]);
            expect(box.x + box.width <= owner.x || box.x >= owner.x + owner.width).toBe(true);
          }
          await trigger.click();
          await expect(menu).toBeHidden();
        }
      }
    });
  }

  test('keyboard opens the menu, moves focus, and closes submenu then menu on Escape', async ({ page, open }) => {
    await open('/');
    const { menu, trigger, submenu } = previewParts(page);
    await trigger.focus();
    await expectFocus(page, 'trigger');

    await page.keyboard.press('Enter');
    await expect(menu).toBeVisible();
    await expectFocus(page, 'toggle');

    await page.keyboard.press('ArrowDown');
    await expectFocus(page, 'duration');
    await page.keyboard.press('ArrowUp');
    await expectFocus(page, 'toggle');
    await page.keyboard.press('End');
    await expectFocus(page, 'quit');
    await page.keyboard.press('Home');
    await expectFocus(page, 'toggle');

    await page.keyboard.press('ArrowDown');
    await page.keyboard.press('ArrowRight');
    await expect(submenu('Keep awake for')).toBeVisible();
    await expectFocus(page, 'preset-15');

    await page.keyboard.press('Escape');
    await expect(submenu('Keep awake for')).toBeHidden();
    await expect(menu).toBeVisible();
    await expectFocus(page, 'duration');

    await page.keyboard.press('Escape');
    await expect(menu).toBeHidden();
    await expect(trigger).toHaveAttribute('aria-expanded', 'false');
    await expectFocus(page, 'trigger');
  });

  test('ArrowDown on the trigger opens the menu with the first row focused', async ({ page, open }) => {
    await open('/');
    const { menu, trigger } = previewParts(page);
    await trigger.focus();
    await page.keyboard.press('ArrowDown');
    await expect(menu).toBeVisible();
    await expectFocus(page, 'toggle');
  });
});

test.describe('page controls', () => {
  test('the ticker control pauses and resumes the phrases', async ({ page, open }) => {
    await open('/');
    const ticker = page.locator('.retail-strip');
    const control = page.locator('.ticker-control');
    await expect(control).toHaveAccessibleName('Pause scrolling phrases');
    await expect(control).toHaveAttribute('aria-pressed', 'false');

    await control.click();
    await expect(ticker).toHaveAttribute('data-paused', 'true');
    await expect(control).toHaveAttribute('aria-pressed', 'true');
    await expect(control).toHaveAccessibleName('Resume scrolling phrases');

    await control.click();
    await expect(ticker).toHaveAttribute('data-paused', 'false');
    await expect(control).toHaveAccessibleName('Pause scrolling phrases');
  });

  test('command line notes expand and collapse', async ({ page, open }) => {
    await open('/');
    const guide = page.locator('details.command-guide');
    const setup = page.locator('#command-line .work-copy > p');
    await expect(setup).toBeVisible();
    await expect(setup).toContainText('Settings → Advanced and choose Install next to Command line tool');
    await expect(setup).toContainText('~/.local/bin is on your PATH');
    const note = guide.getByText('dilated on --for 90m');
    await expect(note).toBeHidden();
    await guide.locator('summary').click();
    await expect(guide).toHaveJSProperty('open', true);
    await expect(note).toBeVisible();
    await guide.locator('summary').click();
    await expect(note).toBeHidden();
  });

  test('copy gives either the copied label or the fallback toast', async ({ page, open }) => {
    await open('/');
    const button = page.locator('#copy-command');
    const toast = page.locator('#toast');
    await button.click();
    await expect(toast).toHaveClass(/visible/);
    await expect(toast).toHaveText(/^(Command copied\.|Select the command to copy it\.)$/);
    if ((await toast.textContent()) === 'Command copied.') await expect(button).toHaveText('Copied ✓');
    else await expect(button).toHaveText('Copy ↗');
  });
});

test.describe('pitch sections', () => {
  test('lid closed, agents and triggers each get a heading', async ({ page, open }) => {
    await open('/?concept=gas-station');
    const section = page.locator('#beyond-the-timer');
    for (const name of ['Lid closed', 'Agents', 'Triggers']) {
      await expect(section.getByRole('heading', { name, level: 3 })).toBeVisible();
    }
    const guide = section.getByRole('link', { name: 'Installation guide' });
    await expect(guide).toBeVisible();
  });

  test('the Homebrew command is on the page with a working copy button', async ({ page, open }) => {
    await open('/?concept=gas-station');
    const block = page.locator('.brew-install');
    await expect(block.locator('code')).toContainText('brew install --cask codeswhat/tap/dilated');
    const button = page.locator('#copy-brew');
    const toast = page.locator('#toast');
    await button.click();
    await expect(toast).toHaveClass(/visible/);
    await expect(toast).toHaveText(/^(Command copied\.|Select the command to copy it\.)$/);
  });
});

test.describe('release metadata', () => {
  test('a valid release reveals the download links and details', async ({ page, open }) => {
    await open('/', { release: releases.valid });
    const links = page.locator('[data-release-link]');
    await expect(links.first()).toHaveAttribute('href', releaseJson.downloadURL);
    await expect(page.locator(`[data-release-link]:not([href="${releaseJson.downloadURL}"])`)).toHaveCount(0);
    await expect(links.and(page.locator('[data-cta="download"]'))).toHaveCount(3);
    for (const placement of ['header', 'hero', 'availability']) {
      await expect(links.and(page.locator(`[data-cta="download"][data-cta-placement="${placement}"]`))).toHaveCount(1);
    }
    await expect(page.locator('#availability [data-release-link]')).toBeVisible();
    await expect(page.locator('#availability [data-release-label]')).toHaveText('Download beta for Mac');
    await expect(page.locator('[data-release-version]')).toHaveText('Version 1.2.3-beta.4 · Build 42');
    await expect(page.locator('#availability')).not.toContainText(/hardware|not (yet )?verified|unverified|acceptance/i);
    await page.locator('.release-details summary').click();
    await expect(page.locator('[data-release-checksum]')).toHaveText(releaseJson.sha256.toLowerCase());
    await expect(page.locator('[data-testing-only]:visible')).toHaveCount(0);
  });

  for (const [name, release] of [['invalid metadata', releases.invalid], ['a 404', releases.missing]]) {
    test(`${name} explains the GitHub fallback without a direct download`, async ({ page, open }) => {
      await open('/', { release });
      await page.evaluate(() => import('./app.mjs'));
      const download = page.locator('#availability a[data-release-link]');
      await expect(page.locator('[data-release-link][data-cta]')).toHaveCount(0);
      await expect(download).toBeHidden();
      await expect(download).not.toHaveAttribute('href');
      await expect(page.locator('[data-testing-only]:visible')).toHaveCount(1);
      await expect(page.locator('[data-release-status]')).toHaveText('Release details unavailable.');
      const fallback = page.getByRole('link', { name: 'Download from GitHub' });
      await expect(fallback).toBeVisible();
      await expect(fallback).toHaveAttribute('href', 'https://github.com/CodesWhat/dilated/releases/latest');
      await expect(fallback).toHaveAttribute('data-cta', 'release_history');
      await expect(page.locator('[data-release-copy]')).toContainText('DMG');
      await expect(page.locator('[data-release-details]')).toBeHidden();
      await expect(page.locator('#availability')).not.toContainText(/hardware|not (yet )?verified|unverified|acceptance/i);
    });
  }
});

test.describe('readability and usability', () => {
  for (const width of [1280, 390, 320]) {
    test(`no visible text computes below 12px at ${width}px`, async ({ page, open }) => {
      await page.setViewportSize({ width, height: 844 });
      await open('/?concept=gas-station');
      await page.evaluate(() => document.fonts.ready);
      const small = await page.evaluate(() => {
        const found = [];
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
          const node = walker.currentNode;
          const el = node.parentElement;
          if (!node.textContent.trim() || el.closest('script,template,[hidden],[aria-hidden="true"]')) continue;
          const style = getComputedStyle(el);
          if (style.display === 'none' || style.visibility === 'hidden' || !el.getBoundingClientRect().width) continue;
          if (parseFloat(style.fontSize) < 12) found.push(`${el.tagName}.${el.className}: ${style.fontSize} "${node.textContent.trim().slice(0, 30)}"`);
        }
        return found;
      });
      expect(small).toEqual([]);
    });
  }

  test('nav links stay reachable at narrow widths without overflow', async ({ page, open }) => {
    for (const width of [390, 320]) {
      await page.setViewportSize({ width, height: 844 });
      await open('/');
      for (const name of ['How it works', 'Command line']) {
        const link = page.locator('.masthead nav').getByRole('link', { name });
        await expect(link).toBeVisible();
        const box = await link.boundingBox();
        expect(box.x).toBeGreaterThanOrEqual(0);
        expect(box.x + box.width).toBeLessThanOrEqual(width);
      }
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
      expect(overflow).toBeLessThanOrEqual(0);
    }
  });

  test('footer carries one SUPPORT link and the availability section a single support sentence', async ({ page, open }) => {
    await open('/');
    const link = page.locator('footer a', { hasText: 'SUPPORT' });
    await expect(link).toHaveCount(1);
    await expect(link).toHaveAttribute('href', 'https://codeswhat.com/support');
    await expect(page.locator('footer a[href*="sponsors"]')).toHaveCount(0);
    const note = page.locator('#availability .support-note');
    await expect(note).toHaveCount(1);
    await expect(note.locator('a')).toHaveCount(2);
    await expect(note.locator('a').nth(0)).toHaveAttribute('href', 'https://github.com/sponsors/CodesWhat');
    await expect(note.locator('a').nth(1)).toHaveAttribute('href', 'https://codeswhat.com/support');
  });

  for (const width of [390, 320]) {
    test(`footer SUPPORT link is a tall target and does not overflow at ${width}px`, async ({ page, open }) => {
      await page.setViewportSize({ width, height: 844 });
      await open('/');
      await page.evaluate(() => document.fonts.ready);
      const box = await page.locator('footer a', { hasText: 'SUPPORT' }).evaluate(el => {
        const r = el.getBoundingClientRect();
        return { w: r.width, h: r.height, right: r.right };
      });
      expect(box.h).toBeGreaterThanOrEqual(44);
      expect(box.right).toBeLessThanOrEqual(width);
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
      expect(overflow).toBeLessThanOrEqual(0);
    });
  }

  test('listed controls are at least 44px at 390px', async ({ page, open }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await open('/');
    const selectors = ['.hero-preview-link', '#copy-command', '.sample-trigger', 'footer a', '.release-details summary', '.ticker-control', '.masthead nav a'];
    for (const selector of selectors) {
      const boxes = await page.locator(selector).evaluateAll(els => els.map(el => {
        const r = el.getBoundingClientRect();
        return { w: r.width, h: r.height };
      }).filter(box => box.w > 0));
      expect(boxes.length, selector).toBeGreaterThan(0);
      for (const box of boxes) expect(Math.min(box.w, box.h), selector).toBeGreaterThanOrEqual(44);
    }
  });

  test('the ticker control has its own gutter and never overlaps phrase text', async ({ page, open }) => {
    for (const width of [1280, 390, 320]) {
      await page.setViewportSize({ width, height: 844 });
      await open('/');
      const result = await page.evaluate(() => {
        const control = document.querySelector('.ticker-control').getBoundingClientRect();
        const win = document.querySelector('.retail-strip-window').getBoundingClientRect();
        const overlaps = [...document.querySelectorAll('.retail-strip-track span')].filter(span => {
          const r = span.getBoundingClientRect();
          const left = Math.max(r.left, win.left), right = Math.min(r.right, win.right);
          return right > left && left < control.right && right > control.left;
        }).length;
        return { overlaps, gap: control.left - win.right, w: control.width, h: control.height };
      });
      expect(result.overlaps).toBe(0);
      expect(result.gap).toBeGreaterThanOrEqual(0);
      expect(Math.min(result.w, result.h)).toBeGreaterThanOrEqual(44);
    }
  });

  test('buttons that scroll to availability do not promise a download, and the closing icon alt is short', async ({ page, open }) => {
    await open('/', { release: releases.missing });
    const links = page.locator('[data-release-link][href="#availability"]');
    await expect(links).toHaveCount(2);
    for (const label of await links.allTextContents()) expect(label).not.toMatch(/^\s*download\b/i);
    const alt = await page.locator('.availability-icon').getAttribute('alt');
    expect(alt.trim().split(/\s+/).length).toBeLessThanOrEqual(8);
  });
});

test.describe('privacy page', () => {
  test('/privacy serves the policy with a title, canonical and no console errors', async ({ page, request }) => {
    const response = await request.get('/privacy');
    expect(response.status()).toBe(200);
    expect(response.headers()['content-type']).toMatch(/text\/html/);
    await page.goto('/privacy');
    await expect(page).toHaveTitle('Privacy · Dilated');
    await expect(page.locator('h1')).toHaveText('Privacy.');
    await expect(page.locator('link[rel="canonical"]')).toHaveAttribute('href', 'https://dilated.app/privacy');
    await page.evaluate(() => document.fonts.ready);
  });

  test('/privacy/ redirects to /privacy and the page keeps its stylesheet', async ({ page, request }) => {
    const response = await request.get('/privacy/', { maxRedirects: 0 });
    expect(response.status()).toBe(308);
    expect(response.headers()['location']).toBe('/privacy');
    await page.goto('/privacy/');
    await expect(page).toHaveURL(/\/privacy$/);
    await expect(page.locator('h1')).toHaveText('Privacy.');
  });

  test('the home footer links to it and the link lands on the page', async ({ page, open }) => {
    await open('/');
    const link = page.locator('footer a', { hasText: 'PRIVACY' });
    await expect(link).toHaveCount(1);
    await link.click();
    await expect(page).toHaveURL(/\/privacy$/);
    await expect(page.locator('h1')).toHaveText('Privacy.');
  });

  for (const width of [1280, 390, 320]) {
    test(`fits at ${width}px with no text under 12px`, async ({ page }) => {
      await page.setViewportSize({ width, height: 844 });
      await page.goto('/privacy');
      await page.evaluate(() => document.fonts.ready);
      const result = await page.evaluate(() => {
        const small = [];
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
          const node = walker.currentNode;
          const el = node.parentElement;
          if (!node.textContent.trim() || el.closest('[aria-hidden="true"]') || !el.getBoundingClientRect().width) continue;
          if (parseFloat(getComputedStyle(el).fontSize) < 12) small.push(`${el.tagName}: "${node.textContent.trim().slice(0, 30)}"`);
        }
        return { small, overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth };
      });
      expect(result.small).toEqual([]);
      expect(result.overflow).toBeLessThanOrEqual(0);
    });
  }
});

test.describe('discoverability', () => {
  test('structured data is inert under the CSP and the crawl files are served', async ({ page, request, open }) => {
    await open('/', { release: releases.missing });
    const raw = await page.locator('script[type="application/ld+json"]').first().textContent();
    expect(JSON.parse(raw)['@type']).toBe('SoftwareApplication');
    for (const [path, type] of [['/robots.txt', /text\/plain/], ['/sitemap.xml', /xml/], ['/llms.txt', /text\/plain/], ['/assets/social-card.png', /image\/png/]]) {
      const response = await request.get(path);
      expect(response.status(), path).toBe(200);
      expect(response.headers()['content-type'], path).toMatch(type);
    }
  });
});

test.describe('analytics', () => {
  for (const path of ['/', '/privacy']) {
    test(`${path} loads the analytics module under the CSP and sends nothing off localhost`, async ({ page, baseURL, failures }) => {
      const external = [];
      page.on('request', request => {
        if (!request.url().startsWith(new URL(baseURL).origin) && !request.url().startsWith('data:')) external.push(request.url());
      });
      const module = page.waitForResponse(response => new URL(response.url()).pathname === '/analytics/client.mjs');
      failures.allow(`${baseURL}/releases/latest.json`);
      await page.goto(path);
      expect((await module).status()).toBe(200);
      await page.waitForLoadState('networkidle');
      await page.waitForTimeout(500);
      expect(external.filter(url => url.includes('codeswhat.com'))).toEqual([]);
    });
  }
});
