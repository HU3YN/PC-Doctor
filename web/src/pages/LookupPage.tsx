// One box for "what is this?": a stop code, or (for the owner, who has a
// work log to search) a description of a problem.
import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { Link } from "react-router-dom";

import { api, type StopCode } from "../api";
import { ErrorNotice, SimilarCases } from "../components/Bits";
import { Words } from "../components/Words";
import { looksLikeStopCode } from "../lookup";
import { useDebounced } from "../useDebounced";

/** One stop code. `folded`: closed to its name and one-line meaning until
 *  opened, for the list shown before anything is typed. */
export function StopCodeCard({
  code,
  categories,
  folded = false,
}: {
  code: StopCode;
  categories: Record<string, string>;
  folded?: boolean;
}) {
  const head = (
    <div className="row grow">
      <span className="chip code">{code.hex}</span>
      <h3 className="grow mono wrap-anywhere">{code.name}</h3>
      {code.meaning && <span className="chip">{categories[code.category] ?? code.category}</span>}
    </div>
  );
  if (folded && code.meaning) {
    return (
      <details className="card stop-fold">
        <summary>
          <span className="stack-4 grow">
            {head}
            <span className="prose summary-meaning">{code.meaning}</span>
          </span>
        </summary>
        <StopCodeBody code={code} />
      </details>
    );
  }
  return (
    <div className="card stack-8">
      {head}
      <StopCodeBody code={code} />
    </div>
  );
}

function StopCodeBody({ code }: { code: StopCode }) {
  return (
    <>
      {code.meaning ? (
        <>
          <p className="prose">{code.meaning}</p>
          {code.hardware_likely && <p className="small muted">Usually a hardware fault rather than software.</p>}
          <div className="form-grid">
            <div>
              <b className="small">Usual causes, most likely first</b>
              <ol className="list">
                {code.causes.map((cause) => (
                  <li key={cause}>{cause}</li>
                ))}
              </ol>
            </div>
            <div>
              <b className="small">What to check</b>
              <ol className="list">
                {code.checks.map((check) => (
                  <li key={check}>{check}</li>
                ))}
              </ol>
            </div>
          </div>
        </>
      ) : (
        <p className="muted small">No written guidance for this code yet - the name is from the Windows SDK.</p>
      )}
    </>
  );
}

/** No stop code matched. A mistyped code gets "check it"; words get the two
 *  pages that help with a problem described in words, since this box only
 *  knows stop codes. */
function NoMatch({ words, checkTo, checkLabel }: { words: boolean; checkTo: string; checkLabel: string }) {
  if (!words) {
    return (
      <p className="muted small prose">
        No stop code matches. Check the code against the screen: it starts with 0x, or is a name in
        capitals such as VIDEO_TDR_FAILURE.
      </p>
    );
  }
  return (
    <div className="stack-8 prose">
      <p>No stop code matches those words. This box only finds blue-screen stop codes.</p>
      <ul className="list">
        <li>
          If the PC still runs, the collector checks it and tells you what is wrong:{" "}
          <Link to={checkTo}>{checkLabel}</Link>.
        </li>
        <li>
          If the PC will not start, <Link to="/wont-start">Won&apos;t start</Link>: pick what you see
          and get a checklist.
        </li>
      </ul>
    </div>
  );
}

export function LookupPage() {
  const [text, setText] = useState("");
  const q = useDebounced(text.trim(), 300);
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const codes = useQuery({
    queryKey: ["stopcodes", q],
    queryFn: () => api.stopCodes(q),
    placeholderData: (previous) => previous,
  });
  const auth = useQuery({ queryKey: ["auth"], queryFn: api.authStatus });
  // Only the owner has a work log to search (members get a 403 there).
  const master = auth.data?.role === "master";
  const member = auth.data?.role === "member";
  const cases = useQuery({
    queryKey: ["lookup-cases", q],
    enabled: master && q.length >= 3,
    queryFn: () => api.similar({ text: q, codes: /^(0x)?[0-9a-f]{2,8}$/i.test(q) ? [q.startsWith("0") ? q : `0x${q}`] : [], limit: 6 }),
    placeholderData: (previous) => previous,
  });
  const categories = meta.data?.categories ?? {};
  const found = codes.data ?? [];

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>{master ? "Look up" : "Look up a stop code"}</h1>
          <p className="sub">
            {master
              ? "Type a stop code or describe the problem. You get what it means, where to look first, and the times you have fixed it before."
              : "Type the stop code from a blue screen. You get what it means and where to look first."}
          </p>
        </div>
      </div>
      <div className="stack-8">
        <input
          className="search"
          type="search"
          autoFocus
          placeholder={master ? "0x124, VIDEO_TDR, or: restarts under load" : "0x124 or VIDEO_TDR_FAILURE"}
          aria-label={master ? "Stop code or problem" : "Stop code"}
          value={text}
          onChange={(event) => setText(event.target.value)}
        />
        {!master && (
          <p className="small muted prose">
            A stop code is the code Windows shows on a blue screen when it crashes, for example{" "}
            <code>0x124</code> or <code>VIDEO_TDR_FAILURE</code>. It names the kind of fault.
          </p>
        )}
      </div>
      <ErrorNotice error={codes.error ?? cases.error} />

      {master && q.length >= 3 && (
        <section className="section">
          <h2>From your work log</h2>
          <SimilarCases cases={cases.data ?? []} empty="Nothing in your work log matches yet." />
        </section>
      )}

      <section className="section">
        <h2>{q ? "Blue-screen stop codes" : "Common blue-screen stop codes"}</h2>
        {!q && found.length > 0 && <p className="muted small">Open one to see the usual causes and what to check.</p>}
        {found.length === 0 && codes.isSuccess && (
          <NoMatch words={!looksLikeStopCode(q)} checkTo={master ? "/get" : "/"} checkLabel={master ? "Get the collector" : member ? "My runs" : "Check a PC"} />
        )}
        {found.map((code) => (
          <StopCodeCard key={code.code} code={code} categories={categories} folded={!q} />
        ))}
      </section>
      <Words
        texts={found.flatMap((code) => [code.name, code.meaning, ...code.causes, ...code.checks])}
        id="words"
        section
      />
    </div>
  );
}
