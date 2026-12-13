// Small motion pieces: a number that counts up to its value, and the
// sliding line under the active page in the top menu. Both stand still when
// the viewer asks for reduced motion (and in tests, which have no matchMedia).
import { useEffect, useLayoutEffect, useState, type MouseEvent, type RefObject } from "react";
import { flushSync } from "react-dom";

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

/** Words that change in place (a button going from "Save" to "Saving..."):
 *  the new words rise in instead of jumping. Keyed on the text, so each
 *  change starts the animation again. */
export function Swap({ children }: { children: string }) {
  return (
    <span key={children} className="swap">
      {children}
    </span>
  );
}

/** A click on a top-menu link: change the page inside a view transition,
 *  sliding the way of the tab (left or right of the current one; the rules
 *  in styles.css read html[data-slide]). Runs in the capture phase, before
 *  the link's own handler, and leaves the click alone (the link then works
 *  as before) for modified clicks, the Tools menu, reduced motion and
 *  browsers without view transitions. */
export function slideTo(event: MouseEvent<HTMLElement>, navigate: (to: string) => void) {
  const link = (event.target as HTMLElement).closest("a");
  if (!link || link.closest(".menu")) return;
  if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  if (!("startViewTransition" in document) || !motionAllowed()) return;
  const items = Array.from(event.currentTarget.querySelectorAll<HTMLElement>(":scope > a, :scope > details"));
  const to = items.indexOf(link);
  const from = items.findIndex((item) => item.matches("a.active, details.active"));
  if (to === -1 || to === from) return;
  event.preventDefault();
  document.documentElement.dataset.slide = from === -1 ? "none" : to > from ? "forward" : "back";
  const href = link.getAttribute("href") ?? "/";
  document.startViewTransition(() => flushSync(() => navigate(href)));
}
