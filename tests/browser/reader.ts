import { library } from "./library";
import assert from "node:assert/strict";
await library(async (page, button) => {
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
  await page.waitForFunction(
    () => CSS.highlights.get("quill-passage")?.size === 1,
  );
  assert.equal(
    await page.evaluate(() =>
      String([...CSS.highlights.get("quill-passage")!][0]),
    ),
    "Show why",
  );
  await page.setViewportSize({ width: 375, height: 800 });
  assert(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  );
  await button("Delete").click();
  await page.getByText("Study this passage").waitFor({ state: "detached" });
  await page.waitForFunction(() => !CSS.highlights.has("quill-passage"));
  const panel = page.locator("quill-solutions").first();
  await panel.getByText("Solutions", { exact: true }).click();
  await panel.getByText("Private solutions").click();
  await panel.getByText("Write solution").click();
  await panel.getByLabel("Step 1").fill("Count A");
  await panel.getByLabel("Justification 1").fill("A contributes one");
  await panel.getByText("Add step").click();
  await panel.getByLabel("Step 2").fill("Add B");
  await panel.getByLabel("Justification 2").fill("B contributes one");
  await panel.getByLabel("Final answer").fill("Two parts");
  await panel.getByLabel("Optional hint").fill("Look at the labels");
  await panel.getByText("Save private solution").click();
  await panel.getByText(/Solution saved/).waitFor();
  await panel.getByText("Private solutions").click();
  await panel.getByText(/community · unreviewed/).waitFor();
  await panel.getByText("Hint", { exact: true }).click();
  await panel.getByText("Look at the labels").waitFor();
  await panel.getByText("Show reasoning and answer").click();
  await panel.getByText("A contributes one").waitFor();
  await panel.getByText("B contributes one").waitFor();
  await panel.getByText(/Two parts/).waitFor();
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
});
console.log("Local library browser checks passed");
