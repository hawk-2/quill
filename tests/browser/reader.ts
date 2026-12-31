import { chromium } from "playwright-core";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";
const root = await mkdtemp(join(tmpdir(), "quill-ui-"));
const port = () =>
  Bun.serve({ port: 0, hostname: "127.0.0.1", fetch: () => new Response() });
const a = port(),
  b = port();
const env = {
  PORT: String(a.port),
  WEB_PORT: String(b.port),
  QUILL_LOCAL_DIR: root,
};
await a.stop(true);
await b.stop(true);
const api = Bun.spawn(["./zig-out/bin/quill-local"], { env });
const web = Bun.spawn([process.execPath, "web/dev.ts"], { env });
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
    await page
      .locator("article")
      .getByText("Show why", { exact: false })
      .waitFor();
    await page.locator("[name=query]").fill("page 7 problem 1");
    await button("Find").click();
    await button("Match 1").waitFor();
    const passage = page.locator('span[data-node$="000006"]');
    await passage.waitFor();
    await passage.evaluate((el) => {
      const range = document.createRange();
      const text = Array.from(el.childNodes).find((n) => n.nodeType === 3)!;
      range.selectNodeContents(text);
      window.getSelection()!.removeAllRanges();
      window.getSelection()!.addRange(range);
    });
    await button("Add note").click();
    await page.locator("textarea").fill("Study this passage");
    await button("Save").click();
    await page.getByText("Study this passage").waitFor();
    await page.setViewportSize({ width: 375, height: 800 });
    assert(
      await page.evaluate(
        () => document.documentElement.scrollWidth <= innerWidth,
      ),
    );
    await button("Delete").click();
    await page.getByText("Study this passage").waitFor({ state: "detached" });
    await button("Sign out").click();
    await button("Open library").waitFor();
    assert.equal(await page.locator("quill-reader").count(), 0);
    assert.deepEqual(errors, []);
    console.log("Local library browser checks passed");
  } finally {
    await browser.close();
  }
} finally {
  api.kill();
  web.kill();
  await Promise.all([api.exited, web.exited]);
  await rm(root, { recursive: true, force: true });
}
