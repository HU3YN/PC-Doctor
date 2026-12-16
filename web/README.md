# Dashboard

React + TypeScript, built with Vite.

```bash
npm install
npm run dev        # http://localhost:5173 - needs the API on :8000 (python -m pcdoctor_api)
npm run build      # writes dist/, which the API serves by itself
npm test           # unit tests
npm run lint
npm run typecheck
```

| Path | What it is |
|---|---|
| `src/api.ts` | Every API call, with typed responses (mirrors `api/pcdoctor_api/schemas.py`) |
| `src/pages/` | One file per page: runs, run, service report (`ReportPage.tsx`, printable, with `report.ts` for its wording), work log, entry, entry form, look up, get the collector, photos inbox, phone photo, won't start, monitor (live), build comparison, account, sign-in, and the guest and member home pages |
| `src/components/Charts.tsx` | Frame-time and sensor charts (Recharts) |
| `src/components/KeyReadings.tsx` | The run page's key readings, each with the analyzer's limit (from `/api/meta`) and result |
| `src/components/Bits.tsx` | Badges, notices, the "seen before" case cards |
| `src/styles.css` | All styling, on the tokens from `docs/design/ui-guidelines.md`; dark by default, with a light palette for printing only |

Charts follow a few fixed rules: one y-axis per chart, a part keeps its color
everywhere (CPU first color, GPU second), status is always an icon and a word
rather than color alone, and every charted value is also in the readings table.

The Monitor page (`src/pages/LivePage.tsx`) keeps its logic in `src/monitor.ts`
(tiles, limits, history, the All sensors table) and the graphics load test's
numbers in `src/gpuTest.ts`; the WebGL2 scene is `src/gpuScene.ts`.
