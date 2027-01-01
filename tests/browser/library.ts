import { chromium } from "playwright-core";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";
import type { Page, Locator } from "playwright-core";
export async function library(
  check: (page: Page, button: (name: string) => Locator) => Promise<void>,
  prepare?: (root: string) => Promise<void>,
) {
  const root = await mkdtemp(join(tmpdir(), "quill-ui-"));
  try {
    await prepare?.(root);
    const port = () =>
      Bun.serve({
        port: 0,
        hostname: "127.0.0.1",
        fetch: () => new Response(),
      });
    const a = port(),
      b = port();
    const env = {
      PORT: String(a.port),
      WEB_PORT: String(b.port),
      QUILL_LOCAL_DIR: root,
    };
    await a.stop(true);
    await b.stop(true);
    const web = Bun.spawn([process.execPath, "web/dev.ts", "--local"], { env });
    try {
      const browser = await chromium.launch({
        executablePath: Bun.env.CHROMIUM || "/usr/bin/chromium",
        headless: true,
      });
      try {
        const page = await browser.newPage();
        page.setDefaultTimeout(5000);
        const errors: string[] = [];
        page.on("pageerror", (e) => errors.push(e.message));
        await page.goto("http://127.0.0.1:" + env.WEB_PORT);
        const button = (name: string) => page.getByRole("button", { name });
        await page
          .locator("[name=key]")
          .fill((await Bun.file(join(root, ".token")).text()).trim());
        await button("Open library").click();
        await page.locator("nav button").first().click();
        await check(page, button);
        await button("Sign out").click();
        await button("Open library").waitFor();
        assert.equal(await page.locator("quill-reader").count(), 0);
        assert.deepEqual(errors, []);
      } finally {
        await browser.close();
      }
    } finally {
      web.kill();
      assert.equal(await web.exited, 0);
      const probe = Bun.serve({
        hostname: "127.0.0.1",
        port: Number(env.PORT),
        fetch: () => new Response(),
      });
      await probe.stop(true);
    }
  } finally {
    await rm(root, { recursive: true, force: true });
  }
}
