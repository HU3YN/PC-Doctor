# Roadmap: ten phases, and the skills each one teaches

Two goals: a tool worth using at work, and real practice in the skills
internship postings ask for. The plan's own rules apply: **ship in order**,
and **only finished, measured work goes on a resume**.

## Where things stand (2026-12-24)

"Built" means the code exists and its tests pass in CI. It does not mean it
has been tried on real hardware or real accounts - the right-hand column says
what is still missing. [testing.md](testing.md) lists what only the owner
can check; [results.md](results.md) has every measured number.

| Phase | What | Status | Still missing |
|---|---|---|---|
| 1 | Collector, diagnosis (58 fault types, rules 2026.12.25), API, dashboard, work log, start script | **Used on a real PC**: twelve runs on the owner's PC (2026-11-15 to 2026-12-13; run 12 with collector 1.0.7 from the portable dashboard), CPU temperature through the temporary driver with Memory Integrity on, collector overhead 0.15-0.37% of the CPU. collector-v1.0.0 to v1.0.10 published; 1.0.0 to 1.0.8 each rebuilt from its tag to the same SHA-256 (attestation checked on the owner's PC for 1.0.0 and 1.0.2 to 1.0.7; 1.0.8 to 1.0.10 still to check); runs 7-10 used the 1.0.1 zip, run 11 the 1.0.3 zip. A 165 FPS cap removed GTA V's CPU-side hitches. First bench workups on the owner's desktop and an HP Spectre x360 laptop (2026-12-18/19) found a too-light CPU load test, a too-short Quick memory test and three laptop false alarms, all fixed. Dashboard 1.0.0 published 2026-12-24 with a per-user Setup installer and an update check; every test runs from the dashboard's Tests page (Test center) | Captures from other PCs and games; Setup and the Tests page tried on a real PC |
| 2 | AI troubleshooter (`POST /api/assist/troubleshoot`) and its scoring script (`eval/agent_eval.py`) | Built, off by default. Rules alone: 9 of 9 real labeled cases right (rules 2026.12.25, 2026-12-20) | Not planned: the owner keeps PC Doctor free of API keys (2026-12-13). 20+ real labeled cases still matter for the rules |
| 3 | Go upload service, Redis queue and worker, Prometheus metrics, Grafana, alerts, k6 load test, Terraform and k3s files | Built; k6 run in a cloud container only (2026-12-08, results.md) | Terraform and k3s applied to a real AWS account; k6 numbers on a real machine |
| 4 | Discord and Google sign-in (OAuth with PKCE), member accounts, webhook, Discord bot, bot upload token | Built, off by default and hidden unless set up | Not planned for now: the owner keeps PC Doctor on its own (2026-12-13). The OAuth code stays for study |
| 5 | Frame-time model (PyTorch 1-D CNN) compared with the stutter rule | Trained on synthetic data, checked on 9 real captures: 9 of 9 on whole runs (2026-12-13; the ninth was not in view when anything was tuned). A stutter frame is at least 2x the base, at least 8 ms longer and at least 100 ms (the owner's definition). Three cases were in view while the label and generator were tuned; the three golf runs of 2026-12-07 were not, but they were in view, the 180 FPS one among them, when the one-burst rule (part of the whole-run call) was chosen | New captures as a real test; retraining once real cases exist |
| 6 | Rust capture collector, live streaming, DuckDB build comparison | Built; CI on Windows runs it with the real PresentMon (accepted, a changed copy refused) and Windows' counters | A run on a real PC with a game; overhead against PowerShell |
| 7 | ESP32 + SHT31 case sensor: firmware, UDP receiver | Built; host tests; **compiled for the ESP32 in CI** since 2026-12-13 (no warnings, 15.8% RAM, 74.5% flash) | Flashed and run on the board; loss and sample rate measured |
| 8 | ONNX export and CPU/GPU benchmark | **Measured on the owner's PC** (2026-12-13, Ryzen 7 9800X3D + RTX 5080, results.md): PyTorch and ONNX Runtime, CPU and GPU, batch 1 to 256, two runs. Batch 1: ONNX Runtime on the CPU fastest (0.048 ms); batch 256: the GPU about 5x faster than the CPU | Nothing for this phase; a laptop or an older GPU would show how far the crossover moves |
| 9 | Fuzzing, threat model, `SECURITY.md`, Dependabot, security workflow, signed-tool checks, CSP, attested collector releases | Built; 11 fuzz-found bugs fixed (the 11th on 2026-12-15, once the 1.0.7 fields were fuzzed; runs after the fix found none); the first release published and attested; private vulnerability reporting on | Trying the LAN HTTPS guide (`gh attestation verify` passed on the owner's PC, 2026-12-08) |
| 10 | Photo reader (OCR), no-boot checklist, debug-LED model | OCR built; LED model built, synthetic data only | Real photos: read rate, and LED photos to train on |

## An honest note about the resume

Every phase so far was built quickly, with an AI assistant, so that there is
something real to use. That makes it a good base and a good codebase to learn from - it
does not by itself make React or PostgreSQL a skill you can defend in an
interview. Before a skill goes on the resume, be able to explain the code and
change it yourself. A practical way: for each folder, read its README, then
make one real change on your own (ideas in the right-hand column below).

That now includes the later phases (Go, Rust, PyTorch, firmware), which hold
most of the listed skills. Treat them as worked examples: read them, run
them, break them, and rebuild a piece of each by hand. Use an assistant to
review and explain, not to write the next change for you.

## Skills from the plan's gap list

All of this was written with an AI assistant. A skill goes on the resume only
once you can explain the code and change it yourself; the right-hand column is
one change to make on your own for each.

| Skill | Phase | In the repo now | A change to make yourself |
|---|---|---|---|
| PostgreSQL | 1 | Schema, foreign keys with cascade, JSONB, a partial unique index, Alembic migrations, tests on real PostgreSQL in CI | Add full-text search on the work log with `tsvector` |
| React, TypeScript | 1 | Typed API client, React Query, routing, charts, a polled Live page, a compare page | Add filters to the runs list (verdict, date, program) |
| Docker, CI | 1 | Dockerfiles, Compose, CI on Linux, Windows and PostgreSQL | Add a release workflow that publishes images |
| LLM integration | 2 | `services/ai.py`, the troubleshooter, `eval/agent_eval.py` (off by the owner's choice: no API key) | Read and explain how the prompt is built and how answers are checked against the findings |
| Go | 3 | `upload-service/`: streaming zip checks, Redis queue, metrics, fuzz target | Add a per-address upload size budget per hour |
| Caches and message brokers | 3 | Redis job queue (blocking pop), shared rate limits, live-session buffers | Add a dead-letter list for jobs that fail three times |
| Monitoring | 3 | Prometheus metrics in three services, Grafana dashboard, alert rules | Add an alert on upload-to-diagnosis time |
| Cloud (AWS), Terraform, Kubernetes | 3 | `deploy/terraform`, `deploy/k8s` (the k8s files schema-checked in CI; Terraform not checked) | Apply it to a free-tier account and write down what broke |
| Load testing | 3 | `deploy/loadtest/upload.js` (k6) | Run it on your PC and record throughput and error rate |
| OAuth | 4 | Authorization code flow with PKCE written out by hand in `services/oauth.py` | Add GitHub as a third provider |
| Integrations | 4 | Discord webhook, `bot/` with `/diagnose` | Add a `/stopcode` command that uses the Look up data |
| PyTorch, ML evaluation | 5 | `ml/frames`: dataset split by series, a small CNN, a model card, evaluation against the rule, a label set by the owner's definition | Add a second model (e.g. a GRU) and compare all three on the same set |
| ONNX, inference on CPU vs GPU | 8 | `ml/frames/export_onnx.py`, `benchmark.py`, measured on the owner's RTX 5080 (results.md) | Explain the batch-size curve (why batch 1 is fastest on the CPU) and use IO binding to keep data on the GPU |
| Rust | 6 | `collector-rs/`: tailing a growing file, filtering, zip, HTTPS streaming, Windows-counter fallback | Pick the game by GPU time, as the PowerShell collector 1.0.1 does, so `--process` becomes optional |
| Streaming data | 6 | NDJSON batches, bounded buffers in memory or Redis | Switch the Live page from polling to server-sent events |
| DuckDB | 6 | `services/compare.py`: ranks and quartiles in an in-memory table | Compare two builds against each other |
| C, I2C, UDP, firmware | 7 | `sensor-node/firmware` (SHT31 driver, CRC, packet format), Python receiver | Flash it, measure loss, then add a second sensor |
| Computer vision | 10 | OCR with screen cropping; `ml/leds` CNN from scratch | Collect real LED photos and train on them |
| Security, fuzzing | 9 | Hypothesis and Go fuzzing, threat model, pip-audit, npm audit, govulncheck, gitleaks | Fix one open item from the threat model |

## What each phase needs next

- **Phase 1:** run a capture on your own PC with a game running and
  LibreHardwareMonitor (PresentMon is in the collector zip). Fix whatever
  the real hardware shows. Record it in
  [results.md](results.md).
- **Phase 2:** 20+ real labeled cases ([fault-testing.md](fault-testing.md))
  before trusting any accuracy number. (The AI troubleshooter stays off: no
  API key, the owner's choice.)
- **Phase 3:** apply the Terraform on a free-tier account, with HTTPS, and
  run k6 against it.
- **Phase 4:** register the Discord and Google apps; ask a server's
  moderators before the bot joins.
- **Phase 5:** retrain on real cases and compare with the rule on the same set.
- **Phase 6:** measure the Rust collector's overhead against the PowerShell
  one on a named PC and game.
- **Phase 7:** low-voltage parts only. Measure packet loss and sample rate.
- **Phase 8:** name the machine and batch size with every latency figure.
- **Phase 9:** fuzz only this project's code, on your own machines.
- **Phase 10:** measure the photo reader on real photos before wiring the
  LED model into the API.

## Separate projects for the gaps this one does not cover

- **Project A:** SystemVerilog and UVM testbench for the 4-bit carry-lookahead adder.
- **Project B:** a small 5-stage RISC-V CPU in Verilog on the FPGA board.
