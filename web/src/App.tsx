import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { lazy, Suspense, useEffect, useRef, useState } from "react";
import { Link, NavLink, Route, Routes, useLocation, useNavigate } from "react-router-dom";

import { api } from "./api";
import { ErrorNotice, Gone, Loading } from "./components/Bits";
import { ErrorBoundary } from "./components/ErrorBoundary";
import { slideTo, useNavIndicator } from "./components/Motion";
import { AccountPage } from "./pages/AccountPage";
import { BoardPage } from "./pages/BoardPage";
import { LoginPage, SetupPage } from "./pages/AuthPages";
import { DeadPcPage } from "./pages/DeadPcPage";
import { GetCollectorPage } from "./pages/GetCollectorPage";
import { GuestHome } from "./pages/GuestHome";
import { LookupPage } from "./pages/LookupPage";
import { MemberHome } from "./pages/MemberHome";
import { RunsPage } from "./pages/RunsPage";
import { SnapPage } from "./pages/SnapPage";
import { WorkLogEntryPage } from "./pages/WorkLogEntryPage";
import { WorkLogFormPage } from "./pages/WorkLogFormPage";
import { WorkLogPage } from "./pages/WorkLogPage";
import { UndoBar } from "./components/Undo";
import { BenchNavLink } from "./components/BenchLink";

// The pages with charts (Recharts) or the QR code library load on first
// use, so the runs list, guest page and phone page stay small.
const RunPage = lazy(() => import("./pages/RunPage").then((m) => ({ default: m.RunPage })));
const LivePage = lazy(() => import("./pages/LivePage").then((m) => ({ default: m.LivePage })));
const LiveListPage = lazy(() => import("./pages/LivePage").then((m) => ({ default: m.LiveListPage })));
const ComparePage = lazy(() => import("./pages/ComparePage").then((m) => ({ default: m.ComparePage })));
const ReportPage = lazy(() => import("./pages/ReportPage").then((m) => ({ default: m.ReportPage })));
const CompareReportPage = lazy(() =>
  import("./pages/ReportPage").then((m) => ({ default: m.CompareReportPage })),
);
const DeviceTestsPage = lazy(() =>
  import("./pages/DeviceTestsPage").then((m) => ({ default: m.DeviceTestsPage })),
);
const ClaimTagPage = lazy(() => import("./pages/ClaimTagPage").then((m) => ({ default: m.ClaimTagPage })));
const BenchPage = lazy(() => import("./pages/BenchPage").then((m) => ({ default: m.BenchPage })));
const HealthPage = lazy(() => import("./pages/HealthPage").then((m) => ({ default: m.HealthPage })));
const InboxPage = lazy(() => import("./pages/InboxPage").then((m) => ({ default: m.InboxPage })));

function Footer({ master }: { master: boolean }) {
  const client = useQueryClient();
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const stats = useQuery({ queryKey: ["stats"], queryFn: api.stats, enabled: master });
  const clear = useMutation({ mutationFn: api.clearDemo, onSuccess: () => client.invalidateQueries() });
  const demo = (stats.data?.demo_runs ?? 0) + (stats.data?.demo_work_log ?? 0);
  return (
    <footer className="footer">
      <span>
        PC Doctor {meta.data?.version} · rules {meta.data?.rules_version} ·{" "}
        {meta.data?.rules.length ?? "-"} fault types
      </span>
      {master && demo > 0 && (
        <span className="row">
          Demo data is loaded (made-up runs and work-log entries).
          <button className="btn quiet" onClick={() => clear.mutate()} disabled={clear.isPending}>
            Remove demo data
          </button>
        </span>
      )}
    </footer>
  );
}

const TOOLS = [
  { to: "/lookup", label: "Look up a stop code" },
  { to: "/wont-start", label: "Won't start" },
  { to: "/device-tests", label: "Device tests" },
  { to: "/get", label: "Get the collector" },
];

/** The master's less-used pages, under one "Tools" menu. Closes on a click
 *  outside, on Escape and when a page is picked. */
