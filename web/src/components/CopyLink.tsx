import { useState } from "react";

import { Swap } from "./Motion";

function copyTheOldWay(text: string): boolean {
  const field = document.createElement("textarea");
  field.value = text;
  field.setAttribute("readonly", "");
  field.style.position = "fixed";
  field.style.opacity = "0";
  document.body.appendChild(field);
  field.select();
  try {
    return document.execCommand("copy");
  } catch {
    return false;
  } finally {
    field.remove();
  }
}

/** Copies this page's address. The browser can refuse (an insecure page or a
 *  denied permission); then the button says to copy it from the address bar. */
export function CopyLink({ url = window.location.href }: { url?: string }) {
  const [state, setState] = useState<"idle" | "copied" | "failed">("idle");
  async function copy() {
    let done = false;
    try {
      // Only on https or localhost; a dashboard on the home network is plain http.
      if (navigator.clipboard) {
        await navigator.clipboard.writeText(url);
        done = true;
      }
    } catch {
      done = false;
    }
    if (!done) done = copyTheOldWay(url);
    setState(done ? "copied" : "failed");
    window.setTimeout(() => setState("idle"), 2500);
  }
  return (
    <button className="btn small" onClick={() => void copy()} aria-live="polite">
      <Swap>{state === "copied" ? "Copied" : state === "failed" ? "Copy it from the address bar" : "Copy link"}</Swap>
    </button>
  );
}
