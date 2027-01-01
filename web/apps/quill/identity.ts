// The public browser key selects an Identity Platform project. Only the API
// can authorize membership. The local build never contacts Google.
declare const QUILL_WEB_KEY: string | null;
export const cloud = QUILL_WEB_KEY !== null;
const pending = "quill.login";
const lifetime = 10 * 60 * 1000;

interface Session {
  sessionId: string;
  state: string;
  started: number;
}
function failed(): never {
  throw Object.assign(Error("Google sign-in failed or expired. Try again."), {
    name: "LibraryError",
  });
}
async function request(
  method: "createAuthUri" | "signInWithIdp",
  body: object,
  signal: AbortSignal,
) {
  if (!QUILL_WEB_KEY || location.protocol !== "https:") failed();
  const url =
    "https://identitytoolkit.googleapis.com/v1/accounts:" +
    method +
    "?key=" +
    encodeURIComponent(QUILL_WEB_KEY);
  const response = await fetch(url, {
    method: "POST",
    body: JSON.stringify(body),
    headers: { "Content-Type": "application/json" },
    signal,
    cache: "no-store",
    credentials: "omit",
    redirect: "error",
    referrerPolicy: "no-referrer",
  });
  if (!response.ok) failed();
  const data = await response.json();
  signal.throwIfAborted();
  return data;
}

export async function begin(signal: AbortSignal) {
  sessionStorage.removeItem(pending);
  const result = await request(
    "createAuthUri",
    {
      providerId: "google.com",
      authFlowType: "CODE_FLOW",
      continueUri: location.origin + "/",
    },
    signal,
  );
  if (
    typeof result.authUri !== "string" ||
    typeof result.sessionId !== "string" ||
    !result.sessionId
  )
    failed();
  const url = new URL(result.authUri);
  const state = url.searchParams.get("state");
  if (
    url.origin !== "https://accounts.google.com" ||
    url.username ||
    url.password ||
    !state ||
    url.searchParams.getAll("state").length !== 1 ||
    url.searchParams.get("response_type") !== "code" ||
    url.searchParams.get("redirect_uri") !== location.origin + "/"
  )
    failed();
  const session: Session = {
    sessionId: result.sessionId,
    state,
    started: Date.now(),
  };
  sessionStorage.setItem(pending, JSON.stringify(session));
  location.assign(url.href);
}

export function callback() {
  if (!cloud) return;
  const url = new URL(location.href);
  if (!["code", "state", "error"].some((k) => url.searchParams.has(k))) return;
  history.replaceState(null, "", "/");
  return url;
}

export async function finish(url: URL, signal: AbortSignal) {
  const stored = sessionStorage.getItem(pending);
  sessionStorage.removeItem(pending);
  if (
    !stored ||
    url.origin !== location.origin ||
    url.pathname !== "/" ||
    url.hash ||
    url.searchParams.has("error")
  )
    failed();
  const session: Session = JSON.parse(stored);
  const elapsed = Date.now() - session.started;
  if (
    !Number.isSafeInteger(elapsed) ||
    elapsed < 0 ||
    elapsed > lifetime ||
    typeof session.sessionId !== "string" ||
    !session.sessionId ||
    !session.state ||
    url.searchParams.getAll("state").length !== 1 ||
    url.searchParams.get("state") !== session.state ||
    url.searchParams.getAll("code").length !== 1 ||
    !url.searchParams.get("code")
  )
    failed();
  const response = await request(
    "signInWithIdp",
    {
      requestUri: url.href,
      sessionId: session.sessionId,
      returnSecureToken: true,
      autoCreate: false,
    },
    signal,
  );
  const seconds = Number(response.expiresIn);
  if (
    response.providerId !== "google.com" ||
    response.needConfirmation ||
    response.isNewUser ||
    typeof response.idToken !== "string" ||
    !response.idToken ||
    !Number.isSafeInteger(seconds) ||
    seconds <= 0 ||
    seconds > 3600
  )
    failed();
  return { token: response.idToken, seconds };
}
