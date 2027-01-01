import { cp, mkdir, rm } from "node:fs/promises";
const fixture = Bun.argv.includes("--identity-fixture");
const cloud = fixture || Bun.argv.includes("--gcp");
const key = fixture
  ? "fixture_browser_key_only"
  : cloud
    ? Bun.env.QUILL_WEB_IDENTITY_API_KEY
    : null;
if (cloud && (!key || !/^[a-zA-Z0-9_-]{20,128}$/.test(key)))
  throw Error(
    "Set QUILL_WEB_IDENTITY_API_KEY to the restricted public browser key",
  );
const outdir = fixture
  ? "zig-out/web-fixture"
  : cloud
    ? "zig-out/web-gcp"
    : "zig-out/web";
const app = "web/apps/quill";
const katex = "web/packages/quill-reader/node_modules/katex";
const pdf = "web/packages/quill-reader/node_modules/pdfjs-dist";
await rm(outdir, { recursive: true, force: true });
await mkdir(outdir, { recursive: true });
await Bun.build({
  entrypoints: [app + "/bootstrap.js", "web/packages/quilldoc/worker.ts"],
  root: ".",
  outdir,
  naming: "[name].[ext]",
  format: "esm",
  target: "browser",
  minify: true,
  define: {
    QUILL_WEB_KEY: JSON.stringify(key),
    "process.env.NODE_ENV": JSON.stringify("production"),
  },
});
for (const path of [
  app + "/index.html",
  app + "/style.css",
  "zig-out/bin/quilldoc.wasm",
  katex + "/dist/katex.min.css",
  katex + "/dist/fonts",
  pdf + "/build/pdf.worker.min.mjs",
]) {
  await cp(path, outdir + path.slice(path.lastIndexOf("/")), {
    recursive: true,
  });
}
let licenses = "";
for (const dir of [
  app + "/node_modules/@hawk2/alula-source",
  katex,
  pdf,
  ...["lit", "lit-html", "lit-element", "@lit/reactive-element"].map(
    (name) => "node_modules/.bun/node_modules/" + name,
  ),
]) {
  licenses +=
    dir.split("node_modules/").pop() +
    "\n" +
    (await Bun.file(dir + "/LICENSE").text()) +
    "\n";
}
await Bun.write(outdir + "/licenses.txt", licenses);
