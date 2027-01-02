import { LitElement, html, nothing } from "lit";
import { cloud } from "./identity";

interface Answer {
  can_moderate: boolean;
  digest: string;
  can_review: boolean;
  decision: { answer: string; reasoning: string; outcome: string } | null;
  id: string;
  mine: boolean;
  authorship: string;
  automated: string;
  human: string;
  body: {
    steps: { explanation: string; justification: string }[];
    answer: string;
    assumptions: string;
    hints: string[];
  };
}
interface ReportCase {
  key: string;
  solution: string;
  digest: string;
  category: string;
  reason: string;
  body: Answer["body"];
}
interface Page {
  items: Answer[];
  next: string | null;
}
type Audience = "private" | "hunter" | "class";

export class ProblemSolutions extends LitElement {
  protected override createRenderRoot() {
    return this;
  }
  declare path: string;
  declare request: <T>(
    path: string,
    method?: string,
    body?: unknown,
  ) => Promise<T>;
  declare run: (task: () => Promise<void>) => Promise<void>;
  declare newId: () => string;
  private page?: Page;
  private recommended = false;
  private audience: Audience = "private";
  private classId = "";
  private draft = "";
  private count = 1;
  private message = "";

  private url(suffix = "", cursor = "") {
    const params = new URLSearchParams({ visibility: this.audience });
    if (this.audience === "class") params.set("class", this.classId);
    if (cursor) params.set("cursor", cursor);
    return this.path + suffix + "?" + params;
  }
  private async load(
    audience: Audience,
    classId = "",
    cursor = "",
    recommended = false,
  ) {
    if (this.draft || !this.isConnected) return;
    this.voted.clear();
    this.audience = audience;
    this.cases = undefined;
    this.classId = classId;
    this.message = "";
    this.page = undefined;
    this.requestUpdate();
    this.recommended = recommended;
    this.page = await this.request<Page>(
      this.url("", cursor) + (recommended ? "&view=recommended" : ""),
    );
    this.requestUpdate();
  }
  private submit(event: SubmitEvent) {
    event.preventDefault();
    const data = new FormData(event.currentTarget as HTMLFormElement);
    const steps = data.getAll("explanation").map((explanation, i) => ({
      explanation,
      justification: data.getAll("justification")[i],
    }));
    const hints = String(data.get("hint")).trim();
    const id = this.draft;
    void this.run(async () => {
      if (!id || id !== this.draft || !this.isConnected) return;
      await this.request(this.url("/" + id), "PUT", {
        steps,
        answer: data.get("answer"),
        assumptions: data.get("assumptions"),
        hints: hints ? [hints] : [],
      });
      if (!this.isConnected) return;
      this.draft = "";
      this.page = undefined;
      this.message = "Solution saved. It has not been reviewed.";
      this.requestUpdate();
    });
  }
  private composer() {
    return html`<form @submit=${this.submit}>
      <label
        >Assumptions<textarea name="assumptions" maxlength="4096"></textarea>
      </label>
      ${Array.from(
        { length: this.count },
        (_, i) =>
          html` <label
              >Step ${i + 1}<textarea name="explanation" required></textarea>
            </label>
            <label
              >Justification ${i + 1}<textarea
                name="justification"
                required
              ></textarea>
            </label>`,
      )}
      <button
        type="button"
        ?disabled=${this.count >= 64}
        @click=${() => {
          this.count++;
          this.requestUpdate();
        }}
      >
        Add step
      </button>
      ${this.count > 1
        ? html`<button
            type="button"
            @click=${() => {
              this.count--;
              this.requestUpdate();
            }}
          >
            Remove last step
          </button>`
        : nothing}
      <label>Final answer<textarea name="answer" required></textarea></label>
      <label
        >Optional hint<textarea name="hint" maxlength="4096"></textarea>
      </label>
      <button>
        ${this.audience === "private"
          ? "Save private solution"
          : this.audience === "hunter"
            ? "Share solution with Hunter"
            : "Share solution with class"}
      </button>
      <button
        type="button"
        @click=${() => {
          this.draft = "";
          this.requestUpdate();
        }}
      >
        Cancel
      </button>
    </form>`;
  }
  private cases?: { items: ReportCase[]; next: string | null };
  private async loadCases(cursor = "") {
    if (
      !this.isConnected ||
      this.draft ||
      !this.page?.items.some((item) => item.can_moderate)
    )
      return;
    this.cases = undefined;
    this.requestUpdate();
    this.cases = await this.request<NonNullable<ProblemSolutions["cases"]>>(
      this.url("", cursor) + "&view=reports",
    );
    this.requestUpdate();
  }
  private adjudicate(record: ReportCase) {
    return html`<form
      @submit=${(event: SubmitEvent) => {
        event.preventDefault();
        const fields = new FormData(event.currentTarget as HTMLFormElement);
        void this.run(async () => {
          if (!this.isConnected || !this.cases?.items.includes(record)) return;
          const reason = fields.get("reason"),
            outcome = fields.get("outcome");
          await this.request(
            this.url("/" + record.solution + "/moderate"),
            "POST",
            { expected: record.digest, report: record.key, outcome, reason },
          );
          if (!this.isConnected) return;
          this.cases = undefined;
          this.page = undefined;
          this.message = "Moderation decision recorded.";
          this.requestUpdate();
        });
      }}
    >
      <label
        >Moderator decision<select name="outcome" required>
          <option value="">Select an action</option>
          <option value="dismiss">Dismiss report</option>
          <option value="withdraw">Confirm report and withdraw solution</option>
        </select></label
      >
      <label
        >Moderator rationale<textarea
          name="reason"
          required
          maxlength="2048"
        ></textarea>
      </label>
      <p>
        Withdrawal hides the solution and reverses its verification award. This
        decision is recorded in the audit history.
      </p>
      <button>Submit moderation decision</button>
    </form>`;
  }
  private reportQueue() {
    if (
      !cloud ||
      this.audience === "private" ||
      this.draft ||
      !this.page?.items.some((item) => item.can_moderate)
    )
      return nothing;
    const next = this.cases?.next;
    return html`<section>
      <button @click=${() => this.run(() => this.loadCases())}>
        View reports
      </button>
      ${this.cases
        ? html`
            <button
              @click=${() => {
                this.cases = undefined;
                this.requestUpdate();
              }}
            >
              Close reports
            </button>
            ${this.cases.items.length === 0
              ? html`<p>No reports on this page.</p>`
              : nothing}
            ${this.cases.items.map(
              (record) =>
                html`<section>
                  <h4>Reported for ${record.category}</h4>
                  <p>${record.reason}</p>
                  <p>${record.body.assumptions}</p>
                  <ol>
                    ${record.body.steps.map(
                      (step) =>
                        html`<li>
                          <p>${step.explanation}</p>
                          <p>${step.justification}</p>
                        </li>`,
                    )}
                  </ol>
                  <p><strong>Answer</strong> ${record.body.answer}</p>
                  ${this.adjudicate(record)}
                  ${record.body.hints.map(
                    (hint) => html`<p>Hint · ${hint}</p>`,
                  )}
                </section>`,
            )}
            ${next
              ? html`<button
                  @click=${() => this.run(() => this.loadCases(next))}
                >
                  More reports
                </button>`
              : nothing}
          `
        : nothing}
    </section>`;
  }
  private report(item: Answer) {
    if (!cloud || item.mine || this.audience === "private") return nothing;
    return html`<details>
      <summary>Report solution</summary>
      <form
        @submit=${(event: SubmitEvent) => {
          event.preventDefault();
          const form = event.currentTarget as HTMLFormElement;
          const fields = new FormData(form);
          void this.run(async () => {
            if (!this.isConnected || !this.page?.items.includes(item)) return;
            await this.request(this.url("/" + item.id + "/report"), "POST", {
              expected: item.digest,
              category: fields.get("category"),
              reason: fields.get("reason"),
            });
            form.reset();
            this.message = "Report submitted for review.";
            this.requestUpdate();
          });
        }}
      >
        <label
          >Issue<select name="category" required>
            <option value="">Choose an issue</option>
            <option value="incorrect">Incorrect reasoning or answer</option>
            <option value="abuse">Abuse</option>
            <option value="privacy">Privacy</option>
            <option value="other">Other</option>
          </select></label
        >
        <label
          >Reason for report<textarea
            name="reason"
            maxlength="2048"
            required
          ></textarea>
        </label>
        <p>
          Describe the issue without including personal information. You can
          submit one report per solution.
        </p>
        <button>Send report</button>
      </form>
    </details>`;
  }
  private review(item: Answer) {
    if (item.decision)
      return html`<section>
        <h4>Reviewer assessment</h4>
        <p>${item.decision.reasoning}</p>
        <p>${item.decision.answer}</p>
      </section>`;
    if (!cloud || !item.can_review || item.mine || this.audience === "private")
      return nothing;
    return html`<details>
      <summary>Review this solution</summary>
      <form
        @submit=${(event: SubmitEvent) => {
          event.preventDefault();
          const fields = new FormData(event.currentTarget as HTMLFormElement);
          void this.run(async () => {
            if (!this.isConnected || !this.page?.items.includes(item)) return;
            const decision = Object.fromEntries(fields);
            await this.request(this.url("/" + item.id + "/review"), "POST", {
              expected: item.digest,
              decision,
            });
            if (!this.isConnected) return;
            await this.load(this.audience, this.classId);
            this.message = "Review recorded.";
            this.requestUpdate();
          });
        }}
      >
        <label
          >Assessment of reasoning<textarea
            name="reasoning"
            required
            maxlength="2048"
          ></textarea>
        </label>
        <label
          >Assessment of final answer<textarea
            name="answer"
            required
            maxlength="2048"
          ></textarea>
        </label>
        <label
          >Decision<select name="outcome" required>
            <option value="">Choose a decision</option>
            <option value="verified">Verified</option>
            <option value="disputed">Disputed</option>
            <option value="rejected">Rejected</option>
          </select></label
        >
        <p>
          This records your assessment for this exact revision. It cannot be
          edited here.
        </p>
        <button>Record review</button>
      </form>
    </details>`;
  }
  private voted = new Set<string>();
  private vote(item: Answer) {
    if (
      !cloud ||
      item.mine ||
      this.audience === "private" ||
      !["verified", "unreviewed"].includes(item.human)
    )
      return nothing;
    if (this.voted.has(item.digest)) return html`<p>Marked useful</p>`;
    return html`<button
      @click=${() =>
        this.run(async () => {
          if (!this.isConnected || !this.page?.items.includes(item)) return;
          await this.request(this.url("/" + item.id + "/vote"), "POST", {
            expected: item.digest,
          });
          this.voted.add(item.digest);
          this.requestUpdate();
        })}
    >
      Mark useful
    </button>`;
  }
  private answer(item: Answer) {
    const body = item.body;
    return html`<section>
      <p>
        ${item.mine ? "Your solution · " : ""}${item.authorship} · ${item.human}
        · Automated check ${item.automated.replaceAll("_", " ")}
      </p>
      ${body.hints.map(
        (text) =>
          html`<details>
            <summary>Hint</summary>
            <p>${text}</p>
          </details>`,
      )}
      <details>
        <summary>Show reasoning and answer</summary>
        ${body.assumptions
          ? html`<p>Assumptions — ${body.assumptions}</p>`
          : nothing}
        <ol>
          ${body.steps.map(
            (step) =>
              html`<li>
                <p>${step.explanation}</p>
                <p>${step.justification}</p>
              </li>`,
          )}
        </ol>
        <p><strong>Answer</strong> ${body.answer}</p>
        ${this.vote(item)} ${this.report(item)} ${this.review(item)}
      </details>
    </section>`;
  }
  protected override render() {
    const next = this.page?.next;
    return html`<details class="reviews">
      <summary>Solutions</summary>
      ${this.message ? html`<p role="status">${this.message}</p>` : nothing}
      ${!this.draft
        ? html`<div class="scopes">
            <button @click=${() => this.run(() => this.load("private"))}>
              Private solutions
            </button>
            ${cloud
              ? html`<button
                    @click=${() =>
                      this.run(() => this.load("hunter", "", "", true))}
                  >
                    Hunter solutions
                  </button>
                  <form
                    @submit=${(event: SubmitEvent) => {
                      event.preventDefault();
                      const id = new FormData(
                        event.currentTarget as HTMLFormElement,
                      ).get("class");
                      void this.run(() =>
                        this.load("class", String(id), "", true),
                      );
                    }}
                  >
                    <input
                      name="class"
                      aria-label="Solution class ID"
                      placeholder="Class ID"
                      required
                      pattern="[0-9a-f]{32}"
                    />
                    <button>Class solutions</button>
                  </form>`
              : nothing}
          </div>`
        : nothing}
      ${this.page
        ? html`
            <h3>
              ${this.audience === "private"
                ? "Only me"
                : this.audience === "hunter"
                  ? "Hunter"
                  : "Class " + this.classId}
            </h3>
            ${this.reportQueue()}
            ${!this.draft && this.audience !== "private"
              ? html`<p>
                    ${this.recommended
                      ? "Recommended · verified first"
                      : "All submissions · includes disputed and rejected answers"}
                  </p>
                  <button
                    @click=${() =>
                      this.run(() =>
                        this.load(
                          this.audience,
                          this.classId,
                          "",
                          !this.recommended,
                        ),
                      )}
                  >
                    ${this.recommended
                      ? "Show all submissions"
                      : "Show recommendations"}
                  </button>`
              : nothing}
            ${this.draft
              ? this.composer()
              : html`
                  <button
                    @click=${() => {
                      this.cases = undefined;
                      this.draft = this.newId();
                      this.count = 1;
                      this.requestUpdate();
                    }}
                  >
                    Write solution
                  </button>
                  ${this.page.items.length
                    ? this.page.items.map((item) => this.answer(item))
                    : html`<p>No solutions on this page.</p>`}
                  ${next
                    ? html`<button
                        @click=${() =>
                          this.run(() =>
                            this.load(this.audience, this.classId, next),
                          )}
                      >
                        More solutions
                      </button>`
                    : nothing}
                `}
          `
        : nothing}
    </details>`;
  }
}
customElements.define("quill-solutions", ProblemSolutions);
