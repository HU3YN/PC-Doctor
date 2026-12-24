// Signing in, and creating the master account the first time.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { useNavigate, useSearchParams } from "react-router-dom";

import { api } from "../api";
import { ErrorNotice, Icon } from "../components/Bits";
import { Swap } from "../components/Motion";

// Why a Discord or Google sign-in did not go through (set by the server).
const PROBLEMS: Record<string, string> = {
  expired: "That sign-in took too long or was not started here. Try again.",
  provider: "The sign-in service did not confirm who you are. Try again.",
  not_linked: "That account is not known here. The master has to link it first, or open sign-up.",
  taken: "That account is already linked to someone else here.",
};

/** Buttons for the sign-in services this server has been set up with (often none). */
export function ProviderButtons({ intent }: { intent: "login" | "link" }) {
  const oauth = useQuery({ queryKey: ["oauth"], queryFn: api.oauth, staleTime: Infinity });
  const providers = oauth.data?.providers ?? [];
  if (providers.length === 0) return null;
  return (
    <div className="row">
      {providers.map((provider) => (
        // A plain link: the browser has to leave for the provider and come back.
        <a key={provider.name} className="btn" href={`/api/auth/oauth/${provider.name}/start?intent=${intent}`}>
          {intent === "link" ? "Link" : "Sign in with"} {provider.label}
        </a>
      ))}
    </div>
  );
}

/** Set by the PC Doctor window when it opens the Test center for "Diagnose
 * this PC" (/bench?diagnosing=1). On a first start the account is asked for
 * first, but the diagnosis already runs without it. */
function useDiagnosing(): boolean {
  const [params] = useSearchParams();
  return params.get("diagnosing") === "1";
}

function DiagnosingNote({ action }: { action: string }) {
  return (
    <div className="notice" role="status">
      <Icon name="info" />
      <span className="grow">
        <b>PC Doctor is already diagnosing this PC.</b> It runs by itself; you do not have to wait here. {action} to
        watch it in the Test center. Either way, the summary of what is wrong opens in this browser when it is done.
      </span>
    </div>
  );
}

/** Under the provider buttons: what they are for, so the password form below reads as the technician's. */
function ProviderNote() {
  const oauth = useQuery({ queryKey: ["oauth"], queryFn: api.oauth, staleTime: Infinity });
  if (!oauth.data || oauth.data.providers.length === 0) return null;
  return (
    <p className="muted small">
      {oauth.data.signup
        ? "Use Discord or Google to see the runs you uploaded. Only the account's id is stored."
        : "Discord or Google work only for accounts the technician has linked."}
    </p>
  );
}

export function LoginPage() {
  const [params] = useSearchParams();
  const problem = PROBLEMS[params.get("problem") ?? ""];
  const diagnosing = useDiagnosing();
  const client = useQueryClient();
  const navigate = useNavigate();
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const login = useMutation({
    mutationFn: () => api.login({ username, password }),
    onSuccess: async () => {
      await client.invalidateQueries();
      // Signed in from the Test center's address: back to it.
      navigate(diagnosing ? "/bench" : "/");
    },
  });
  return (
    <form
      className="card stack narrow"
      onSubmit={(event) => {
        event.preventDefault();
        login.mutate();
      }}
    >
      <h1>Sign in</h1>
      {diagnosing && <DiagnosingNote action="Sign in" />}
      {problem && (
        <div className="notice warn" role="alert">
          <Icon name="warning" />
          <span className="grow">{problem}</span>
        </div>
      )}
      <ProviderButtons intent="login" />
      <ProviderNote />
      <p className="muted small">Sign in to see the runs, the work log and photos.</p>
      <label className="field">
        Username
        <input required autoFocus autoComplete="username" value={username} onChange={(event) => setUsername(event.target.value)} />
      </label>
      <label className="field">
        Password
        <input required type="password" autoComplete="current-password" value={password} onChange={(event) => setPassword(event.target.value)} />
      </label>
      <ErrorNotice key={login.submittedAt} error={login.error} />
      <button className="btn primary" disabled={login.isPending}>
        <Swap>{login.isPending ? "Signing in..." : "Sign in"}</Swap>
      </button>
    </form>
  );
}

export function SetupPage() {
  const client = useQueryClient();
  const diagnosing = useDiagnosing();
  const status = useQuery({ queryKey: ["auth"], queryFn: api.authStatus });
  // From this same PC under PC Doctor's launcher no code is asked for; from
  // another computer (or behind a proxy) it still is.
  const needCode = status.data?.setup_code_needed ?? true;
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [code, setCode] = useState("");
  // No second "type it again" box: showing it lets a typo be seen instead.
  const [show, setShow] = useState(false);
  const setup = useMutation({
    mutationFn: () => api.setup({ username, password, setup_code: needCode ? code : "" }),
    onSuccess: () => client.invalidateQueries(),
  });
  return (
    <form
      className="card stack narrow"
      onSubmit={(event) => {
        event.preventDefault();
        setup.mutate();
      }}
    >
      <h1>Welcome to PC Doctor</h1>
      <p className="muted small">Pick a name and a password to keep your runs private. You only do this once.</p>
      {diagnosing && <DiagnosingNote action="Make your account below" />}
      {needCode && (
        <label className="field">
          Setup code
          <span className="hint">
            Needed because this browser is on another computer. Open setup-code.txt in PC Doctor&apos;s data folder on
            the PC that runs it.
          </span>
          <input required autoFocus autoComplete="off" spellCheck={false} value={code} onChange={(event) => setCode(event.target.value)} />
        </label>
      )}
      <label className="field">
        Your name
        <span className="hint">You sign in with it, for example your first name or the shop&apos;s name.</span>
        <input required autoFocus={!needCode} autoComplete="username" maxLength={64} value={username} onChange={(event) => setUsername(event.target.value)} />
      </label>
      <label className="field">
        Password
        <span className="hint">At least 10 characters. A few random words work well.</span>
        <input
          required
          type={show ? "text" : "password"}
          minLength={10}
          autoComplete="new-password"
          value={password}
          onChange={(event) => setPassword(event.target.value)}
        />
      </label>
      <label className="small">
        <input type="checkbox" checked={show} onChange={(event) => setShow(event.target.checked)} /> Show the password
      </label>
      <ErrorNotice key={setup.submittedAt} error={setup.error} />
      <button className="btn primary" disabled={setup.isPending}>
        <Swap>{setup.isPending ? "Setting up..." : "Get started"}</Swap>
      </button>
    </form>
  );
}
