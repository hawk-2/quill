// Only the repository-owned synthetic fixture is accepted. Measure a fresh
// process per conversion without Docker build and container startup time.
import { mkdtempSync, rmSync, copyFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const stage = mkdtempSync(join(tmpdir(), "quill-bench-"));
try {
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
  if (!job.success) throw new Error(job.stderr.toString());
  writeFileSync(join(stage, "job.pb"), job.stdout);
  copyFileSync("tests/integration/roman.pdf", join(stage, "source"));
  const cmd = [resolve("zig-out/bin/quill-ingest")];
  let expected: Buffer | undefined;
  const rows = ["iteration,elapsed_ns,bytes,peak_rss_bytes"];
  for (let i = 0; i <= 100; i++) {
    const start = Bun.nanoseconds();
    const draft = Bun.spawnSync({ cmd, cwd: stage, env: {} });
    const elapsed = Bun.nanoseconds() - start;
    if (!draft.success) throw new Error(draft.stderr.toString());
    if (!expected) expected = draft.stdout;
    if (!expected.equals(draft.stdout) || !expected.length)
      throw new Error("inconsistent draft");
    rows.push(
      [i, elapsed, draft.stdout.length, draft.resourceUsage?.maxRSS ?? ""].join(
        ",",
      ),
    );
  }
  writeFileSync(join(stage, "draft"), expected!);
  const check = Bun.spawnSync({
    cmd: [resolve("zig-out/bin/quilldoc"), "validate", join(stage, "draft")],
  });
  if (!check.success) throw new Error(check.stderr.toString());
  console.log(rows.join("\n"));
} finally {
  rmSync(stage, { recursive: true, force: true });
}