function ToolsMenu() {
  const location = useLocation();
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDetailsElement>(null);
  const here = TOOLS.some((tool) => location.pathname.startsWith(tool.to));
  useEffect(() => setOpen(false), [location.pathname]);
  useEffect(() => {
    if (!open) return;
    const outside = (event: MouseEvent) => {
      if (box.current && !box.current.contains(event.target as Node)) setOpen(false);
    };
    const escape = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        setOpen(false);
        box.current?.querySelector("summary")?.focus();
      }
    };
    document.addEventListener("mousedown", outside);
    document.addEventListener("keydown", escape);
    return () => {
      document.removeEventListener("mousedown", outside);
      document.removeEventListener("keydown", escape);
    };
  }, [open]);
  return (
    <details
      ref={box}
      className={here ? "active" : undefined}
      open={open}
      onToggle={(event) => setOpen(event.currentTarget.open)}
      // Tabbing past the last item closes the menu, so it never covers the
      // element that has the focus.
      onBlur={(event) => {
        if (open && !event.currentTarget.contains(event.relatedTarget as Node | null)) setOpen(false);
      }}
    >
      <summary>Tools</summary>
      <div className="menu">
        {TOOLS.map((tool) => (
          <NavLink key={tool.to} to={tool.to}>
            {tool.label}
          </NavLink>
        ))}
      </div>
    </details>
  );
}

function NotFound() {
  return (
    <Gone
      title="Page not found"
      text="There is nothing at this address. It may have been typed wrong, or the page has moved."
      back="/"
      backLabel="Back to the start"
    />
  );
}

