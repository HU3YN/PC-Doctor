// For a PC the collector cannot run on: read a photo of the error, or pick
// the symptom and get a checklist.
import { useMutation, useQuery } from "@tanstack/react-query";
import { useRef, useState } from "react";
import { Link } from "react-router-dom";

import { api, type NoBootSymptom, type PhotoReading } from "../api";
import { ErrorNotice, Icon, Loading, SimilarCases } from "../components/Bits";
import { StopCodeCard } from "./LookupPage";
import { Words } from "../components/Words";
import { Swap } from "../components/Motion";

function logLink(fields: Record<string, string>): string {
  return `/worklog/new?${new URLSearchParams(fields).toString()}`;
}

function PhotoResult({ reading, categories }: { reading: PhotoReading; categories: Record<string, string> }) {
  const codes = [...reading.stop_codes.map((code) => code.hex), ...reading.unknown_codes];
  const top = reading.stop_codes[0];
  const nothing = codes.length === 0 && reading.drivers.length === 0;
  return (
    <div className="stack-12">
      {nothing ? (
        <div className="notice warn">
          <Icon name="warning" />
          <span className="grow">
            No stop code could be read from this photo. Take it again closer, square on to the screen,
            with no glare and the code in focus. Or type the code into <Link to="/lookup">Look up</Link>.
          </span>
        </div>
      ) : (
        <div className="notice good">
          <Icon name="ok" />
          <span className="grow">
            Read from the photo: <b className="mono">{codes.join(", ") || "no stop code"}</b>
            {reading.drivers.length > 0 && (
              <>
                {" "}
                · blamed driver: <b className="mono">{reading.drivers.join(", ")}</b>
              </>
            )}
            . Check it against the screen - reading photos is not perfect.
          </span>
          <Link
            className="btn primary"
            to={logLink({
              title: top ? `Blue screen: ${top.name}` : `Error ${codes[0] ?? reading.drivers[0]}`,
              codes: codes.join(", "),
              category: top && top.category !== "other" ? top.category : "os",
              symptoms: reading.drivers.length > 0 ? `Blue screen names ${reading.drivers.join(", ")}.` : "",
            })}
          >
            Log this job
          </Link>
        </div>
      )}
      {reading.cases.length > 0 && (
        <div className="stack-8">
          <h3>You have seen this before</h3>
          <SimilarCases cases={reading.cases} />
        </div>
      )}
      {reading.stop_codes.map((code) => (
        <StopCodeCard key={code.code} code={code} categories={categories} />
      ))}
      {reading.unknown_codes.length > 0 && (
        <p className="muted small">
          <span className="mono">{reading.unknown_codes.join(", ")}</span> is not in the built-in stop-code
          list. Check it against the screen.
        </p>
      )}
      {reading.text && (
        <details>
          <summary>All the text read from the photo</summary>
          <pre className="entry-text small">{reading.text}</pre>
        </details>
      )}
    </div>
  );
}

function SymptomSection({
  symptom,
  categories,
  guest,
}: {
  symptom: NoBootSymptom;
  categories: Record<string, string>;
  guest: boolean;
}) {
  return (
    <section className="section">
      <div className="section-title">
        <h2>{symptom.title}</h2>
        <span className="muted">{categories[symptom.category] ?? symptom.category}</span>
      </div>
      <p className="prose">{symptom.meaning}</p>
      <div className="form-grid">
        <div>
          <b className="small">Usual causes, most likely first</b>
          <ol className="list">
            {symptom.causes.map((cause) => (
              <li key={cause}>{cause}</li>
            ))}
          </ol>
        </div>
        <div>
          <b className="small">What to try, in order</b>
          {(() => {
            // Steps up to the first technician one, the safety note, then the
            // rest numbered on (noboot.py "technician").
            const marked = new Set(symptom.technician ?? []);
            const split = marked.size ? Math.min(...marked) : symptom.checks.length;
            const step = (check: string, index: number) => (
              <li key={check}>
                {marked.has(index) && <span className="step-tag">Technician</span>} {check}
              </li>
            );
            return (
              <>
                {split > 0 && <ol className="list">{symptom.checks.slice(0, split).map((check, index) => step(check, index))}</ol>}
                {split < symptom.checks.length && (
                  <>
                    <div className="notice warn safety">
                      <Icon name="warning" />
                      <span className="grow">
                        Steps marked <b>Technician</b> mean opening the case, handling parts or typing repair commands.
                        Not comfortable with that? Stop here and take it to a repair shop. Before opening the case:
                        switch off at the wall, unplug it, hold the power button for 10 seconds, and touch bare metal
                        on the case before touching any part.
                      </span>
                    </div>
                    <ol className="list" start={split + 1}>
                      {symptom.checks.slice(split).map((check, index) => step(check, split + index))}
                    </ol>
                  </>
                )}
              </>
            );
          })()}
        </div>
      </div>
      <Words
        texts={[symptom.title, symptom.meaning, ...symptom.causes, ...symptom.checks]}
        id={`words-${symptom.key}`}
        level={3}
      />
      <p hidden={guest}>
        <Link className="btn" to={logLink({ title: symptom.title, category: symptom.category })}>
          Log this job
        </Link>
      </p>
    </section>
  );
}

