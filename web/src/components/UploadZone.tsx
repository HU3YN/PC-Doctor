import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useEffect, useRef, useState } from "react";
import { useNavigate } from "react-router-dom";

import { api } from "../api";
import { rememberCheck } from "../myChecks";
import { ErrorNotice, Icon } from "./Bits";
import { Swap } from "./Motion";

/** The drop zone that takes files dropped anywhere on the page: the first
 *  one mounted, so a page with two never uploads a file twice. */
let pageOwner: symbol | null = null;

function carriesFiles(event: DragEvent): boolean {
  return Array.from(event.dataTransfer?.types ?? []).includes("Files");
}

/** Drop a collector zip (or a PresentMon CSV) to upload and open its diagnosis.
 *  A file dropped anywhere on the page counts too: missing the box would
 *  otherwise make the browser open or download the zip. */
export function UploadZone() {
  const input = useRef<HTMLInputElement>(null);
  const [over, setOver] = useState(false);
  const navigate = useNavigate();
  const client = useQueryClient();

  const upload = useMutation({
    mutationFn: async (files: File[]) => {
      // Several files can be dropped at once; they are uploaded one by one.
      const results = [];
      for (const file of files) {
        const result = await api.uploadRun(file);
        // A guest's own checks, so a later check can be compared with them.
        // Remembered at once: a later file that fails must not lose the link
        // to one already stored.
        if (result.share_key) {
          rememberCheck({ key: result.share_key, at: result.run.captured_at ?? result.run.created_at });
        }
        results.push(result);
      }
      return results;
    },
    // Also after a failure: the files before the one that failed are stored.
    onSettled: () => {
      void client.invalidateQueries({ queryKey: ["runs"] });
      void client.invalidateQueries({ queryKey: ["stats"] });
    },
    onSuccess: (results) => {
      const only = results.length === 1 ? results[0] : undefined;
      // A guest gets a private link to their one run; the master opens it by id.
      if (only) navigate(only.share_key ? `/r/${only.share_key}` : `/runs/${only.run.id}`);
    },
  });

  function send(list: FileList | null) {
    const files = Array.from(list ?? []);
    if (files.length > 0) upload.mutate(files);
  }
  const sendRef = useRef(send);
  sendRef.current = send;

  useEffect(() => {
    const me = Symbol("upload zone");
    if (pageOwner) return undefined;
    pageOwner = me;
    const onDragOver = (event: DragEvent) => {
      if (!carriesFiles(event)) return;
      event.preventDefault();
      setOver(true);
    };
    const onDragLeave = (event: DragEvent) => {
      // Leaving the window, not just moving between elements: Safari gives
      // no relatedTarget for those either, so check the pointer left the page.
      const outside =
        event.clientX <= 0 || event.clientY <= 0 || event.clientX >= window.innerWidth || event.clientY >= window.innerHeight;
      if (event.relatedTarget === null && outside) setOver(false);
    };
    const onDrop = (event: DragEvent) => {
      if (!carriesFiles(event) || event.defaultPrevented) return;
      event.preventDefault();
      setOver(false);
      sendRef.current(event.dataTransfer?.files ?? null);
    };
    window.addEventListener("dragover", onDragOver);
    window.addEventListener("dragleave", onDragLeave);
    window.addEventListener("drop", onDrop);
    return () => {
      window.removeEventListener("dragover", onDragOver);
      window.removeEventListener("dragleave", onDragLeave);
      window.removeEventListener("drop", onDrop);
      if (pageOwner === me) pageOwner = null;
    };
  }, []);

  return (
    <div className="stack-8">
      <div
        className={over ? "dropzone over" : "dropzone"}
        role="button"
        tabIndex={0}
        // No aria-label: the button is named by the words it shows (WCAG 2.5.3).
        onClick={() => input.current?.click()}
        onKeyDown={(event) => {
          if (event.key === "Enter" || event.key === " ") {
            event.preventDefault();
            input.current?.click();
          }
        }}
        onDragOver={(event) => {
          event.preventDefault();
          setOver(true);
        }}
        onDragLeave={() => setOver(false)}
        onDrop={(event) => {
          event.preventDefault();
          setOver(false);
          send(event.dataTransfer.files);
        }}
      >
        <strong><Swap>{upload.isPending ? "Uploading and analysing..." : "Drop the result zip here, or click to choose it"}</Swap></strong>
        <span className="muted small">
          The <code>PCDoctor-run-....zip</code> file. A PresentMon <code>.csv</code> also works.
        </span>
        <input
          ref={input}
          type="file"
          accept=".zip,.csv"
          multiple
          hidden
          onChange={(event) => {
            send(event.target.files);
            event.target.value = "";
          }}
        />
      </div>
      <ErrorNotice error={upload.error} />
      {upload.isSuccess && upload.data.length > 1 && (
        <div className="notice good" role="status">
          <Icon name="ok" />
          <span className="grow">{upload.data.length} runs uploaded and analysed.</span>
        </div>
      )}
    </div>
  );
}
