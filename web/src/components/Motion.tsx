// Small motion pieces: a number that counts up to its value, and the
// sliding line under the active page in the top menu. Both stand still when
// the viewer asks for reduced motion (and in tests, which have no matchMedia).
import { useEffect, useLayoutEffect, useState, type RefObject } from "react";

function motionAllowed(): boolean {
  return typeof window !== "undefined" && typeof window.matchMedia === "function" && !window.matchMedia("(prefers-reduced-motion: reduce)").matches;
}

const NUMBER = /^(\d{1,3}(?:,\d{3})*|\d+)(\.\d+)?$/;

/** Shows `value` (already formatted, e.g. "5,224" or "47.9"), counting up to
 *  it over about half a second when it first appears. Anything that is not
 *  a plain number ("-", "2 of 3") is shown as it is. Screen readers get the
 *  final value only. */
export function CountUp({ value }: { value: string }) {
  const match = NUMBER.exec(value);
  const target = match ? Number(value.replace(/,/g, "")) : NaN;
  const decimals = match?.[2] ? match[2].length - 1 : 0;
  const grouped = value.includes(",");
  const animate = match !== null && target > 0 && motionAllowed();
  const [shown, setShown] = useState(animate ? 0 : target);

  useEffect(() => {
    if (!animate) return;
    let frame = 0;
    const start = performance.now();
    const step = (now: number) => {
      const t = Math.min((now - start) / 600, 1);
      const eased = 1 - Math.pow(1 - t, 3);
      setShown(target * eased);
      if (t < 1) frame = requestAnimationFrame(step);
    };
    frame = requestAnimationFrame(step);
    return () => cancelAnimationFrame(frame);
  }, [animate, target]);

  if (!match) return <>{value}</>;
  const text = animate
    ? shown.toLocaleString("en-US", { minimumFractionDigits: decimals, maximumFractionDigits: decimals, useGrouping: grouped })
    : value;
  return (
    <>
      <span aria-hidden="true">{text}</span>
      <span className="sr-only">{value}</span>
    </>
  );
}

/** Places one orange line under the active link of a nav and moves it when
 *  the page changes, instead of each link drawing its own. Returns the style
 *  for the line, or null until it has measured (the links then keep their
 *  own underline). */
export function useNavIndicator(nav: RefObject<HTMLElement | null>, key: string) {
  const [line, setLine] = useState<{ left: number; width: number } | null>(null);
  useLayoutEffect(() => {
    const element = nav.current;
    if (!element) return;
    const measure = () => {
      const active = element.querySelector<HTMLElement>(":scope > a.active, :scope > details.active > summary");
      if (!active) return setLine(null);
      const box = active.closest("details") ?? active;
      setLine({ left: (box as HTMLElement).offsetLeft, width: (box as HTMLElement).offsetWidth });
    };
    measure();
    if (typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver(measure);
    observer.observe(element);
    return () => observer.disconnect();
  }, [nav, key]);
  return line;
}
