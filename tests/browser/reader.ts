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
    // A synthetic transport isolates display policy from PDF ingestion.
    const pdf = await Bun.file("tests/integration/quill.pdf").bytes();
    const originalTag = '"fixture"';
    let requests = 0;
    let changed = false;
    await page.route("**/v1/documents?*", async (route) => {
      await route.fulfill({
        json: {
          items: [
            {
              document: "01900000000070008000000000000001",
              revision: "01900000000070008000000000000017",
              title: "Synthetic PDF",
              verification: "unreviewed",
              original_available: true,
              requires_original: true,
            },
          ],
          next: null,
        },
      });
    });
    await page.route("**/original", async (route) => {
      const headers = route.request().headers();
      assert(headers.authorization?.startsWith("Bearer "));
      if (requests++) assert.equal(headers["if-match"], originalTag);
      const match = /^bytes=(\d+)-(\d+)$/.exec(headers.range!);
      assert(match);
      const start = Number(match[1]),
        end = Number(match[2]);
      assert(end < pdf.length);
      await route.fulfill({
        status: 206,
        headers: {
          "Content-Type": "application/pdf",
          "Content-Range": "bytes " + start + "-" + end + "/" + pdf.length,
          ETag: changed && requests > 1 ? '"changed"' : originalTag,
        },
        body: Buffer.from(pdf.slice(start, end + 1)),
      });
    });
    await button("Refresh library").click();
    await button("Synthetic PDF").click();
    const canvas = page.locator("quill-original canvas");
    await canvas.waitFor();
    assert(requests >= 2);
    assert.equal(await page.locator("quill-reader").count(), 0);
    assert(
      await canvas.evaluate((el: HTMLCanvasElement) =>
        el
          .getContext("2d")!
          .getImageData(0, 0, el.width, el.height)
          .data.some((x, i) => i % 4 === 0 && x < 100),
      ),
    );
    // Link a single synthetic match to physical page zero. Descendants
    // have no independent source mapping and must stay hidden.
    await page.route("**/search", async (route) =>
      route.fulfill({
        json: {
          requires_original: true,
          matches: [
            { node: "01900000000070008000000000000006", source_ordinal: 0 },
            { node: "01900000000070008000000000000007", source_ordinal: null },
          ],
        },
      }),
    );
    await page.locator("[name=query]").fill("page 7 problem 1");
    await button("Find").click();
    await page.locator("quill-reader").getByText("Show why").waitFor();
    assert.equal(await page.locator("quill-reader [data-node]").count(), 1);
    assert(await canvas.isVisible());
    await button("Match 2").click();
    await page
      .getByText("No verified source page available for this match.")
      .waitFor();
    assert.equal(await page.locator("quill-reader").count(), 0);
    changed = true;
    requests = 0;
    await button("Synthetic PDF").click();
    await page.getByRole("alert").waitFor();
    assert(requests >= 2);
    assert.equal(await canvas.count(), 0);
    assert.equal(await page.locator("quill-reader").count(), 0);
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
