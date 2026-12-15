# upload-service (Phase 3)

A small Go service that takes uploads so the API does not have to do the slow
part while the uploader waits:

```
POST /upload  ->  check the file  ->  store it in the spool folder  ->  queue a job (Redis)
                                                                          |
                    python -m pcdoctor_api.worker  <----------------------+
                    (unpack, analyse, store the run)
```

It applies the same limits as `api/pcdoctor_api/services/ingest.py`: upload
size, unpacked size, known file names only, no more than 200 entries, no
password-protected zips. `archive.go` is that function in Go; the tests cover
the same cases.

| Endpoint | What it does |
|---|---|
| `POST /upload` (form file `file`, optional `label`) | `202` with `job_id`, `status_url` and the private `share_key`. Only the key's hash is queued. `503` with `Retry-After` when too many uploads are in flight or none could be checked within 2 minutes. |
| `GET /jobs/{id}` | `queued`, `done` (with `run_id`) or `failed` (with the reason). Kept for a day. |
| `GET /healthz` | `200` when Redis answers. |
| `GET /metrics` | Prometheus metrics, including `pcdoctor_queue_depth` (absent while Redis is unreachable) and `pcdoctor_redis_up`. Do not publish this path (the k3s ingress does not). |

Open the diagnosis at `/r/<share_key>` on the dashboard once the job is `done`.

## Settings

| Variable | Default | |
|---|---|---|
| `PCDOCTOR_UPLOAD_ADDR` | `:8090` | where to listen |
| `PCDOCTOR_REDIS_URL` | `redis://localhost:6379/0` | queue and rate limits |
| `PCDOCTOR_SPOOL_DIR` | `data/spool` | shared with the worker (its `PCDOCTOR_SPOOL_DIR`) |
| `PCDOCTOR_MAX_UPLOAD_MB` / `PCDOCTOR_MAX_UNPACKED_MB` | `200` / `1024` | same meaning as in the API |
| `PCDOCTOR_UPLOADS_PER_HOUR` | `30` | per address (per /64 for IPv6) |
| `PCDOCTOR_UPLOAD_PARALLEL` | `2` | uploads checked at once (each writes a new zip and uses a CPU); the upload itself is read from the temporary file Go spools it to, in `/tmp`, so it is not held in memory |
| `PCDOCTOR_UPLOAD_IN_FLIGHT` | `8` | uploads received at once, counted before the body is read; more get `503` with `Retry-After`. Each is spooled to `/tmp` while it arrives, so `/tmp` needs this many times `PCDOCTOR_MAX_UPLOAD_MB` + 1 MB (the k3s pod's limit is 2Gi) |
| `PCDOCTOR_TRUST_PROXY` | off | `true` behind our own proxy that sets `X-Forwarded-For` |

## Timeouts

Reading a request may take 5 minutes (a large run over a slow link). There is
no server-wide write timeout: for HTTP/1.x Go starts it when the headers have
been read, so it also counted the upload itself, and a slow upload was stored
and queued but its reply, with the only copy of the `share_key`, was cut off.
Each reply has 30 seconds to be written instead, the wait for a slot is
limited to 2 minutes, and queuing the job to 10 seconds (not cut short if the
uploader disconnects then, since Redis may already have queued it).

## Run and test

```bash
go test ./...
```

```bash
go test -run xxx -fuzz=FuzzCleanRun -fuzztime=30s .
```

With the whole stack: `docker compose -f docker-compose.yml -f docker-compose.scale.yml up -d --build`
(see [`deploy/README.md`](../deploy/README.md)).

## Not done

The spool is a folder on a shared volume, which is right for one server. For
more than one server it needs to become object storage (S3): the spool write
in `Server.upload` (`server.go`, the hidden `.incoming-*` file renamed into
place) and `process_job` in the worker are the two places to change.
