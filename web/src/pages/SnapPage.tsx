// What a phone sees after scanning the master's QR code: one big button.
// No sign-in. It can send photos and nothing else.
import { useMutation, useQuery } from "@tanstack/react-query";
import { useRef, useState } from "react";
import { useParams } from "react-router-dom";

import { api } from "../api";
import { ErrorNotice, Icon, Loading } from "../components/Bits";
import { Swap } from "../components/Motion";

export function SnapPage() {
  const { token = "" } = useParams();
  const input = useRef<HTMLInputElement>(null);
  const [sent, setSent] = useState(0);
  const link = useQuery({ queryKey: ["photo-link", token], queryFn: () => api.photoLink(token), retry: false });
  const send = useMutation({
    // Counted one by one: when a later photo fails, the ones before it are
    // on the master already and must not look unsent (and be sent twice).
    mutationFn: async (files: File[]) => {
      for (const file of files) {
        await api.sendPhoto(token, file);
        setSent((total) => total + 1);
      }
    },
  });

  if (link.isLoading) return <Loading what="Checking the link" />;
  if (link.error) {
    return (
      <div className="snap stack">
        <h1>This link has expired</h1>
        <p>Ask for a new QR code on the master computer and scan that one.</p>
      </div>
    );
  }
  return (
    <div className="snap stack">
      <h1>Send a photo to PC Doctor</h1>
      {link.data?.label && <p className="muted">For: {link.data.label}</p>}
      <button className="btn big primary" disabled={send.isPending} onClick={() => input.current?.click()}>
        <Swap>{send.isPending ? "Sending..." : sent > 0 ? "Take another photo" : "Take a photo"}</Swap>
      </button>
      <input
        ref={input}
        type="file"
        accept="image/*"
        capture="environment"
        multiple
        hidden
        aria-label="Photo"
        onChange={(event) => {
          const files = Array.from(event.target.files ?? []);
          if (files.length > 0) send.mutate(files);
          event.target.value = "";
        }}
      />
      {sent > 0 && !send.isPending && (
        <div className="notice good" role="status">
          <Icon name="ok" />
          <span className="grow">
            {sent === 1 ? "1 photo sent. It is" : `${sent} photos sent. They are`} on the master computer now.
          </span>
        </div>
      )}
      <ErrorNotice error={send.error} />
      <p className="muted small">
        Error screen: fill the frame, square on, no glare. Motherboard: get the lit LEDs or the code
        display in focus. Photograph the PC, not people or paperwork.
      </p>
    </div>
  );
}
