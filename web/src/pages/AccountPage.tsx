// The master's account page: other ways to sign in, and who else has an account.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { useNavigate } from "react-router-dom";

import { api } from "../api";
import { ErrorNotice, Icon, TableWrap } from "../components/Bits";
import { formatDateTime } from "../format";
import { ProviderButtons } from "./AuthPages";
import { Swap } from "../components/Motion";

/** Change the password, and sign out on every browser. */
function Security() {
  const client = useQueryClient();
  const [current, setCurrent] = useState("");
  const [next, setNext] = useState("");
  const change = useMutation({
    mutationFn: () => api.changePassword({ current_password: current, new_password: next }),
    onSuccess: () => {
      setCurrent("");
      setNext("");
    },
  });
  const navigate = useNavigate();
  const everywhere = useMutation({
    mutationFn: api.logoutEverywhere,
    onSuccess: async () => {
      client.clear(); // forget everything the master had on screen, as Sign out does
      navigate("/");
      await client.invalidateQueries();
    },
  });
  return (
    <section className="section">
      <h2>Password and sessions</h2>
      <form
        className="stack-12"
        onSubmit={(event) => {
          event.preventDefault();
          change.mutate();
        }}
      >
        <label className="field">
          Current password
          <input className="w-label" type="password" required autoComplete="current-password" value={current} onChange={(e) => setCurrent(e.target.value)} />
        </label>
        <label className="field">
          New password (10 characters or more)
          <input className="w-label" type="password" required minLength={10} autoComplete="new-password" value={next} onChange={(e) => setNext(e.target.value)} />
        </label>
        <ErrorNotice error={change.error} />
        {change.isSuccess && (
          <div className="notice good" role="status">
            <Icon name="ok" />
            <span className="grow">Password changed. Every other browser has been signed out.</span>
          </div>
        )}
        <div>
          <button className="btn primary" disabled={change.isPending}>
            <Swap>{change.isPending ? "Changing..." : "Change password"}</Swap>
          </button>
        </div>
      </form>
      <p className="muted small prose mt-8">
        Lost a phone or used a shared computer? Sign out everywhere ends every session of this account, this one
        included.
      </p>
      <div>
        <button
          className="btn"
          disabled={everywhere.isPending}
          onClick={() => {
            if (window.confirm("Sign out on every browser, this one included?")) everywhere.mutate();
          }}
        >
          <Swap>{everywhere.isPending ? "Signing out..." : "Sign out everywhere"}</Swap>
        </button>
      </div>
      <ErrorNotice error={everywhere.error} />
    </section>
  );
}

export function AccountPage() {
  const client = useQueryClient();
  const oauth = useQuery({ queryKey: ["oauth"], queryFn: api.oauth, staleTime: Infinity });
  const identities = useQuery({ queryKey: ["identities"], queryFn: api.identities });
  const accounts = useQuery({ queryKey: ["accounts"], queryFn: api.accounts });
  const unlink = useMutation({
    mutationFn: (id: number) => api.unlinkIdentity(id),
    onSuccess: () => client.invalidateQueries({ queryKey: ["identities"] }),
  });
  const remove = useMutation({
    mutationFn: (id: number) => api.removeAccount(id),
    onSuccess: () => client.invalidateQueries({ queryKey: ["accounts"] }),
  });
  const configured = (oauth.data?.providers.length ?? 0) > 0;
  const members = (accounts.data ?? []).filter((account) => account.role !== "master");
  // Shown only when Discord or Google sign-in is set up, or something made
  // with it is still there to manage.
  const extras = configured || members.length > 0 || (identities.data ?? []).length > 0;

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Account</h1>
          <p className="sub">
            {extras
              ? "Your password, sign-in with Discord or Google, and the members who have their own account."
              : "Your password."}
          </p>
        </div>
      </div>
      <ErrorNotice error={identities.error ?? accounts.error ?? unlink.error ?? remove.error} />

      <Security />

      {/* Discord and Google sign-in are optional and off unless set up
          (docs/oauth.md). Without them, these sections stay out of the way. */}
      {extras && (
      <section className="section">
        <h2>Discord and Google sign-in</h2>
        {(identities.data ?? []).map((identity) => (
          <div key={identity.id} className="row">
            <span className="grow">
              {identity.provider} <span className="muted small">linked {formatDateTime(identity.linked_at)}</span>
            </span>
            <button className="btn quiet small" disabled={unlink.isPending} onClick={() => unlink.mutate(identity.id)}>
              Unlink
            </button>
          </div>
        ))}
        <ProviderButtons intent="link" />
        {configured && (
          <p className="muted small prose">
            Linking lets you sign in as the master with that account. Only its id is stored - no name, no email.
          </p>
        )}
      </section>
      )}

      {extras && (
      <section className="section">
        <h2>Members</h2>
        <p className="muted small prose">
          {oauth.data?.signup
            ? "Sign-up is open: anyone who signs in with Discord or Google gets a member account."
            : "Sign-up is closed (PCDOCTOR_OAUTH_SIGNUP is off): nobody new can make an account."}{" "}
          A member sees only the runs they uploaded - never the work log, photos or other runs.
        </p>
        {accounts.isSuccess && members.length === 0 && (
          <p className="muted">
            No members yet.{" "}
            {oauth.data?.signup
              ? "Anyone who signs in with Discord or Google appears here."
              : "To let people make one, turn on PCDOCTOR_OAUTH_SIGNUP."}
          </p>
        )}
        {members.length > 0 && (
          <TableWrap label="Member accounts">
            <table>
              <thead>
                <tr>
                  <th>Member</th>
                  <th>Signs in with</th>
                  <th>Since</th>
                  <th>
                <span className="sr-only">Action</span>
              </th>
                </tr>
              </thead>
              <tbody>
                {members.map((account) => (
                  <tr key={account.id}>
                    <td>{account.username}</td>
                    <td>{account.providers.join(", ")}</td>
                    <td className="muted">{formatDateTime(account.created_at)}</td>
                    <td>
                      <button
                        className="btn quiet small"
                        disabled={remove.isPending}
                        onClick={() => {
                          if (window.confirm("Remove this member? Their runs stay in your list.")) remove.mutate(account.id);
                        }}
                      >
                        Remove
                      </button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
        )}
      </section>
      )}
    </div>
  );
}
