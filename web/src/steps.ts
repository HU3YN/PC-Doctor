import type { Finding } from "./api";

export interface StepsToShow {
  /** Steps not already listed by an earlier finding in the same list. */
  steps: string[];
  /** How many of this finding's steps an earlier finding already listed. */
  repeated: number;
}

function normal(step: string): string {
  return step.trim().replace(/\s+/g, " ").toLowerCase();
}

/** Related findings often share steps (a hot CPU and a throttling CPU both
 *  say "check the cooler"). List each step once, at the first finding that
 *  has it, and count the rest so the page can say they are above. */
export function stepsPerFinding(findings: Finding[]): StepsToShow[] {
  const seen = new Set<string>();
  return findings.map((finding) => {
    const steps: string[] = [];
    let repeated = 0;
    for (const step of finding.next_checks) {
      const key = normal(step);
      if (seen.has(key)) {
        repeated += 1;
      } else {
        seen.add(key);
        steps.push(step);
      }
    }
    return { steps, repeated };
  });
}
