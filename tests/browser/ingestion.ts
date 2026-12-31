import { library } from "./library";
import assert from "node:assert/strict";
import { join, resolve } from "node:path";

// The direct worker invocation accepts only this repository-owned fixture.
async function prepare(root: string) {
  const job = Bun.spawnSync({
    cmd: [
      "protoc",
      "-I",
      "proto",
      "--encode=quill.v1.IngestDraft",
      "proto/artifact.proto",
    ],
    stdin: await Bun.file("tests/integration/roman.textproto").bytes(),
  });
  assert(job.success, job.stderr.toString());
  await Bun.write(join(root, "job.pb"), job.stdout);
  await Bun.write(
    join(root, "source"),
    Bun.file("tests/integration/roman.pdf"),
  );
  const result = Bun.spawnSync({
    cmd: [resolve("zig-out/bin/quill-ingest")],
    cwd: root,
    env: {},
  });
  assert(result.success, result.stderr.toString());
  const draft = join(root, "roman.quilldoc");
  await Bun.write(draft, result.stdout);
  const check = Bun.spawnSync({
    cmd: ["./zig-out/bin/quilldoc", "validate", draft],
  });
  assert(check.success, check.stderr.toString());
  await Bun.write(
    join(root, "catalog.json"),
    JSON.stringify([
      { file: "roman.quilldoc", original: "source", original_display: true },
    ]),
  );
}
await library(async (page, button) => {
  const canvas = page.locator("quill-original canvas");
  await canvas.waitFor();
  assert.equal(await canvas.getAttribute("aria-label"), "Original PDF page 1");
  assert.equal(await page.locator("quill-reader").count(), 0);
  await page.locator("[name=query]").fill("page iv");
  await page.locator("[name=namespace]").fill("front");
  const response = page.waitForResponse((r) => r.url().endsWith("/search"));
  await button("Find").click();
  const result = await response;
  assert.equal(result.status(), 200);
  const body = await result.json();
  assert.equal(body.requires_original, true);
  assert.deepEqual(
    body.matches.map((hit: { source_ordinal: number }) => hit.source_ordinal),
    [0, 0],
  );
  await page.locator("quill-reader").getByText("Page iv").waitFor();
  await button("Match 2").click();
  await page.locator("quill-reader").getByText("Quill").waitFor();
  assert(await canvas.isVisible());
  const original = await canvas.boundingBox();
  const passage = await page.locator(".passage").boundingBox();
  assert(original && passage && original.x + original.width <= passage.x);
  const denied = await page.request.get(
    result.url().replace(/\/search$/, "/original"),
    { headers: { Range: "bytes=0-127" } },
  );
  assert.equal(denied.status(), 401);
  await denied.dispose();
  await page.setViewportSize({ width: 375, height: 800 });
  assert(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  );
  const bounds = await canvas.boundingBox();
  const stacked = await page.locator(".passage").boundingBox();
  assert(bounds && stacked && bounds.y + bounds.height <= stacked.y);
  assert(
    bounds &&
      bounds.width > 0 &&
      bounds.x >= 0 &&
      bounds.x + bounds.width <= 375,
  );
  assert(await page.locator("quill-reader").getByText("Quill").isVisible());
}, prepare);
console.log(
  "PDFium to authenticated local original and semantic comparison passed",
);