/** `guest`: the checklist only. Photos are the master's business (QR inbox). */
export function DeadPcPage({ guest = false }: { guest?: boolean }) {
  const input = useRef<HTMLInputElement>(null);
  const [picked, setPicked] = useState("");
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const info = useQuery({ queryKey: ["collector"], queryFn: api.collector, enabled: !guest });
  const guide = useQuery({ queryKey: ["noboot"], queryFn: api.noBoot, staleTime: Infinity });
  const photo = useMutation({ mutationFn: api.readPhoto });
  const categories = meta.data?.categories ?? {};
  const symptom = guide.data?.find((item) => item.key === picked);

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Won&apos;t start</h1>
          <p className="sub">
            {guest
              ? "For a PC that does not start, or does not reach Windows. Pick what you see and get the checks to try, most likely cause first."
              : "For a PC that cannot run the collector: one that blue-screens before Windows loads, or does not start at all."}
          </p>
        </div>
      </div>

      <section className="section" hidden={guest}>
        <h2>It shows an error: take a photo</h2>
        <p className="prose">
          Photograph the blue screen with your phone and upload it. The stop code is read off the
          photo and looked up, along with any earlier job that had it. The photo is not stored. From a
          phone, the <Link to="/inbox">photo inbox</Link> is quicker: scan a QR code and snap.
        </p>
        {info.data && !info.data.photo_reading && (
          <div className="notice warn">
            <Icon name="warning" />
            <span className="grow">
              Photo reading is not installed on this server (it needs the Tesseract OCR program; the
              Docker version includes it). Type the code into <Link to="/lookup">Look up</Link> instead.
            </span>
          </div>
        )}
        <div className="row">
          <button className="btn primary" onClick={() => input.current?.click()} disabled={photo.isPending}>
            <Swap>{photo.isPending ? "Reading the photo..." : "Choose or take a photo"}</Swap>
          </button>
          <input
            ref={input}
            type="file"
            accept="image/*"
            capture="environment"
            hidden
            aria-label="Photo of the error screen"
            onChange={(event) => {
              const file = event.target.files?.[0];
              if (file) photo.mutate(file);
              event.target.value = "";
            }}
          />
          <span className="muted small">Fill the frame with the screen, square on, no glare.</span>
        </div>
        <ErrorNotice error={photo.error} />
        {photo.data && <PhotoResult reading={photo.data} categories={categories} />}
      </section>

      <section className="section">
        <h2>What do you see when you turn it on?</h2>
        <p className="muted small prose">
          Debug LEDs are small lights on many motherboards, labelled CPU, DRAM, VGA and BOOT.
          {guest && (
            <>
              {" "}
              A blue screen with a code? Type the code into <Link to="/lookup">Look up a stop code</Link>.
            </>
          )}
        </p>
        {guide.isLoading && <Loading what="Loading the checklist" />}
        <ErrorNotice error={guide.error} />
        <div className="row">
          {(guide.data ?? []).map((item) => (
            <button
              key={item.key}
              className={`btn wrap${guest ? " big" : ""}${item.key === picked ? " primary" : ""}`}
              aria-pressed={item.key === picked}
              onClick={() => setPicked(item.key === picked ? "" : item.key)}
            >
              {item.title}
            </button>
          ))}
        </div>
      </section>
      {symptom && <SymptomSection symptom={symptom} categories={categories} guest={guest} />}
    </div>
  );
}
