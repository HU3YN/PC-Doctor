import { termsIn } from "../glossary";

/** "Words on this page": the technical words in these texts, each with a
 *  plain meaning, closed until opened. Renders nothing when none appear. */
export function Words({
  texts,
  id,
  level = 2,
  section = false,
}: {
  texts: string[];
  id: string;
  level?: 2 | 3;
  /** Wrap it in its own page section, labelled by the heading. */
  section?: boolean;
}) {
  const terms = termsIn(texts);
  if (terms.length === 0) return null;
  const Heading = level === 2 ? "h2" : "h3";
  const body = (
    <details>
      <summary>
        <Heading id={id} className="inline-h2">
          Words on this page
        </Heading>{" "}
        <span className="muted">({terms.length})</span>
      </summary>
      <dl className="words">
        {terms.map((entry) => (
          <div key={entry.term}>
            <dt>{entry.term}</dt>
            <dd>{entry.meaning}</dd>
          </div>
        ))}
      </dl>
    </details>
  );
  return section ? (
    <section className="section" aria-labelledby={id}>
      {body}
    </section>
  ) : (
    body
  );
}
