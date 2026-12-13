// The master's photo inbox: show a QR code, and photos arrive here read and
// matched to earlier jobs.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import QRCode from "qrcode";
import { useEffect, useState } from "react";
import { Link } from "react-router-dom";

import { api, type InboxPhoto } from "../api";
import { Chips, ErrorNotice, Icon, Loading, SimilarCases, TableWrap } from "../components/Bits";
import { formatDateTime } from "../format";
import { Swap } from "../components/Motion";
import { deleteLater, useHidden } from "../components/Undo";

function QrPanel() {
  const info = useQuery({ queryKey: ["collector"], queryFn: api.collector });
  const [label, setLabel] = useState("");
  const [image, setImage] = useState("");
  const [address, setAddress] = useState("");
  const client = useQueryClient();
  const create = useMutation({
    mutationFn: () => api.createPhotoLink(label),
    onSuccess: () => client.invalidateQueries({ queryKey: ["photo-links"] }),
  });
  const local = ["localhost", "127.0.0.1"].includes(window.location.hostname);
  // On the master itself the page is "localhost", which a phone cannot open:
  // use the computer's network address in the code instead.
  const lan = info.data?.lan_addresses[0];
  const port = window.location.port ? `:${window.location.port}` : "";
  const base = local && lan ? `${window.location.protocol}//${lan}${port}` : window.location.origin;
  const path = create.data?.path;

  useEffect(() => {
    if (!path) return;
    const url = base + path;
    setAddress(url);
    void QRCode.toDataURL(url, { width: 416, margin: 0 }).then(setImage);
  }, [path, base]);

  return (
    <section className="section">
      <h2>Get photos from a phone</h2>
      <p className="prose">
        Show a QR code, scan it with the phone&apos;s camera, and take the photo. It lands here, already
        read. No app and no sign-in on the phone.
      </p>
      <form
        className="row"
        onSubmit={(event) => {
          event.preventDefault();
          create.mutate();
        }}
      >
        <input
          className="search"
          value={label}
          maxLength={200}
          onChange={(event) => setLabel(event.target.value)}
          placeholder="What is it for? e.g. bench 2, no POST (optional)"
          aria-label="Label for these photos"
        />
        <button className="btn primary" disabled={create.isPending}>
          {image ? "New QR code" : "Show QR code"}
        </button>
      </form>
      <ErrorNotice error={create.error} />
      {image && path && (
        <div className="row-12 top">
          <img className="qr" src={image} alt="QR code for sending photos" />
          <div className="stack-8 grow">
            <p>Scan with the phone&apos;s camera. Works for 12 hours, for as many photos as you like.</p>
            <p className="small muted mono">{address}</p>
            {local && (
              <div className="notice warn">
                <Icon name="warning" />
                <span className="grow">
                  {lan
                    ? "The phone must be on the same network as this computer, and PC Doctor must have been started with -Lan."
                    : "This page is open as localhost, which a phone cannot reach. Start PC Doctor with -Lan (or host it) and open it by its network address."}
                </span>
              </div>
            )}
          </div>
        </div>
      )}
    </section>
  );
}

