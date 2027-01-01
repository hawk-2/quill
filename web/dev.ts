export {};
// Local same-origin development only. The API still authenticates each request.
function port(value: string | undefined, fallback: number) {
  if (value === undefined) return fallback;
  if (!/^[1-9]\d{0,4}$/.test(value) || Number(value) > 65535)
    throw Error("Invalid port");
  return Number(value);
}
const ui = port(Bun.env.WEB_PORT, 5173);
const api = port(Bun.env.PORT, 8080);
if (ui === api) throw Error("Choose distinct ports");
const host = "127.0.0.1:" + ui;
const origin = "http://" + host;
const headers = {
  "Cache-Control": "no-store",
  "X-Content-Type-Options": "nosniff",
  "Content-Security-Policy":
    "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; connect-src 'self'; worker-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
};
const server = Bun.serve({
  hostname: "127.0.0.1",
  port: ui,
  maxRequestBodySize: 16384,
  async fetch(request) {
    const url = new URL(request.url);
    const from = request.headers.get("origin");
    if (request.headers.get("host") !== host || (from && from !== origin))
      return new Response(null, { status: 403 });
    if (url.pathname.startsWith("/v1/")) {
      const forwarded = new Headers({ "Accept-Encoding": "identity" });
      for (const name of [
        "Authorization",
        "Content-Type",
        "Range",
        "If-Match",
      ]) {
        const value = request.headers.get(name);
        if (value) forwarded.set(name, value);
      }
      try {
        const response = await fetch(
          "http://127.0.0.1:" + api + url.pathname + url.search,
          {
            method: request.method,
            headers: forwarded,
            body: request.body ? await request.arrayBuffer() : undefined,
            redirect: "error",
            signal: request.signal,
          },
        );
        const result = new Headers(headers);
        for (const name of [
          "Content-Type",
          "Content-Range",
          "ETag",
          "Accept-Ranges",
        ]) {
          const value = response.headers.get(name);
          if (value) result.set(name, value);
        }
        return new Response(response.body, {
          status: response.status,
          headers: result,
        });
      } catch {
        return new Response(null, { status: 502 });
      }
    }
    const path = url.pathname === "/" ? "/index.html" : url.pathname;
    if (
      !/^\/(index\.html|style\.css|katex\.min\.css|licenses\.txt|bootstrap\.js|pdf\.worker\.min\.mjs|worker\.js|quilldoc\.wasm|fonts\/[\w-]+\.(woff2?|ttf))$/.test(
        path,
      )
    )
      return new Response(null, { status: 404 });
    return new Response(Bun.file("zig-out/web" + path), { headers });
  },
});
console.log("Quill available at " + origin);

if (Bun.argv.includes("--local")) {
  // Bind the UI first so a port conflict never launches a background API.
  const child = Bun.spawn(["./zig-out/bin/quill-local"], {
    env: {
      PORT: String(api),
      QUILL_LOCAL_DIR: Bun.env.QUILL_LOCAL_DIR ?? ".quill-local",
    },
    stdout: "inherit",
    stderr: "inherit",
  });
  let stopping = false;
  function shutdown() {
    if (stopping) return;
    stopping = true;
    void server.stop(true);
    child.kill("SIGTERM");
  }
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
  const code = await child.exited;
  if (!stopping) {
    await server.stop(true);
    process.exitCode = code || 1;
  }
  process.off("SIGTERM", shutdown);
  process.off("SIGINT", shutdown);
}
