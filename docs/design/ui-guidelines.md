# UI guidelines for the PC Doctor dashboard

Brief for the redesign of `web/`. Written 2026-11-30.

Who uses it:

- The technician (the "master"). Works through many runs a day, knows what
  a 1% low, a hot spot temperature or a WHEA error is, wants numbers fast.
- The person whose PC was checked (guest or member). Opens one private link,
  wants to know "is my PC OK, and if not, what now", may print it or send it on.

The goal is a tool that looks like it was made by someone who repairs PCs,
not a generated SaaS template. Most "AI look" comes from untouched defaults,
not from AI as such, so the fix is to make deliberate choices and apply them
everywhere.

Sections: (a) Avoid, (b) Do, (c) Current state, (d) Redesign plan, (e) Sources.

**Owner's decision (2026-12-01):** after the first pass the owner found the
calm light look too generic and chose a **dark instrument panel**: dark by
default (light only for print), framed panels with small uppercase labels,
monospace numbers, status lights, and an instrument cluster of big readings
with meters at the top of the run page. That knowingly overrides three
points below (one-number tiles, uppercase labels, card-everything) for the
run page's key readings and the panels; the rest still holds - one accent,
status always a word too, no gradients or glow, checked contrast, real
limits only.

**Owner's decision (2026-12-12, later): the gauge mark.** The orange dot is
replaced by a logo: a cream dial with an orange needle (`web/public/logo.svg`
in the top bar; on a near-black tile in `favicon.svg` and the Windows icon
`launcher/pcdoctor.ico`). Chosen from four (pulse line, chip with a cross,
gauge, screen with a pulse) as the one that says "diagnostics", fits the
car-cabin look and stays clear at 16 px.

**Owner's decision (2026-12-12): matte orange.** The orange gradient and
glows were "too glowing". Of four options (satin, matte, copper, cream main
button) the owner chose matte: the main button is one solid orange
(`#f0661f`, hover `#f8752f`, dark text `#140a04`, 6.2:1), and nothing glows:
no warm light on the page, no halo on the button, badges, status lights,
meter ticks or the brand's dot. Focus is a crisp 1px orange ring. The cabin
notes below still hold otherwise.

**Owner's decision (2026-12-11, later the same day): "cabin".** The
no-box version below looked boring to the owner. From three mockups (soft
lifted panels with pill buttons; editorial serif and gold; graphite depth with a
joined action bar and glowing meters) the owner chose a mix of the first and
the third, in black, orange and beige or white, "like stepping into a luxury
car". What `web/src/styles.css` does now:

- Near-black page (`#0a0908`); cream text
  (`#f3ece2`); one orange (`#f0661f`, text `#ff8d52`) for the main
  button, links, focus, the logo's needle and the limit tick on each meter.
- Parts of a page are soft panels: a faint gradient, an inner light on the
  edge, rounded 20px; key readings are tiles; the verdict has a status light
  down its left edge (amber, red or cream).
- Buttons are pills: the main action solid orange, the rest smoked glass; a page
  head's actions sit together in one bar (separate pills on a phone).
