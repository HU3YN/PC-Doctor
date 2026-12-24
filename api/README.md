# pcdoctor-api

FastAPI backend. Takes uploaded runs, analyses them with `pcdoctor-analysis`,
stores runs and findings, and keeps the work log. If the dashboard has been
built (`web/dist`), it serves that too, so one process is the whole app.

```bash
pip install -e ../workers -e ".[dev]"

python -m pcdoctor_api            # http://127.0.0.1:8000  (API docs at /api/docs)
python -m pcdoctor_api --reload   # restart on code changes

pytest                            # tests, on SQLite
PCDOCTOR_TEST_DATABASE_URL=postgresql://user:pass@localhost/pcdoctor_test pytest   # on PostgreSQL
ruff check .
```

With no settings at all it uses a SQLite file in `./data`. Set
`PCDOCTOR_DATABASE_URL` to use PostgreSQL (Docker Compose does). Every
setting is in `pcdoctor_api/config.py` and `.env.example`.

## Database changes

Tables are defined in `pcdoctor_api/models.py`. After changing them:

```bash
alembic revision --autogenerate -m "what changed"   # writes a migration - read it before committing
alembic upgrade head                                 # the app also does this on start-up
alembic check                                        # fails if models and migrations disagree (CI runs this)
```

## Layout

| Path | What it does |
|---|---|
| `routers/runs.py` | Upload, list, read, re-analyse, download, delete runs, revoke private links |
| `routers/worklog.py` | Work log: create, search, similar cases, export, import |
| `routers/reference.py` | Stop codes, form options, statistics, demo data, health |
| `routers/auth.py`, `routers/oauth.py` | Master sign-in; optional Discord and Google sign-in and member accounts |
| `routers/intake.py` | The collector download, the won't-start checklist, and reading a photo of an error screen without storing it |
| `routers/inbox.py` | The photo inbox and the QR links phones send photos through |
| `routers/live.py` | Live capture sessions |
| `routers/assist.py` | The optional AI helper (master only, only with a key) |
| `services/ingest.py` | Unpacks an upload safely, analyses it, stores it |
| `services/similarity.py` | Finds earlier work-log cases that look like this one, and says why |
| `services/privacy.py` | Warns when an entry looks like it holds customer data |
| `services/export.py` | Work log to JSON / CSV / Markdown |
| `services/collector_build.py` | Builds the collector zip, the same bytes every time for the same commit |
| `services/compare.py` | Where a run sits among runs of the same graphics card and game |
| `services/verdict.py` | The health summary (`GET /api/runs/{id}/verdict`, `/api/me/runs/{id}/verdict`, `/api/shared/{key}/verdict`): one verdict per part from a run and the runs of its session (upload form field `session`), or for the master and members a run without one, the same PC's runs within 48 hours |
| `services/photo.py` | Reads the text off a photo (Tesseract) |
| `bodylimit.py` | Holds every request body except uploads to 4 MB before anything reads it |
| `worker.py` | The queue worker for the upload service: unpack, analyse, store |
| `migrations/` | Alembic migrations |