/** The phone links that still work, each with a way to revoke it early. */
function OpenLinks() {
  const client = useQueryClient();
  const links = useQuery({ queryKey: ["photo-links"], queryFn: api.photoLinks });
  const revoke = useMutation({
    mutationFn: (id: number) => api.revokePhotoLink(id),
    onSuccess: () => client.invalidateQueries({ queryKey: ["photo-links"] }),
  });
  if (links.error) return <ErrorNotice error={links.error} />;
  const items = links.data ?? [];
  if (items.length === 0) return null;
  return (
    <section className="section">
      <div className="section-title">
        <h2>Open phone links</h2>
        <span className="muted">{items.length}</span>
      </div>
      <p className="muted small prose">
        Each QR code works until it expires. Revoke one early if it was shared by mistake; photos already sent
        stay in the inbox.
      </p>
      <TableWrap label="Open phone links">
        <table>
          <thead>
            <tr>
              <th>Label</th>
              <th>Made</th>
              <th>Expires</th>
              <th>
                <span className="sr-only">Action</span>
              </th>
            </tr>
          </thead>
          <tbody>
            {items.map((link) => (
              <tr key={link.id}>
                <td>{link.label || <span className="muted">No label</span>}</td>
                <td>{formatDateTime(link.created_at)}</td>
                <td>{formatDateTime(link.expires_at)}</td>
                <td className="num">
                  <button
                    className="btn danger small"
                    disabled={revoke.isPending}
                    onClick={() => {
                      if (window.confirm("Revoke this link? The phone will no longer be able to send photos with it."))
                        revoke.mutate(link.id);
                    }}
                  >
                    Revoke link
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </TableWrap>
      <ErrorNotice error={revoke.error} />
    </section>
  );
}

function PhotoCard({ photo, aiAvailable }: { photo: InboxPhoto; aiAvailable: boolean }) {
  const client = useQueryClient();
  const refresh = () => client.invalidateQueries({ queryKey: ["inbox"] });
  const describe = useMutation({ mutationFn: () => api.describePhoto(photo.id), onSuccess: refresh });
  const remove = () =>
    deleteLater({
      key: `photo:${photo.id}`,
      text: "Deleted the photo",
      commit: async (keepalive) => {
        await api.deletePhoto(photo.id, keepalive ? { keepalive } : undefined);
        await client.invalidateQueries({ queryKey: ["inbox"] });
      },
      restore: () => void client.invalidateQueries({ queryKey: ["inbox"] }),
    });
  const codes = [...photo.stop_codes.map((code) => code.hex), ...photo.unknown_codes, ...(photo.ai?.error_codes ?? [])];
  const unique = [...new Set(codes)];
  const top = photo.stop_codes[0];
  const title = top ? `Blue screen: ${top.name}` : (photo.ai?.summary.slice(0, 90) ?? photo.label);
  const category = top && top.category !== "other" ? top.category : photo.ai?.category || "other";
  const logParams = new URLSearchParams({ photo: photo.id, title, codes: unique.join(", "), category });

  return (
    <div className="card photo-card">
      <a href={`/api/inbox/${photo.id}/image`} target="_blank" rel="noreferrer">
        <img src={`/api/inbox/${photo.id}/image`} alt="Photo sent from a phone" loading="lazy" />
      </a>
      <div className="stack-8">
        <div className="row">
          <span className="muted small grow">
            {formatDateTime(photo.created_at)}
            {photo.label ? ` · ${photo.label}` : ""}
          </span>
          {photo.work_log_id ? (
            <Link className="btn" to={`/worklog/${photo.work_log_id}`}>
              Open work-log entry
            </Link>
          ) : (
            <Link className="btn primary" to={`/worklog/new?${logParams.toString()}`}>
              Log this job
            </Link>
          )}
          <button
            className="btn danger"
            onClick={remove}
          >
            Delete
          </button>
        </div>
        {photo.stop_codes.map((code) => (
          <div key={code.code}>
            <b>
              <span className="mono">{code.hex}</span> <span className="mono">{code.name}</span>
            </b>
            {code.meaning && <span> - {code.meaning}</span>}
            {code.checks.length > 0 && <div className="small muted">First check: {code.checks[0]}</div>}
          </div>
        ))}
        {photo.stop_codes.length === 0 && !photo.ai && (
          <p className="muted small">
            No stop code could be read automatically.
            {photo.text ? "" : " No text was found in the photo."}
            {aiAvailable ? " Describe it with AI, or read it off the photo yourself." : " Read it off the photo yourself."}
          </p>
        )}
        <Chips items={[...photo.unknown_codes, ...photo.drivers]} code />
        {photo.ai && (
          <div className="notice">
            <Icon name="info" />
            <div className="stack-4 grow">
              <b className="small">AI description - check it against the photo</b>
              <p>{photo.ai.summary}</p>
              {photo.ai.observations.length > 0 && (
                <ul className="list">
                  {photo.ai.observations.map((item) => (
                    <li key={item}>{item}</li>
                  ))}
                </ul>
              )}
              {photo.ai.next_checks.length > 0 && (
                <p className="small">
                  <b>Try:</b> {photo.ai.next_checks.join(" · ")}
                </p>
              )}
              {photo.ai.uncertain.length > 0 && (
                <p className="small muted">Could not make out: {photo.ai.uncertain.join("; ")}</p>
              )}
            </div>
          </div>
        )}
        {aiAvailable && !photo.ai && (
          <div className="row">
            <button className="btn" disabled={describe.isPending} onClick={() => describe.mutate()}>
              <Swap>{describe.isPending ? "Describing..." : "Describe with AI"}</Swap>
            </button>
            <span className="muted small">Sends this photo to the AI provider.</span>
          </div>
        )}
        <ErrorNotice error={describe.error} />
        {photo.cases.length > 0 && (
          <div className="stack-8">
            <h3>You have seen this before</h3>
            <SimilarCases cases={photo.cases} />
          </div>
        )}
      </div>
    </div>
  );
}

export function InboxPage() {
  // New photos show up by themselves while the page is open.
  const inbox = useQuery({ queryKey: ["inbox"], queryFn: api.inbox, refetchInterval: 4000 });
  const assist = useQuery({ queryKey: ["assist"], queryFn: api.assist, staleTime: Infinity });
  const hidden = useHidden(); // deleted, waiting out the undo time
  const items = (inbox.data?.items ?? []).filter((photo) => !hidden.has(`photo:${photo.id}`));
  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Photo inbox</h1>
          <p className="sub">
            For PCs that will not start: photos of the error screen, the motherboard&apos;s LEDs or a
            damaged part, sent straight from a phone.
          </p>
        </div>
        <Link className="btn" to="/wont-start">
          No-boot checklist
        </Link>
      </div>
      <QrPanel />
      <OpenLinks />
      <section className="section">
        <div className="section-title">
          <h2>Photos</h2>
          {items.length > 0 && <span className="muted">{items.length}</span>}
        </div>
        <ErrorNotice error={inbox.error} />
        {inbox.isLoading && <Loading what="Loading photos" />}
        {inbox.isSuccess && items.length === 0 && (
          <div className="empty">
            <p>
              <b>No photos yet.</b> Show the QR code above and scan it with a phone. Photos appear here within
              seconds.
            </p>
          </div>
        )}
        {items.map((photo) => (
          <PhotoCard key={photo.id} photo={photo} aiAvailable={Boolean(assist.data?.available)} />
        ))}
        {assist.data && !assist.data.available && items.length > 0 && (
          <p className="muted small">
            The AI helper is off (no API key on this server), so photos are read by OCR only: stop codes on
            screens, not LEDs or damage.
          </p>
        )}
      </section>
    </div>
  );
}