- Status keeps its own colours, always with an icon and a word: warning
  amber `#f7c548` (yellower than the orange), critical red, OK cream (like a
  car's normal gauges), not judged grey.
- Type: Manrope (400 to 700) with IBM Plex Mono for codes, both bundled.
- Checked: every text colour 4.5:1 or more on page, surfaces and panels; field
  edges 3:1 or more; dark text on the orange button 5.6:1; 43 links and 57
  buttons on 20 pages, master and guest, desktop and phone, no error; the
  print view stays black on white with plain frames.

The no-box decision from earlier that day, kept for the record:

**Owner's decision (2026-12-11):** "ditch the format and boxes, it looks very
AI". The framed panels, small uppercase labels and pill badges of the
2026-12-01 pass are gone; dark stays. What replaced them, in `web/src/styles.css`:

- No boxes around parts of a page: a sentence-case heading under one hairline
  rule, and space (32px between parts), the way a printed report is set.
  Floating things (menus, tooltips) still have a shadow.
- Status is the shape icon and the word in the status colour, no pill.
- Key readings are big numbers in a row with a 3px meter, no tiles; rows line
  up even where a reading has no limit.
- Type: IBM Plex Sans and IBM Plex Mono, bundled with the dashboard through
  `@fontsource` (no font request to Google or anyone; about 100 KB for five
  weights). Weights 400 (text), 500 (buttons, big numbers) and 600
  (headings). Mono only for codes, file names and commands; numbers use the
  sans with tabular digits.
- One filled button per screen (light on dark); the rest outlined or plain.
  Accent `#7fb0f0` for links and focus only.
- Colours checked with the WCAG 2.x formula: every text colour 4.5:1 or more
  on page, surface and surface-2; control borders (`#676c74`) 3.2:1 or more,
  on buttons and fields alike.
- Checked by clicking: every link (44) and every button that does not delete
  or sign out (57) on 20 pages as master and guest, at desktop and phone
  width, with no error, failed request or sideways scroll; the print view of
  the result page read in black and white.

Research behind it (practitioner writing, not studies): consistency and
restraint read as "expensive" more than effects; whitespace and type do the
grouping, borders are a last resort; the AI tells are identical card grids,
glass and glow, gradient accents, icons on every heading and default fonts.
Sources: NN/g "Why does design look good"; Refactoring UI (borders, labels as
a last resort); "Anti AI slop" lists (github.com/Laith0003/ux-skill).

---

## (a) Avoid

How strongly each point is backed is marked: **[agreed]** = named by many
independent writers; **[some]** = a few sources; **[opinion]** = one writer or
our own judgement for this product.

### Visual

- [ ] Purple, indigo or violet as the accent; indigo-to-pink or blue-to-cyan
      gradients; gradient text in headings. **[agreed]** Traced to Tailwind's
      `indigo-500` examples being copied into training data. (S1, S2, S3, S5)
- [ ] Inter (or Inter + slate-900) as a default font choice. Not wrong in
      itself, but it is the default of every generator. **[agreed]** (S4, S6, S9)
- [ ] Unchanged shadcn/ui + Lucide + Tailwind defaults: same radius, same
      grey scale, same icon set. **[agreed]** (S4, S6, S8)
- [ ] Three equal feature cards, each with an icon on top. **[agreed]** (S6, S9)
- [ ] Everything inside a rounded card with a soft shadow; cards inside cards.
      **[some]** (S6, S8)
- [ ] Glassmorphism, blur, glow, neon accents on dark backgrounds. **[some]** (S9)
- [ ] Emoji or sparkle icons as section markers or in headings. **[some]** (S9)
- [ ] An icon on every line or label. Icons only where they carry meaning
      (status). **[opinion]**
- [ ] Pill-shaped badges for everything (status, category, tags, counts).
      **[opinion]**
- [ ] Coloured left-border "accent" cards as the only way to show severity.
      Fine once, monotonous when every block has one. **[opinion]**
- [ ] Very large whitespace and big hero type in a working tool. **[some]** (S12, S13)
- [ ] The default Tailwind type ramp (12/14/16/18/24/30/36/48/60/72) used
      without a reason. **[some]** (S6)
- [ ] Decoration with no argument: if a colour, shadow or icon does not tell
      the reader something, remove it. **[some]** (S9)

### Copy

- [ ] Marketing verbs: unlock, unleash, empower, elevate, supercharge,
      seamless, robust, cutting-edge, game-changer. **[agreed]** (S10, S11)
- [ ] "Not just X - it's Y" and "X, Y and Z" triads used as rhythm. Pangram's
      data puts triads ~4x and "not just X but Y" ~3x more common in AI text.
      **[agreed]** (S10, S11)
- [ ] Em dashes everywhere. A weaker tell than it was in 2024, but still a
      tell in quantity. Use " - " or a full stop. **[some]** (S10)
- [ ] Exclamation marks and chirpy tone ("Great news! Your PC is looking
      awesome!"). **[opinion]**
- [ ] Filler sub-headings that repeat the heading ("Runs - view and manage your
      runs"). **[opinion]**
- [ ] "Welcome to PC Doctor" hero text. **[some]** (S9)
- [ ] Vague verdicts ("Some issues detected"). Say which part, which number,
      what to do. (S14 GOV.UK)
- [ ] "Please", "Sorry", "invalid", "valid" in error messages. (S14)

### Interaction

- [ ] Spinners for waits under ~1 s; for long waits (>10 s) a bare spinner
      with no estimate. **[agreed]** (S15)
- [ ] Fake progress bars that do not measure anything. **[some]** (S15)
- [ ] Toasts for every action, or for anything the user must read or undo.
      **[opinion]**
- [ ] Animations on page load, chart draw-in, hover lifts. **[opinion]**
- [ ] Placeholder or invented data shown as real. Demo data must stay labelled.

### Structure

- [ ] Landing-page patterns inside the tool (hero, feature grid, CTA band).
      **[agreed]** (S6, S9)
- [ ] Everything a card; low information density; one number per big tile.
      **[some]** (S12, S13)
- [ ] Hiding exact numbers behind charts. Tables answer "what is the exact
      value"; charts answer "how did it change". (S17)
- [ ] Dashboards with no single question they answer. (S18)

---

## (b) Do

### Principles

1. **Lead with the answer.** The run page opens with the verdict in one
   sentence, then the faults, then the evidence. Same order a technician
   would explain it at the counter.
2. **Numbers first, with units and context.** "CPU peak 97 °C (throttles at
   100 °C)" beats "CPU peak 97". Same decimals per column. Tabular numerals.
3. **Colour means status, nothing else.** One accent (blue) for links,
   primary buttons and focus. Red / amber / green / grey only for
   critical / warning / ok / no data, always with an icon and a word
   (WCAG 1.4.1). (S16)
4. **Density over decoration.** Compact tables, section headings and thin
   rules instead of a card around every block. Linear's redesign kept its
   density and cut noise by aligning things and softening borders. (S12)
5. **Domain words.** Use the words the technician uses: stop code, hot spot,
   1% low, frame-time spike, PSU, repaste, BIOS. Explain a term once, in
   plain words, for the guest view.
6. **Every empty, error and "not checked" state says what to do next.**
   GOV.UK: say what went wrong and how to fix it, important words first. (S14)
7. **Printable.** The shared result page is something a customer prints or
   forwards. It must print on A4 in black and white without losing meaning.

### Type

Font stack (keep system fonts - no web font download, native on Windows):

```css
--font-ui:   system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif;
--font-mono: ui-monospace, "Cascadia Mono", "SF Mono", Consolas, Menlo, monospace;
```

Mono for: stop codes, error codes, hashes, file names, command lines, PCI IDs.
Never Inter. `font-variant-numeric: tabular-nums` on `body` (it only affects
digits, and makes every number align).

Scale (7 sizes, replaces the 17 in use now):

| Token        | Size / line-height | Use |
|---|---|---|
| `--text-xs`  | 12px / 16px | chart axis ticks, footnotes |
| `--text-sm`  | 13px / 18px | table headers, meta lines, hints, badges |
| `--text-md`  | 14px / 20px | table cells, secondary text |
| `--text-base`| 15px / 22px | body text, form fields |
| `--text-lg`  | 18px / 24px | h2 section headings |
| `--text-xl`  | 22px / 28px | h1 page title |
| `--text-2xl` | 28px / 32px | verdict headline, key figures only |

Weights: 400 and 600 only (now 500, 550, 600, 650 are mixed). No uppercase
letter-spaced labels except, at most, one style for small group labels.

### Spacing, radius, borders

- Spacing on a 4px base: `4, 8, 12, 16, 24, 32, 48`. Nothing in between
  (now: 2, 3, 4, 5, 6, 8, 10, 12, 14, 16, 18, 22, 24, 34 and more).
- Radius: `4px` controls and badges, `6px` containers, no `999px` pills.
- Borders do the structuring; shadows only on things that float (menus,
  tooltips).
- Max content width 1120px (keep). Text blocks max 72ch.

### Colour tokens

All ratios computed with the WCAG 2.x formula. Text needs 4.5:1 (AA, normal
text); icons, status borders and control boundaries need 3:1 (1.4.11). (S16)

Light:

| Token | Value | Checked against | Ratio |
|---|---|---|---|
| `--page` | `#f6f6f3` | | |
| `--surface` | `#fcfcfb` | | |
| `--surface-2` | `#f0efec` | | |
| `--ink` | `#0b0b0b` | page | 18.2 |
| `--ink-2` | `#52514e` | surface | 7.7 |
| `--muted` | `#67655f` (was `#76746e`) | page / surface-2 | 5.4 / 5.1 |
| `--line` | `#e1e0d9` | decorative dividers only | 1.3 |
| `--control-border` | `#8c8a82` (new) | surface / page | 3.4 / 3.2 |
| `--accent` | `#1c5cab` | surface / accent-wash | 6.5 / 5.8 |
| `--accent-ink` | `#ffffff` | accent | 6.6 |
| `--focus` | `#1c5cab` (was `#2a78d6`) | page | 6.1 |
| `--critical` | `#b42318` (was `#d03b3b`) | surface / wash `#fbeaea` | 6.4 / 5.7 |
| `--warning` | `#8a5a00` (was `#fab219`) | surface / wash `#fdf3d8` | 5.8 / 5.4 |
| `--good` | `#17723a` (was `#0ca30c`) | surface / wash `#e3f4e3` | 5.8 / 5.2 |
| `--info` / no data | `#3d6a9e` | surface / wash `#eaf0f7` | 5.5 / 4.9 |

Dark:

| Token | Value | Checked against | Ratio |
|---|---|---|---|
| `--ink` | `#f0efec` | surface `#1a1a19` | 15.2 |
| `--muted` | `#96948d` | surface / surface-2 `#242422` | 5.7 / 5.1 |
| `--control-border` | `#6e6d67` (new) | surface / page `#0d0d0d` | 3.4 / 3.7 |
| `--accent` | `#6da7ec` | surface | 7.0 |
| `--critical` | `#f08080` | surface / wash `#3a1c1c` | 6.7 / 6.0 |
| `--warning` | `#f2b33d` | surface / wash `#3a2f10` | 9.4 / 7.1 |
| `--good` | `#4ec96b` | surface / wash `#15301a` | 8.2 / 6.7 |
| `--info` | `#86a9d2` | surface / wash `#1b2634` | 7.2 / 6.3 |

Rules: status colours are for the icon, the word and a thin marker. Status
text on a wash uses `--ink`, not the status colour. Bright amber (`#fab219`)
may stay as a chart series colour, never as a status icon on light grounds.

### Status display

One component, used everywhere (run list, verdict, findings, checks, work log):

```
[icon] Critical    square-ish label, 4px radius, 13px, 600 weight
```

- Icon shapes differ, not just colours: triangle = critical, circle-! =
  warning, check = ok, dash = not checked (already like this in `Bits.tsx`).
- The word is always present. In tables the status column is first and
  narrow.

### Tables (default way to show readings)

- Row height ~36px (8px vertical padding), 14px text, header 13px 600
  `--ink-2`, not uppercase.
- Numbers right-aligned, tabular, same decimals within a column. Unit in the
  column header ("Highest, °C") or in muted text after the value - not both.
- Thresholds next to the value when there is one: "97 °C" in the cell, "limit
  100 °C" in a muted column or note. Mark breaching cells with the status icon,
  not a coloured background.
- Horizontal rules only, no zebra, no vertical lines. Hover background on rows
  that open something; the row link must also work from the keyboard.
- Sticky header for tables longer than a screen. On phones, let the table
  scroll inside its own wrapper and keep the first column visible.
- Conventions technicians already know from HWiNFO: one row per sensor, with
  current/min/avg/max columns. (S20)

### Charts

- Line charts, 1.5-2px lines, no fills, no gradients, no draw-in animation
  (already `isAnimationActive={false}`).
- Horizontal gridlines only; axis text 12px `--muted`; unit in the chart title.
- A part keeps its colour across every chart (CPU = series-1, GPU = series-2;
  already done in `Charts.tsx`).
- Limits as labelled reference lines (thermal limit, 60 FPS, 16.7 ms), in
  the status colour when the line is crossed. Grafana's convention: base =
  OK, thresholds step to warning and critical. (S19)
- Small multiples sharing one time axis instead of one chart with two y-axes.
- Every chart has the same data in a table nearby (the sensor table) for exact
  values and for screen readers.

### Copy

- Sentence case for headings and buttons. Buttons say the action: "Analyse
  again", "Download the collector (.zip)", "Revoke link".
- Verdict pattern: what is wrong + the part + the number. "GPU hits 88 °C
  hot spot and drops clocks after 3 minutes" - not "Thermal issues detected".
- Next steps as a numbered list, cheapest check first.
- Errors: what happened, then what to do. "Upload failed: the file is not a
  PC Doctor run. Drop the PCDoctor-run-....zip from the stick's runs folder."
- Loading: name what loads ("Loading the run"), and nothing for waits < 300 ms.
- ASCII " - " instead of em dashes in UI text (the codebase already does this).

### Accessibility basics

- `:focus-visible` outline 2px `--focus`, offset 2px (exists; darken colour).
- `@media (prefers-reduced-motion: reduce)` removes transitions.
- Input, select and checkbox borders at 3:1 (`--control-border`).
- Hit targets at least 32px tall on desktop, 44px on the phone pages.
- Charts: `role="img"` with a text label (exists) plus the table.

### Print / share

`@media print` on the run page: hide topbar, footer, buttons, master-only
sections and the troubleshooter; white page, black text; status still readable
from icon + word; `break-inside: avoid` on each finding; show the run date,
PC summary and the private link URL at the top; charts at full width.

---

## (c) Current state (audit, 2026-11-30)

The current UI is already more careful than a typical generated app. It has
none of the loudest tells. The problems are mostly inconsistency, a few
failing contrast values and a report page that is a long column of cards.

### Already good - keep

- Colour roles defined once for light and dark, with a comment that status is
  never colour alone: `web/src/styles.css:1-75`, enforced by `SeverityBadge`
  in `web/src/components/Bits.tsx:41-49`.
- One blue accent `#1c5cab`, no purple, no gradients, no glass, no emoji (a
  scan of `web/src` found no emoji and no em dashes).
- System font stack, not Inter: `styles.css:40`. Mono stack for codes:
  `styles.css:394`, `753`.
- Own 16px status icons with distinct shapes, not Lucide everywhere:
  `Bits.tsx:8-32`.
- Tabular, right-aligned numbers in tables (`styles.css:455-460`), the
  evidence list (`604`) and chart tooltips (`698`).
- Focus ring: `styles.css:111-114`. Keyboard-operable drop zone:
  `web/src/components/UploadZone.tsx:38-49`.
- Charts: no animation, horizontal grid only, consistent colour per part,
  units in titles, `role="img"` labels: `web/src/components/Charts.tsx:93-139`,
  `164-214`.
- Plain, specific domain copy: "What is wrong", "What to check next", "The
  numbers behind this" (`web/src/pages/RunPage.tsx:24`, `34`, `498`); sensor
  table headers in plain words ("95% of the time below", `RunPage.tsx:123`);
  empty state with steps and a demo option (`web/src/pages/RunsPage.tsx:9-38`);
  honest troubleshooter note ("a second opinion to check, not a verdict",
  `RunPage.tsx:171-174`).
- Text loading states, no spinners: `Bits.tsx:77-79`.
- Run list is a real table with status, diagnosis, PC and FPS columns:
  `RunsPage.tsx:57-101`.

### Tells and problems found

| # | Problem | Where |
|---|---|---|
| 1 | Warning amber `#fab219` is 1.8:1 on the light surface: the warning icon, the warning verdict border and the "found" check icon fail the 3:1 minimum | `styles.css:31`, used at `366-368`, `506-508`, `557-559`, `643-645` |
| 2 | Green `#0ca30c` is 2.9:1 on its wash (badge icon fails 3:1); 3.3:1 on surface | `styles.css:35-36`, `379-382` |
| 3 | `--muted` `#76746e` is 4.3:1 on the page and 4.1:1 on surface-2, below 4.5:1, and it is used for small text (table headers at 0.8rem, hints, tile labels) | `styles.css:11`, `436`, `311`, `529` |
| 4 | Input and select borders use `--line-strong` at 1.75:1 (light) and 1.78:1 (dark) | `styles.css:320`, `262` |
| 5 | 17 different font sizes (0.8, 0.82, 0.83, 0.85, 0.87, 0.88, 0.9, 1.02, 1.05, 1.1rem ...) and four weights (500, 550, 600, 650): no scale | `styles.css` throughout |
| 6 | No spacing scale; 89 inline `style={{...}}` across pages (20 in `RunPage.tsx`, 10 each in `DeadPcPage`, `InboxPage`, `LookupPage`) set ad-hoc gaps and margins | e.g. `RunPage.tsx:92`, `150`, `167`, `175`, `189`, `414` |
| 7 | Card-everything: the run page is a single column of ~10 bordered, rounded, shadowed boxes (verdict, tiles, each finding, troubleshooter, comparison, cases, charts, sensor table, capture facts, checks, links, notes) with the same weight | `RunPage.tsx:387-574`; `.card`, `.finding`, `.case`, `.tile`, `.verdict` in `styles.css:237`, `522`, `547`, `608`, `493` |
| 8 | Pill badges (`border-radius: 999px`) for status plus rounded chips for category and codes, all in one row above each finding title | `styles.css:340-351`; `RunPage.tsx:15-19` |
| 9 | Stat tiles: a uniform grid of up to five big numbers with no threshold or judgement ("CPU peak 97 °C" - is that bad?), and the tile value lacks `tabular-nums` | `RunPage.tsx:49-82`; `styles.css:517-545` |
| 10 | Every finding has a coloured 5px left border and the verdict a 6px one - the same accent-border device repeated | `styles.css:497`, `549` |
| 11 | Comparison table: numbers left-aligned, not tabular, units repeated in cells, range written as a sentence | `RunPage.tsx:239-266` |
| 12 | Key evidence is far down: sensor table after the charts, PC specs only as one dot-joined line under the verdict | `RunPage.tsx:383-385`, `471`, `553` |
| 13 | No print stylesheet, though the shared run page (`/r/:key`) is the customer's report | `styles.css` (no `@media print`) |
| 14 | No `prefers-reduced-motion` rule (only small transition today, `styles.css:479`) | `styles.css` |
| 15 | Stale copy: "There are no logins yet" - sign-in and accounts exist | `web/src/pages/GetCollectorPage.tsx:127` |
| 16 | Loading/working labels vary: "Loading ...", "Thinking ...", "Analysing ..." (with a space before the dots) | `RunsPage.tsx:29`, `RunPage.tsx:184`, `488`, `UploadZone.tsx:61` |
| 17 | Raw server error text is shown as is; it does not always say what to do next | `Bits.tsx:67-75`, `web/src/api.ts:354-434` |
| 18 | Eight top-level nav items plus a primary button for the master; on phones they scroll sideways | `web/src/App.tsx:115-144` |
| 19 | Badge and chip padding/radius differ from button radius (999px / 6px / 8px / 10px / 5px) | `styles.css:261`, `321`, `345`, `386`, `756` |

Not tells: the `·` separators in meta lines and the "+ Log a job" button are
normal tool conventions.

---

## (d) Redesign plan

In order of effect per hour of work.

1. **Fix the colour tokens.** Replace `--warning`, `--good`, `--critical`,
   `--muted`, `--focus` with the values in (b); add `--control-border` and use
   it on inputs and buttons. Small change, fixes items 1-4 and every page at
   once.
2. **Make the run page a report, not a card stack.** Order: verdict sentence
   + PC spec line as a small key/value table -> "What is wrong" as a list of
   findings separated by rules (status label, title, one-line summary, next
   checks, evidence collapsed) -> "Key readings" table (reading, this run,
   limit/normal, status) replacing the tiles -> charts -> sensor table ->
   capture facts and checks -> master-only tools (troubleshooter, comparison,
   cases, private links) grouped at the end or in a right column on wide
   screens. Cards only for things that are separate objects (a work-log case).
3. **Introduce the type and spacing scale.** Tokens `--text-*` and
   `--space-*`; collapse 17 sizes to 7 and 4 weights to 2; replace the 89
   inline styles with a few layout classes (`.stack-4`, `.stack-8`, `.mt-8`
   or a `gap` prop on `.stack`).
4. **Status labels and tables.** Square status label (4px radius) instead of
   pills; category and codes as plain muted text or mono text, not chips.
   Apply the table rules in (b) to every table: Comparison (right-align, units
   in header, "Q1-Q3" and "median" columns), sensors, screens, run list.
5. **Numbers with context.** Every headline number shows its unit and the
   reference it is judged against (thermal limit, refresh rate, 60 FPS), and
   its status icon when it breaches. Same decimals per metric
   (`web/src/format.ts`).
6. **Printable shared page.** `@media print` rules from (b) and a "Print"
   button on `/r/:key`. Test in Chrome print preview, A4, black and white.
7. **Copy pass.** Fix `GetCollectorPage.tsx:127`; one loading wording
   ("Loading the run", "Analysing the upload"); map common API errors to
   "what happened + what to do"; check every empty state names the next
   action; guest wording explains each term once.
8. **Accessibility pass.** Reduced-motion rule, 44px targets on `/snap/` and
   guest pages, keyboard check of clickable rows, contrast re-check of any new
   colour with the same formula.
9. **Nav.** Group the master nav: Runs, Work log, Photos (count), Tools
   (Look up, Won't start, Live, Get collector), Account. Keeps one line on
   tablets.

Out of scope: a new font, a component library, Tailwind, icons from a set.
None is needed, and each would pull the UI toward the defaults listed in (a).

---

## (e) Sources

Note: in this session pages could only be read through search-result
summaries (direct fetching was blocked), so quotes are paraphrased. Check the
pages before quoting them elsewhere.

"AI look" - visual (mostly blog posts; the defaults explanation is widely
shared, the numbers are not verified):

- S1 Alan West, "Why every AI-built website looks the same: blame Tailwind's
  indigo-500" - https://dev.to/alanwest/why-every-ai-built-website-looks-the-same-blame-tailwinds-indigo-500-3h2p
- S2 "Why AI-generated UIs are all the same color" (claims 95.4% blue-purple,
  the author's own test, unverified) - https://dev.to/kenimo49/why-ai-generated-uis-are-all-the-same-color-and-the-data-to-prove-it-12oe
- S3 "AI purple problem" - https://dev.to/jaainil/ai-purple-problem-make-your-ui-unmistakable-3ono
- S4 "How to fix the AI-generated look in your frontend" (Lovable, v0 and
  Claude Code share Inter + shadcn + Lucide + Tailwind) - https://dev.to/alanwest/how-to-fix-the-ai-generated-look-in-your-frontend-1ahh
- S5 Superdesign, "Why AI design looks generic" - https://superdesign.dev/blog/why-ai-design-looks-generic
- S6 Kosta Canatselis, "Spot the slop: a UI designer's guide to fixing AI
  defaults" (Inter, default type ramp, three icon cards, gradients) - https://world.hey.com/kostac/spot-the-slop-a-ui-designer-s-guide-to-fixing-ai-defaults-4c448c9c
- S7 The Fountain Institute, "7 signs a UI has been vibe coded" - https://www.thefountaininstitute.com/blog/signs-vibe-coded-ui
- S8 Matthew Blode, "You don't have to make AI slop" - https://matthewblode.com/blog/you-dont-have-to-make-ai-slop ;
  "How to de-slopify your designs" - https://uxdesign.cc/how-to-de-slopify-your-designs-4c40c57c1dc9 ;
  "AI design isn't ugly, it's fluent" - https://uxdesign.cc/ai-design-isnt-ugly-it-s-fluent-and-that-s-the-problem-131b2f4eb78c ;
  Creative Bloq, "Everything looks the same. Now what?" - https://www.creativebloq.com/ai/everything-looks-the-same-now-what
- S9 Community "anti-slop" design skill files (glassmorphism, emoji, purple
  gradients, "Welcome to X" hero, three equal cards, "decoration with no
  argument"); opinion, but consistent with the above -
  https://sharedcontext.ai/skills/external/awaken7050dev/anti-slop-ui ,
  https://github.com/Laith0003/ux-skill/wiki/Anti-AI-slop-ban-list

Copy:

- S10 Pangram, "9 signs of AI writing, backed by data" (Markdown 12x, AI
  phrases 12x, em dashes 10x, bullet lists 9x, triads 4x, "not just X but Y"
  3x) - https://www.pangram.com/signs-of-ai-writing ; Decrypt, "5 biggest
  tells" (vocabulary shifts, structure persists) - https://decrypt.co/348923/5-biggest-tells-something-written-ai ;
  TechRadar on em dashes as a fading signal - https://www.techradar.com/ai-platforms-assistants/chatgpt/the-days-of-the-em-dash-being-a-chatgpt-giveaway-are-over-its-time-to-bring-it-back
- S11 "Avoid landing page words" - https://microcopyexamples.substack.com/p/avoid-landing-page-words ;
  ContentBeta, list of words overused by AI - https://www.contentbeta.com/blog/list-of-words-overused-by-ai/ ;
  The Admin Bar, "How to edit AI website copy" - https://theadminbar.com/how-to-edit-ai-website-copy/

Density and technical UIs:

- S12 Linear, "How we redesigned the Linear UI" and "Behind the latest design
  refresh" (keep density, cut noise, align, soften borders) -
  https://linear.app/blog/how-we-redesigned-the-linear-ui ,
  https://linear.app/now/behind-the-latest-design-refresh
- S13 LogRocket, "Balancing information density in web development" -
  https://blog.logrocket.com/balancing-information-density-in-web-development/ ;
  Envy Labs, "When more is more in interface design" -
  https://envylabs.com/insights/interface-information-density-best-practices
- S17 Elastic EUI, dashboard good practices (fewest decimals, tables for exact
  values) - https://eui.elastic.co/docs/dataviz/dashboard-good-practices/ ;
  Klipfolio, dashboard design - https://www.klipfolio.com/articles/dashboard-design ;
  "Typography in dashboards" (tabular figures, tight 12-20px scale) -
  https://artofstyleframe.com/blog/typography-in-dashboards-data-dense-ui/
- S18 Domo, dashboard design best practices (one objective per dashboard) -
  https://www.domo.com/learn/article/dashboard-design-examples-best-practices
- S19 Grafana, configure thresholds (base = good colour, steps to warning and
  critical) - https://grafana.com/docs/grafana/latest/panels-visualizations/configure-thresholds/
- S20 HWiNFO forum, min/max columns per sensor over the program's run time -
  https://www.hwinfo.com/forum/threads/sensor-alert-max-column-value.7828

Plain language, errors, accessibility, loading (standards; widely agreed):

- S14 GOV.UK Service Manual, "Writing for user interfaces" -
  https://www.gov.uk/service-manual/design/writing-for-user-interfaces ;
  GOV.UK Design System, error message -
  https://design-system.service.gov.uk/components/error-message ;
  validation pattern - https://design-system.service.gov.uk/patterns/validation
- S15 Nielsen Norman Group, "Skeleton screens 101" (no indicator for very
  fast loads; estimate needed above ~10 s) - https://www.nngroup.com/articles/skeleton-screens/
- S16 W3C, Understanding WCAG 2.2 SC 1.4.3 Contrast (Minimum) -
  https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html ;
  SC 1.4.11 Non-text Contrast - https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast ;
  WebAIM contrast article - https://webaim.org/articles/contrast/
