import { chromium } from "playwright-core";
import assert from "node:assert/strict";
// No DNS, Google, or GCP traffic. Only the fixture bundle may be used.
const root = "zig-out/web-fixture";
const key = "fixture_browser_key_only";
assert((await Bun.file(root + "/bootstrap.js").text()).includes(key));
const origin = "https://library.invalid";
const identity = "https://identitytoolkit.googleapis.com";
const google = "https://accounts.google.com";
const browser = await chromium.launch({
  executablePath: Bun.env.CHROMIUM || "/usr/bin/chromium",
  args: ["--host-resolver-rules=MAP * ~NOTFOUND"],
});
try {
  const page = await browser.newPage({ serviceWorkers: "block" });
  page.setDefaultTimeout(6000);
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(error.message));
  const headers = {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Headers": "content-type",
    "Access-Control-Allow-Methods": "POST",
  };
  let exchanges = 0,
    requests = 0;
  let state = "incorrect";
  let approved = false;
  const id = "01900000000070008000000000000001";
  const book = {
    document: id,
    revision: id.slice(0, -2) + "17",
    title: "Test book",
    edition: "First",
    verification: "Unreviewed",
    requires_original: true,
    original_available: true,
  };
  const base = "/v1/documents/" + id + "/revisions/" + book.revision;
  let approvals = 0;
  const node = id.slice(0, -2) + "05",
    before = "a".repeat(64);
  let submitted = 0;
  let shared = 0;
  let reviews = 0;
  let reports = 0;
  let resolved = 0;
  let votes = 0;
  const answers = base + "/problems/" + id.slice(0, -2) + "06/solutions";
  const decision = {
    outcome: "verified",
    reasoning: "Both parts covered.",
    answer: "Two is correct.",
  };
  const content = Buffer.from(
    await Bun.file("tests/conformance/compressed.quilldoc").arrayBuffer(),
  );
  const pdf = Buffer.from(
    await Bun.file("tests/integration/quill.pdf").arrayBuffer(),
  );
  let redirectOrigin = google;
  await page.context().route("**/*", async (route) => {
    const req = route.request(),
      url = new URL(req.url());
    if (url.origin === origin) {
      if (url.pathname.startsWith(base + "/")) {
        assert.equal(req.headers().authorization, "Bearer fixture-token");
        if (url.pathname.startsWith(answers)) {
          assert.equal(url.searchParams.get("visibility"), "hunter");
          if (req.method() === "POST") {
            if (url.pathname === answers + "/" + id + "/vote") {
              assert.deepEqual(req.postDataJSON(), { expected: before });
              votes++;
              return route.fulfill({ status: 204 });
            }
            if (url.pathname === answers + "/" + id + "/moderate") {
              assert.deepEqual(req.postDataJSON(), {
                expected: before,
                report: before,
                outcome: "dismiss",
                reason: "Both steps follow.",
              });
              resolved++;
              return route.fulfill({ status: 204 });
            }
            if (url.pathname === answers + "/" + id + "/report") {
              assert.deepEqual(req.postDataJSON(), {
                expected: before,
                category: "incorrect",
                reason: "Check the count",
              });
              reports++;
              return route.fulfill({ status: 204 });
            }
            assert.equal(url.pathname, answers + "/" + id + "/review");
            assert.deepEqual(req.postDataJSON(), {
              expected: before,
              decision,
            });
            reviews++;
            return route.fulfill({ status: 204 });
          }
          assert.equal(url.pathname, answers);
          if (url.searchParams.get("view") === "reports")
            return route.fulfill({
              json: {
                items: [
                  {
                    key: before,
                    solution: id,
                    digest: before,
                    category: "incorrect",
                    reason: "Review the second step",
                    body: {
                      steps: [
                        {
                          explanation: "Count parts",
                          justification: "No overlap",
                        },
                      ],
                      answer: "Two",
                      assumptions: "",
                      hints: [],
                    },
                  },
                ],
                next: null,
                requires_original: false,
              },
            });
          return route.fulfill({
            json: {
              items: [
                {
                  id,
                  can_review: !reviews && !url.searchParams.has("view"),
                  can_moderate: !url.searchParams.has("view"),
                  mine: false,
                  digest: before,
                  authorship: "community",
                  human: reviews ? "verified" : "unreviewed",
                  automated: "not_run",
                  decision: reviews ? decision : null,
                  body: {
                    steps: [
                      {
                        explanation: "Count parts",
                        justification: "A and B each count once.",
                      },
                    ],
                    answer: "Two",
                    assumptions: "",
                    hints: [],
                  },
                },
              ],
              next: null,
              requires_original: false,
            },
          });
        }
        if (
          url.pathname === base + "/annotations" ||
          url.pathname.startsWith(base + "/annotations/")
        ) {
          const scope = url.searchParams.get("visibility") ?? "private";
          assert.equal(
            url.searchParams.get("class"),
            scope === "class" ? id : null,
          );
          if (req.method() === "PUT") {
            assert.equal(scope, "class");
            const body = req.postDataJSON();
            assert.equal(body.text, "Study together");
            assert.equal(body.node, id.slice(0, -2) + "06");
            shared++;
            return route.fulfill({ status: 204 });
          }
          assert.equal(req.method(), "GET");
          const text =
            scope === "private"
              ? "Only my note"
              : scope === "hunter"
                ? "All members"
                : shared
                  ? "Study together"
                  : "Class discussion";
          return route.fulfill({
            json: {
              items: [{ id, mine: !!shared, node: null, text }],
              next: null,
              requires_original: false,
            },
          });
        }
        if (url.pathname === base + "/search") {
          return route.fulfill({
            json: {
              matches: [{ node, source_ordinal: 0 }],
              requires_original: true,
            },
          });
        }
        if (url.pathname === base + "/content") {
          const range = /^bytes=(\d+)-(\d+)$/.exec(req.headers().range!)!;
          const start = Number(range[1]),
            end = Number(range[2]);
          return route.fulfill({
            status: 206,
            headers: {
              "Content-Range":
                "bytes " + start + "-" + end + "/" + content.length,
              ETag: '"artifact"',
            },
            body: content.subarray(start, end + 1),
          });
        }
        if (
          req.method() === "PUT" &&
          url.pathname.startsWith(base + "/corrections/")
        ) {
          assert.match(
            url.pathname.slice(-32),
            /^[a-f0-9]{12}7[a-f0-9]{3}[89ab][a-f0-9]{15}$/,
          );
          assert.deepEqual(req.postDataJSON(), {
            subject: id,
            node,
            before,
            text: "Prove.",
            reason: "Verb",
          });
          submitted++;
          return route.fulfill({ status: 204 });
        }
        if (url.pathname === base + "/original") {
          const end = Number(req.headers().range?.split("-")[1]);
          assert.equal(req.headers().range, "bytes=0-" + end);
          return route.fulfill({
            status: 206,
            headers: {
              "Content-Range": "bytes 0-" + end + "/" + pdf.length,
              ETag: '"original"',
            },
            body: pdf.subarray(0, end + 1),
          });
        }
        if (url.pathname === base + "/corrections") {
          if (url.searchParams.get("access") === "1")
            return route.fulfill({
              json: {
                subject: id,
                reviewer: true,
                edit:
                  url.searchParams.get("node") === node
                    ? { node, before, text: "Explain.", source_ordinal: 0 }
                    : null,
                requires_original: true,
              },
            });
          assert.equal(url.searchParams.get("subject"), id);
          const preview = {
            current: "Current paragraph",
            proposed: "Updated paragraph",
          };
          return route.fulfill({
            json: {
              requires_original: true,
              next: null,
              items: [
                { id, reason: "Verify verb", source_ordinal: 0, preview },
                { id, source_ordinal: 1, preview: null },
                {
                  id,
                  source_ordinal: 99,
                  preview: { current: "Invisible", proposed: "Wrong page" },
                },
              ],
            },
          });
        }
        if (url.pathname === base + "/corrections/" + id + "/approve") {
          assert.equal(req.method(), "POST");
          assert.equal(req.postData(), null);
          approvals++;
          return route.fulfill({ status: 204 });
        }
      }
      if (url.pathname === "/v1/reputation") {
        assert.equal(req.headers().authorization, "Bearer fixture-token");
        return route.fulfill({
          json: {
            accepted_corrections: 1,
            verified_solutions: 2,
            confirmed_reports: 1,
            useful_votes: 2,
            points: url.searchParams.get("subject") === id ? 8 : null,
          },
        });
      }
      if (url.pathname === "/v1/documents") {
        requests++;
        assert.equal(req.headers().authorization, "Bearer fixture-token");
        return route.fulfill(
          approved ? { json: { items: [book], next: null } } : { status: 403 },
        );
      }
      const name = url.pathname === "/" ? "index.html" : url.pathname.slice(1);
      if (
        [
          "index.html",
          "bootstrap.js",
          "style.css",
          "katex.min.css",
          "pdf.worker.min.mjs",
          "worker.js",
          "quilldoc.wasm",
        ].includes(name)
      )
        return route.fulfill({ path: root + "/" + name });
    }
    if (url.origin === identity) {
      if (req.method() === "OPTIONS")
        return route.fulfill({ status: 204, headers });
      assert.equal(req.method(), "POST");
      assert.equal(url.searchParams.get("key"), key);
      const body = req.postDataJSON();
      if (url.pathname === "/v1/accounts:createAuthUri") {
        assert.deepEqual(body, {
          providerId: "google.com",
          authFlowType: "CODE_FLOW",
          continueUri: origin + "/",
        });
        return route.fulfill({
          headers,
          json: {
            authUri:
              redirectOrigin +
              "/o/oauth2/v2/auth?" +
              new URLSearchParams({
                response_type: "code",
                state: "correct",
                redirect_uri: origin + "/",
              }),
            sessionId: "session",
          },
        });
      }
      if (url.pathname === "/v1/accounts:signInWithIdp") {
        exchanges++;
        assert.deepEqual(body, {
          requestUri: origin + "/?code=sample&state=correct",
          sessionId: "session",
          returnSecureToken: true,
          autoCreate: false,
        });
        return route.fulfill({
          headers,
          json: {
            idToken: "fixture-token",
            providerId: "google.com",
            expiresIn: "3600",
            refreshToken: "must-not-persist",
          },
        });
      }
    }
    if (url.origin === google)
      return route.fulfill({
        contentType: "text/html",
        body:
          '<a href="' +
          origin +
          "/?code=sample&amp;state=" +
          state +
          '">Return</a>',
      });
    errors.push(url.pathname);
    return route.abort();
  });
  const login = page.getByRole("button", { name: "Sign in with Google" });
  const signIn = async () => {
    await login.click();
    await page.getByText("Return").click();
  };
  await page.goto(origin + "/");
  await login.waitFor();
  assert.equal(await page.locator("[name=key]").count(), 0);
  await signIn();
  await page.getByText(/Google sign-in failed/).waitFor();
  assert.equal(exchanges, 0);
  assert.equal(page.url(), origin + "/");
  state = "correct";
  await signIn();
  await page.getByText(/Access denied/).waitFor();
  assert.equal(requests, 1);
  approved = true;
  await signIn();
  await page.getByRole("button", { name: /Test book/ }).waitFor();
  await page.getByText("My reputation").click();
  await page.getByText("Show contributions").click();
  await page.getByText("Verified solutions · 2").waitFor();
  assert.equal(await page.getByText("0 points").count(), 0);
  await page.getByLabel("Subject ID (optional)").fill(id);
  await page.getByText("Show contributions").click();
  await page.getByText("8 points").waitFor();
  assert.equal(
    await page.evaluate(() => localStorage.length + sessionStorage.length),
    0,
  );
  await page.getByRole("button", { name: /Test book/ }).click();
  await page.locator("quill-original canvas").waitFor();
  await page.getByLabel("Assignment").fill("Page 1");
  await page.getByText("Find", { exact: true }).click();
  await page.locator("quill-reader").getByText("Explain.").waitFor();
  await page.getByText("Suggest correction").click();
  const field = page.getByLabel("Corrected text");
  assert.equal(await field.inputValue(), "Explain.");
  await field.fill("Prove.");
  await page.getByLabel("Reason for correction").fill("Verb");
  await page.getByText("Submit correction").click();
  await page.getByText(/submitted for independent review/).waitFor();
  assert.equal(submitted, 1);
  await page.getByText("Review corrections").click();
  await page.getByText("Load queue").click();
  await page.getByText(/requires full record review/).waitFor();
  await page.getByText("Review 3 · page 100").click();
  await page.getByText(/original page must load/).waitFor();
  assert.equal(await page.getByText("Wrong page").count(), 0);
  assert.equal(await page.getByText("Approve correction").count(), 0);
  await page.getByText("Review 1 · page 1", { exact: true }).click();
  await page.getByText("Current paragraph").waitFor();
  await page.getByText("Updated paragraph").waitFor();
  assert.equal(approvals, 0);
  await page.getByText("Approve correction").click();
  await page.getByText(/approved for the next rebuild/).waitFor();
  assert.equal(approvals, 1);
  assert.equal(await page.getByText("Updated paragraph").count(), 0);
  assert.equal(requests, 2);
  book.requires_original = false;
  book.verification = "verified";
  await page.getByText("Refresh library").click();
  await page.getByText("Choose a book").waitFor();
  await page.getByRole("button", { name: /Test book/ }).click();
  await page.getByText("Only my note").waitFor();
  await page.getByRole("button", { name: "Hunter", exact: true }).click();
  await page.getByText("All members").waitFor();
  assert.equal(await page.getByText("Only my note").count(), 0);
  await page.getByLabel("Class ID").fill(id);
  await page.getByText("View class notes").click();
  await page.getByText("Class discussion").waitFor();
  const passage = page.locator('span[data-node$="000006"]');
  await passage.evaluate((el) => {
    const range = document.createRange();
    range.selectNodeContents(
      Array.from(el.childNodes).find((n) => n.nodeType === 3)!,
    );
    window.getSelection()!.removeAllRanges();
    window.getSelection()!.addRange(range);
  });
  await page.getByRole("button", { name: "Add note" }).click();
  await page.getByLabel("Shared note").fill("Study together");
  assert.equal(await page.getByText("Only me").count(), 0);
  assert.equal(shared, 0);
  await page.getByText("Share with class").click();
  await page.getByText("Study together").waitFor();
  assert.equal(shared, 1);
  await page.getByText("Only me").click();
  await page.getByText("Only my note").waitFor();
  assert.equal(await page.getByText("Study together").count(), 0);
  const panel = page.locator("quill-solutions").first();
  await panel.getByText("Solutions", { exact: true }).click();
  await panel.getByText("Hunter solutions").click();
  await panel.getByText("Recommended · verified first").waitFor();
  assert.equal(await panel.getByText("Review this solution").count(), 0);
  await panel.getByText("Show all submissions").click();
  await panel.getByText("Show recommendations").waitFor();
  await panel.getByText("View reports").click();
  await panel.getByText("Review the second step").waitFor();
  await panel.getByText("Close reports").click();
  assert.equal(await panel.getByText("Review the second step").count(), 0);
  await panel.getByText("View reports").click();
  await panel
    .getByRole("combobox", { name: "Moderator decision" })
    .selectOption("dismiss");
  await panel.getByLabel("Moderator rationale").fill("Both steps follow.");
  await panel.getByText("Submit moderation decision").click();
  await panel.getByText("Moderation decision recorded.").waitFor();
  assert.equal(resolved, 1);
  await panel.getByText("Hunter solutions").click();
  await panel.getByText("Show all submissions").click();
  await panel.getByText("Show recommendations").waitFor();
  await panel.getByText("Show reasoning and answer").click();
  await panel.getByText("Review this solution").click();
  await panel.getByLabel("Assessment of reasoning").fill(decision.reasoning);
  await panel.getByLabel("Assessment of final answer").fill(decision.answer);
  await panel.getByText("Record review").click();
  assert.equal(reviews, 0);
  await panel
    .getByRole("combobox", { name: "Decision", exact: true })
    .selectOption("verified");
  await panel.getByText("Record review").click();
  await panel.getByText("Review recorded.").waitFor();
  await panel.getByText(/community · verified/).waitFor();
  assert.equal(reviews, 1);
  await panel.getByText("Show reasoning and answer").click();
  await panel.getByText("Mark useful").click();
  await panel.getByText("Marked useful").waitFor();
  assert.equal(votes, 1);
  await panel.getByText("Report solution").click();
  await panel
    .getByRole("combobox", { name: "Issue" })
    .selectOption("incorrect");
  await panel.getByLabel("Reason for report").fill("Check the count");
  await panel.getByText("Send report").click();
  await panel.getByText("Report submitted for review.").waitFor();
  assert.equal(reports, 1);
  assert.equal(await panel.getByText("Review this solution").count(), 0);
  await page.getByRole("button", { name: "Sign out" }).click();
  await login.waitFor();
  await page.goto(origin + "/?code=sample&state=correct");
  await page.getByText(/Google sign-in failed/).waitFor();
  assert.equal(exchanges, 2);
  await page.goto(origin + "/");
  await login.waitFor();
  redirectOrigin = "https://other.invalid";
  await login.click();
  await page.waitForFunction(() =>
    document
      .querySelector("[role=status]")
      ?.textContent?.includes("Google sign-in failed"),
  );
  assert.equal(page.url(), origin + "/");
  assert.deepEqual(errors, []);
  console.log(
    "Isolated Identity Platform redirect and membership checks passed",
  );
} finally {
  await browser.close();
}