export function App() {
  const client = useQueryClient();
  const location = useLocation();
  const auth = useQuery({ queryKey: ["auth"], queryFn: api.authStatus });
  const navRef = useRef<HTMLElement>(null);
  const line = useNavIndicator(navRef, `${location.pathname} ${auth.data?.role ?? ""}`);
  const navLine = line && (
    <span className="nav-line" aria-hidden="true" style={{ width: line.width, transform: `translateX(${line.left}px)` }} />
  );
  const inbox = useQuery({
    queryKey: ["inbox"],
    queryFn: api.inbox,
    enabled: auth.data?.role === "master",
    refetchInterval: 15000,
  });
  const navigate = useNavigate();
  const logout = useMutation({
    mutationFn: api.logout,
    onSuccess: async () => {
      client.clear(); // forget everything the master had on screen
      navigate("/");
      await client.invalidateQueries();
    },
  });

  // The phone page stands alone: no menu, nothing to tap by mistake.
  if (location.pathname.startsWith("/snap/")) {
    return (
      <main>
        <ErrorBoundary key={location.pathname}>
          <Routes>
            <Route path="/snap/:token" element={<SnapPage />} />
          </Routes>
        </ErrorBoundary>
      </main>
    );
  }
  if (auth.isLoading) {
    return (
      <main>
        <Loading />
      </main>
    );
  }
  if (auth.error || !auth.data) {
    return (
      <main>
        <ErrorNotice error={auth.error ?? "Cannot reach the PC Doctor server."} />
      </main>
    );
  }
  // Signed in is not enough: a member sees only their own runs.
  const master = auth.data.role === "master";
  const member = auth.data.signed_in && !master;
  const waiting = inbox.data?.waiting ?? 0;

  return (
    <>
      <header className="topbar">
        <div className="topbar-inner">
          <Link to="/" className="brand">
            <img src="/logo.svg" alt="" width="24" height="24" />
            PC Doctor
          </Link>
          {master ? (
            <nav ref={navRef} className={line ? "nav slides" : "nav"} aria-label="Main" onClickCapture={(event) => slideTo(event, navigate)}>
              {navLine}
              <NavLink to="/" end>
                Runs
              </NavLink>
              <NavLink to="/board">Board</NavLink>
              <NavLink to="/worklog">Work log</NavLink>
              <NavLink to="/inbox">Photos{waiting > 0 ? ` (${waiting})` : ""}</NavLink>
              <NavLink to="/live">Monitor</NavLink>
              <BenchNavLink />
              <ToolsMenu />
              <NavLink to="/account">Account</NavLink>
            </nav>
          ) : (
            <nav ref={navRef} className={line ? "nav slides" : "nav"} aria-label="Main" onClickCapture={(event) => slideTo(event, navigate)}>
              {navLine}
              <NavLink to="/" end>
                {member ? "My runs" : "Check a PC"}
              </NavLink>
              <NavLink to="/lookup">Look up a stop code</NavLink>
              <NavLink to="/wont-start">Won&apos;t start</NavLink>
            </nav>
          )}
          {master ? (
            <span className="topbar-end">
              <Link to="/worklog/new" className="btn small">
                Log a job
              </Link>
              <span className="who">{auth.data.username}</span>
              <button className="btn quiet small" onClick={() => logout.mutate()}>
                Sign out
              </button>
            </span>
          ) : member ? (
            <span className="topbar-end">
              <span className="who">{auth.data.username}</span>
              <button className="btn quiet small" onClick={() => logout.mutate()}>
                Sign out
              </button>
            </span>
          ) : (
            !auth.data.setup_needed && (
              <Link to="/login" className="btn small">
                Sign in
              </Link>
            )
          )}
        </div>
      </header>
      <main>
        {/* A page that fails to load (old files gone after an update) or to
            render shows a notice here; the top bar stays usable. */}
        <ErrorBoundary key={location.pathname}>
        <Suspense fallback={<Loading what="Loading the page" />}>
        {auth.data.setup_needed ? (
          <Routes>
            <Route path="/r/:key" element={<RunPage shared />} />
            <Route path="/r/:key/health" element={<HealthPage shared />} />
            <Route path="/r/:key/report" element={<ReportPage shared />} />
            <Route path="*" element={<SetupPage />} />
          </Routes>
        ) : master ? (
          <Routes>
            <Route path="/" element={<RunsPage />} />
            <Route path="/runs/:id" element={<RunPage />} />
            <Route path="/runs/:id/health" element={<HealthPage />} />
            <Route path="/runs/:id/report" element={<ReportPage />} />
            <Route path="/r/:key" element={<RunPage shared />} />
            <Route path="/r/:key/health" element={<HealthPage shared />} />
            <Route path="/r/:key/report" element={<ReportPage shared />} />
            <Route path="/compare" element={<ComparePage />} />
            <Route path="/compare/report" element={<CompareReportPage />} />
            <Route path="/worklog" element={<WorkLogPage />} />
            <Route path="/worklog/new" element={<WorkLogFormPage />} />
            <Route path="/worklog/:id" element={<WorkLogEntryPage />} />
            <Route path="/worklog/:id/edit" element={<WorkLogFormPage />} />
            <Route path="/worklog/:id/tag" element={<ClaimTagPage />} />
            <Route path="/board" element={<BoardPage />} />
            <Route path="/inbox" element={<InboxPage />} />
            <Route path="/lookup" element={<LookupPage />} />
            <Route path="/wont-start" element={<DeadPcPage />} />
            <Route path="/get" element={<GetCollectorPage />} />
            <Route path="/device-tests" element={<DeviceTestsPage master />} />
            <Route path="/account" element={<AccountPage />} />
            <Route path="/bench" element={<BenchPage />} />
            <Route path="/live" element={<LiveListPage />} />
            <Route path="/live/:id" element={<LivePage />} />
            <Route path="/login" element={<RunsPage />} />
            <Route path="*" element={<NotFound />} />
          </Routes>
        ) : member ? (
          <Routes>
            <Route path="/" element={<MemberHome />} />
            <Route path="/runs/:id" element={<RunPage mine />} />
            <Route path="/runs/:id/health" element={<HealthPage mine />} />
            <Route path="/r/:key" element={<RunPage shared />} />
            <Route path="/r/:key/health" element={<HealthPage shared />} />
            <Route path="/r/:key/report" element={<ReportPage shared />} />
            <Route path="/compare" element={<ComparePage />} />
            <Route path="/compare/report" element={<CompareReportPage />} />
            <Route path="/lookup" element={<LookupPage />} />
            <Route path="/wont-start" element={<DeadPcPage guest />} />
            <Route path="/device-tests" element={<DeviceTestsPage />} />
            <Route path="*" element={<MemberHome />} />
          </Routes>
        ) : (
          <Routes>
            <Route path="/" element={<GuestHome />} />
            <Route path="/r/:key" element={<RunPage shared />} />
            <Route path="/r/:key/health" element={<HealthPage shared />} />
            <Route path="/r/:key/report" element={<ReportPage shared />} />
            <Route path="/compare" element={<ComparePage />} />
            <Route path="/compare/report" element={<CompareReportPage />} />
            <Route path="/lookup" element={<LookupPage />} />
            <Route path="/wont-start" element={<DeadPcPage guest />} />
            <Route path="/get" element={<GuestHome />} />
            <Route path="/device-tests" element={<DeviceTestsPage />} />
            <Route path="/login" element={<LoginPage />} />
            <Route path="*" element={<LoginPage />} />
          </Routes>
        )}
        </Suspense>
        </ErrorBoundary>
      </main>
      <Footer master={master} />
      <UndoBar />
    </>
  );
}
