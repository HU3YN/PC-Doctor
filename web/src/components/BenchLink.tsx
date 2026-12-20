// The way into the test center from the rest of the app: the "Tests" menu
// item, and a short pointer where a page used to send the technician to a
// button in the PC Doctor window. Both show only while a PC Doctor window on
// this PC is writing its status (GET /api/bench says available).
import { useQuery } from "@tanstack/react-query";
import type { ReactNode } from "react";
import { Link, NavLink } from "react-router-dom";

import { api } from "../api";

export function useBenchAvailable(enabled = true): boolean {
  const bench = useQuery({
    queryKey: ["bench-available"],
    queryFn: api.bench,
    enabled,
    // The menu only needs to know whether the window is there.
    refetchInterval: 30000,
    retry: false,
    select: (info) => info.available,
  });
  return bench.data === true;
}

export function BenchNavLink() {
  return useBenchAvailable() ? <NavLink to="/bench">Tests</NavLink> : null;
}

/** "the Test center" as a link when it is there, else the old words. */
export function BenchPointer({ fallback, enabled = true }: { fallback: ReactNode; enabled?: boolean }) {
  const available = useBenchAvailable(enabled);
  return available ? <Link to="/bench">the Test center</Link> : <>{fallback}</>;
}
