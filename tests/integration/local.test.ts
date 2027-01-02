import { expect, test } from "bun:test";
import { mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { QuillDoc } from "../../web/packages/quilldoc";
import { httpSource } from "../../web/packages/quilldoc/http";

const document = "01900000000070008000000000000001";
const revision = "01900000000070008000000000000017";

test("local catalog, authorized WASM reads and persistent operator jobs without GCP", async () => {
  const root = mkdtempSync(join(tmpdir(), "quill-"));
  const tokenFile = join(root, ".token");
  const listener = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    fetch: () => new Response(),
  });
  const port = String(listener.port);
  await listener.stop(true);
  const api = "http://127.0.0.1:" + port + "/v1";
  const spawn = () =>
    Bun.spawn([resolve("zig-out/bin/quill-local")], {
      env: { QUILL_LOCAL_DIR: root, PORT: port, K_SERVICE: "ignored" },
      stderr: "pipe",
    });
  const hash = Array(32).fill(1);
  let token = "";
  try {
    await Bun.write(
      join(root, "jobs.json"),
      JSON.stringify([
        {
          max_attempts: 2,
          input: {
            document: [...Buffer.from(document, "hex")],
            revision: [...Buffer.from(revision, "hex")],
            source: hash,
            configuration: hash,
            region: hash,
            stage: "validate",
            parser_versions: "test",
            schema_version: 1,
            model_policy: "disabled",
          },
        },
      ]),
    );
    for (const restart of [false, true]) {
      if (restart) {
        await Bun.write(
          join(root, "book.quilldoc"),
          Bun.file("tests/conformance/compressed.quilldoc"),
        );
        await Bun.write(
          join(root, "catalog.json"),
          JSON.stringify([{ file: "book.quilldoc", verified: true }]),
        );
      }
      const proc = spawn();
      try {
        const logs = proc.stderr.getReader();
        let output = "";
        while (!output.includes("Bearer credential")) {
          const chunk = await logs.read();
          if (chunk.done) throw new Error(output);
          output += new TextDecoder().decode(chunk.value);
        }
        const job =
          api + "/jobs/" + output.match(/validate job ([a-f0-9]{64})/)![1];
        const previous = token;
        token = await Bun.file(tokenFile).text();
        expect(statSync(tokenFile).mode & 0o777).toBe(0o600);
        expect(token).toMatch(/^[a-f0-9]{64}$/);
        const headers = { Authorization: "Bearer " + token };
        for (let attempt = 0; ; attempt++) {
          try {
            const denied = await fetch(api + "/documents", {
              headers: previous ? { Authorization: "Bearer " + previous } : {},
            });
            expect(denied.status).toBe(401);
            break;
          } catch (e) {
            if (
              attempt >= 100 ||
              proc.exitCode !== null ||
              !(
                e instanceof TypeError ||
                (e as NodeJS.ErrnoException).code === "ECONNREFUSED"
              )
            )
              throw e;
            await Bun.sleep(20);
          }
        }
        const catalog = await fetch(api + "/documents", { headers });
        expect(await catalog.json()).toMatchObject({
          items: [
            {
              document,
              revision,
              verification: restart ? "verified" : "authored",
            },
          ],
        });
        const base = api + "/documents/" + document + "/revisions/" + revision;
        const source = await httpSource(base + "/content", undefined, token);
        const decoder = await WebAssembly.compile(
          await Bun.file("zig-out/bin/quilldoc.wasm").arrayBuffer(),
        );
        const book = await QuillDoc.open(decoder, source);
        const asset = [
          ...(await book.chunk(60, 5)),
          ...(await book.chunk(61, 5)),
        ];
        expect(new TextDecoder().decode(Uint8Array.from(asset))).toBe(
          "synthetic inert asset",
        );
        const result = await fetch(base + "/search", {
          method: "POST",
          headers: { ...headers, "Content-Type": "application/json" },
          body: JSON.stringify({
            query: "page 7 problem 1",
            namespace: "body",
          }),
        });
        expect(await result.json()).toMatchObject({
          matches: [{ node: "01900000000070008000000000000006" }],
        });
        const annotations = base + "/annotations";
        const id = "01900000000070008000000000000040";
        const solutions =
          base + "/problems/01900000000070008000000000000006/solutions";
        const revisionUrl = solutions + "/" + id;
        const submission = {
          steps: [
            {
              explanation: "Count both parts",
              justification: "Each contributes one",
            },
          ],
          answer: "Two",
          assumptions: "Each part counts once",
          hints: ["Count A and B"],
        };
        const submit = (value: unknown, path = revisionUrl) =>
          fetch(path, { method: "PUT", headers, body: JSON.stringify(value) });
        if (!restart) {
          expect((await submit({ ...submission, steps: [] })).status).toBe(400);
          expect(
            (await submit({ ...submission, human: "verified" })).status,
          ).toBe(400);
          expect(
            (await submit(submission, revisionUrl + "?visibility=hunter"))
              .status,
          ).toBe(403);
          expect((await submit(submission)).status).toBe(204);
        }
        expect((await submit(submission)).status).toBe(204);
        expect(
          (await submit({ ...submission, answer: "Different" })).status,
        ).toBe(409);
        const listed = await fetch(solutions, { headers });
        expect(listed.status).toBe(200);
        const entries = await listed.json();
        expect(entries).toMatchObject({
          items: [
            {
              id,
              mine: true,
              body: submission,
              authorship: "community",
              can_review: false,
              decision: null,
              human: "unreviewed",
              automated: "not_run",
            },
          ],
          next: null,
        });
        expect(
          await (await fetch(solutions + "?cursor=" + id, { headers })).json(),
        ).toMatchObject({ items: [] });
        const report = (reason: string) =>
          fetch(revisionUrl + "/report", {
            method: "POST",
            headers,
            body: JSON.stringify({
              expected: entries.items[0].digest,
              category: "privacy",
              reason,
            }),
          });
        expect((await report("")).status).toBe(400);
        expect((await report("Personal details")).status).toBe(403);
        expect(
          (await fetch(solutions + "?view=reports", { headers })).status,
        ).toBe(403);
        expect(
          (
            await fetch(revisionUrl + "/moderate", {
              method: "POST",
              headers,
              body: JSON.stringify({
                report: "1".repeat(64),
                expected: entries.items[0].digest,
                outcome: "withdraw",
                reason: "Bad data",
              }),
            })
          ).status,
        ).toBe(403);
        expect(
          (
            await fetch(revisionUrl + "/vote", {
              method: "POST",
              headers,
              body: JSON.stringify({ expected: entries.items[0].digest }),
            })
          ).status,
        ).toBe(403);
        const assess = (answer: string) =>
          fetch(revisionUrl + "/review", {
            method: "POST",
            headers,
            body: JSON.stringify({
              expected: entries.items[0].digest,
              decision: {
                outcome: "verified",
                reasoning: "Both parts counted",
                answer,
              },
            }),
          });
        expect((await assess("")).status).toBe(400);
        expect((await assess("Two is correct")).status).toBe(403);
        const selection = {
          node: "01900000000070008000000000000006",
          start: 0,
          end: 4,
          text: "Check the reasoning",
        };
        const put = (value: typeof selection) =>
          fetch(annotations + "/" + id, {
            method: "PUT",
            headers: { ...headers, "Content-Type": "application/json" },
            body: JSON.stringify(value),
          });
        if (!restart) {
          expect((await put({ ...selection, end: 1000 })).status).toBe(400);
          expect((await put(selection)).status).toBe(204);
          expect((await put(selection)).status).toBe(204);
          expect((await put({ ...selection, text: "different" })).status).toBe(
            409,
          );
        }
        expect(
          (await fetch(annotations + "?visibility=hunter", { headers })).status,
        ).toBe(403);
        const notes = await fetch(annotations, { headers });
        expect(notes.status).toBe(200);
        expect(await notes.json()).toMatchObject({
          items: [{ id, ...selection, mine: true }],
          next: null,
        });
        if (restart) {
          expect(
            (await fetch(annotations + "/" + id, { method: "DELETE", headers }))
              .status,
          ).toBe(204);
          expect(
            await (await fetch(annotations, { headers })).json(),
          ).toMatchObject({ items: [] });
        }
        let state = "queued";
        for (const method of restart
          ? ["GET", "DELETE", "GET"]
          : ["PUT", "PUT"]) {
          const response = await fetch(job, { method, headers });
          if (method === "DELETE") state = "cancelled";
          expect(await response.json()).toMatchObject({ state });
        }
      } finally {
        proc.kill();
        await proc.exited;
      }
    }
    await Bun.write(
      join(root, "catalog.json"),
      JSON.stringify([{ file: "book.quilldoc" }]),
    );
    const invalid = Bun.spawnSync([resolve("zig-out/bin/quill-local")], {
      env: { QUILL_LOCAL_DIR: root, PORT: port },
      timeout: 5000,
    });
    expect(invalid.stderr.toString()).toContain("error: NotFound");
    expect(invalid.exitCode).not.toBe(0);
  } finally {
    rmSync(root, { recursive: true });
  }
}, 15000);

test("combined launcher closes the browser port after a bad catalog", async () => {
  const root = mkdtempSync(join(tmpdir(), "quill-bad-catalog-"));
  const bind = (port = 0) =>
    Bun.serve({ port, hostname: "127.0.0.1", fetch: () => new Response() });
  try {
    await Bun.write(join(root, "catalog.json"), "invalid");
    const api = bind(),
      ui = bind();
    const env = {
      QUILL_LOCAL_DIR: root,
      PORT: String(api.port),
      WEB_PORT: String(ui.port),
    };
    await Promise.all([api.stop(true), ui.stop(true)]);
    const child = Bun.spawn([process.execPath, "web/dev.ts", "--local"], {
      env,
      stderr: "pipe",
      stdout: "ignore",
    });
    try {
      expect(await child.exited).not.toBe(0);
      expect(await new Response(child.stderr).text()).toContain("SyntaxError");
      await bind(Number(env.WEB_PORT)).stop(true);
    } finally {
      if (child.exitCode === null) child.kill();
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
