"""Live sessions: the master opens one, a token adds samples, the master watches."""

from __future__ import annotations

import json

import pytest

from pcdoctor_api.services import live


def ndjson(*items: dict) -> bytes:
    return "\n".join(json.dumps(item) for item in items).encode()


def open_session(client, label: str = "bench 2") -> dict:
    created = client.post("/api/live", json={"label": label})
    assert created.status_code == 201, created.text
    return created.json()


def test_a_token_adds_samples_and_the_master_sees_them(client, guest):
    session = open_session(client)
    assert session["samples_path"] == f"/api/live/{session['token']}/samples"
    frames = [{"type": "frame", "t": i / 100, "ms": 10.0} for i in range(300)]
    frames[150]["ms"] = 80.0  # one hitch
    sensor = {"type": "sensor", "t": 1.0, "values": {"cpu_temp_c": 71.5, "gpu_load_pct": 98}}
    sent = guest.post(session["samples_path"], content=ndjson(*frames, sensor))
    assert sent.status_code == 200
    assert sent.json() == {"accepted": 301, "rejected": 0, "ended": False}

    seen = client.get(f"/api/live/{session['id']}").json()
    assert seen["label"] == "bench 2" and seen["frames_total"] == 300
    assert seen["sensors"] == [{"t": 1.0, "values": {"cpu_temp_c": 71.5, "gpu_load_pct": 98.0}}]
    assert seen["stats"]["worst_frame_ms_last_10_s"] == 80.0
    assert 90 < seen["stats"]["avg_fps_last_10_s"] < 100
    assert "token" not in seen  # the token is shown once, when the session opens

    ended = guest.post(session["samples_path"], content=ndjson({"type": "end"}))
    assert ended.json()["ended"] is True
    assert client.get("/api/live").json()[0]["ended"] is True


def test_the_token_reads_nothing_and_a_wrong_token_is_refused(client, guest):
    session = open_session(client)
    assert guest.get(f"/api/live/{session['id']}").status_code == 401
    assert guest.get(session["samples_path"]).status_code == 405  # no way to read through it
    wrong = guest.post("/api/live/not-the-token/samples", content=ndjson({"type": "end"}))
    assert wrong.status_code == 404


def test_bad_lines_are_counted_not_stored(client, guest):
    session = open_session(client)
    body = b"\n".join(
        [
            b"not json",
            json.dumps({"type": "frame", "t": 1, "ms": float("inf")}).encode(),  # Infinity
            json.dumps({"type": "frame", "t": 1, "ms": -5}).encode(),
            json.dumps({"type": "frame", "t": 1}).encode(),
            json.dumps({"type": "sensor", "t": 1, "values": {"Bad Name": 1, "x" * 50: 2}}).encode(),
            json.dumps({"type": "sensor", "t": 1, "values": {"cpu_temp_c": True}}).encode(),
            json.dumps({"type": "who knows"}).encode(),
            json.dumps([1, 2, 3]).encode(),
            json.dumps({"type": "frame", "t": 2, "ms": 16.6}).encode(),
        ]
    )
    answer = guest.post(session["samples_path"], content=body).json()
    assert answer == {"accepted": 1, "rejected": 8, "ended": False}
    assert client.get(f"/api/live/{session['id']}").json()["frames"] == [{"t": 2.0, "ms": 16.6}]


def test_batches_and_buffers_are_bounded(client, guest, monkeypatch):
    session = open_session(client)
    too_big = b"x" * (live.MAX_BATCH_BYTES + 1)
    assert guest.post(session["samples_path"], content=too_big).status_code == 413
    too_many = ndjson(*[{"type": "end"}] * (live.MAX_BATCH_LINES + 1))
    assert guest.post(session["samples_path"], content=too_many).status_code == 400
    assert guest.post(session["samples_path"], content=b"\xff\xfe").status_code == 400

    monkeypatch.setattr(live, "MAX_FRAMES", 50)
    small = open_session(client, "small buffer")
    frames = [{"type": "frame", "t": i, "ms": 5} for i in range(120)]
    guest.post(small["samples_path"], content=ndjson(*frames))
    seen = client.get(f"/api/live/{small['id']}").json()
    assert seen["frames_total"] == 120 and len(seen["frames"]) == 50
    assert seen["frames"][0]["t"] == 70  # the newest are kept


def test_batches_per_token_are_rate_limited(client, guest, monkeypatch):
    monkeypatch.setattr(live.ingest_limit, "limit", 2)
    session = open_session(client)
    end = ndjson({"type": "end"})
    assert [guest.post(session["samples_path"], content=end).status_code for _ in range(3)] == [
        200,
        200,
        429,
    ]


def test_closing_a_session_stops_its_token(client, guest):
    session = open_session(client)
    assert client.delete(f"/api/live/{session['id']}").status_code == 204
    assert guest.post(session["samples_path"], content=ndjson({"type": "end"})).status_code == 404
    assert client.get(f"/api/live/{session['id']}").status_code == 404


def test_only_the_newest_sessions_are_kept(client, monkeypatch):
    monkeypatch.setattr(live, "MAX_SESSIONS", 3)
    ids = [open_session(client, f"s{i}")["id"] for i in range(5)]
    listed = [s["id"] for s in client.get("/api/live").json()]
    assert listed == ids[:1:-1]


def tree_line(t: float, cpu_temp: float, **extra) -> dict:
    return {
        "type": "tree",
        "t": t,
        "hardware": [
            {
                "name": "AMD Ryzen 7 9800X3D",
                "kind": "Cpu",
                "sensors": [
                    {
                        "name": "Core (Tctl/Tdie)",
                        "type": "Temperature",
                        "value": cpu_temp,
                        "unit": "°C",
                    },
                    {"name": "Package", "type": "Power", "value": 80.5, "unit": "W"},
                ],
            }
        ],
        **extra,
    }


def test_the_sensor_tree_keeps_the_newest_with_running_figures(client, guest):
    session = open_session(client)
    for t, temp in ((2, 60.0), (4, 80.0), (6, 70.0)):
        answer = guest.post(session["samples_path"], content=ndjson(tree_line(t, temp))).json()
        assert answer == {"accepted": 1, "rejected": 0, "ended": False}
    tree = client.get(f"/api/live/{session['id']}").json()["tree"]
    assert tree["t"] == 6
    [cpu] = tree["hardware"]
    assert cpu["name"] == "AMD Ryzen 7 9800X3D" and cpu["kind"] == "Cpu"
    temp = cpu["sensors"][0]
    assert temp == {
        "name": "Core (Tctl/Tdie)",
        "type": "Temperature",
        "value": 70.0,
        "unit": "°C",
        "min": 60.0,
        "max": 80.0,
        "avg": 70.0,
    }


def test_no_tree_yet_reads_as_none(client):
    session = open_session(client)
    seen = client.get(f"/api/live/{session['id']}").json()
    assert seen["tree"] is None and seen["benchmarks"] == []


def test_a_hostile_tree_is_cleaned_and_bounded(client, guest):
    session = open_session(client)
    many = [{"name": f"s{i}", "type": "Voltage", "value": 1.2, "unit": "V"} for i in range(900)]
    hostile = {
        "type": "tree",
        "t": 1,
        "hardware": [
            {"name": "x" * 500 + "\u0000\u001b[31m", "kind": "Spaceship", "sensors": many},
            {
                "name": "Second",
                "kind": "Memory",
                "sensors": [{"name": "Used", "type": "Load", "value": 50, "unit": "%"}],
            },
            {
                "name": "",
                "kind": "Cpu",
                "sensors": [{"name": "a", "type": "Load", "value": 1, "unit": "%"}],
            },
            "not an object",
            {"name": "No sensors", "kind": "Cpu", "sensors": "nope"},
        ],
    }
    bad_sensors = {
        "type": "tree",
        "t": 2,
        "hardware": [
            {
                "name": "GPU",
                "kind": "GpuNvidia",
                "sensors": [
                    {"name": "inf", "type": "Temperature", "value": "Infinity", "unit": "°C"},
                    {"name": "bool", "type": "Temperature", "value": True, "unit": "°C"},
                    {"name": "huge", "type": "Temperature", "value": 1e300, "unit": "°C"},
                    {"name": "kind", "type": "Magic", "value": 1, "unit": "°C"},
                    {"name": ["list"], "type": "Load", "value": 1, "unit": "%"},
                    {"name": "Core", "type": "Temperature", "value": 55, "unit": "x" * 100},
                ],
            }
        ],
    }
    body = ndjson(
        hostile, {"type": "tree", "t": 3, "hardware": "nope"}, {"type": "tree", "hardware": []}
    )
    answer = guest.post(session["samples_path"], content=body).json()
    assert answer["accepted"] == 1 and answer["rejected"] == 2
    tree = client.get(f"/api/live/{session['id']}").json()["tree"]
    first = tree["hardware"][0]
    assert first["name"] == "x" * live.MAX_TREE_NAME and first["kind"] == "Other"
    assert sum(len(part["sensors"]) for part in tree["hardware"]) == live.MAX_TREE_SENSORS
    assert len(tree["hardware"]) == 1  # the cap was reached before the second part

    guest.post(
        session["samples_path"],
        content=b'{"type":"tree","t":2,"hardware":[{"name":"GPU","kind":"GpuNvidia","sensors":[{"name":"inf","type":"Temperature","value":Infinity,"unit":"C"}]}]}',
    )
    guest.post(session["samples_path"], content=ndjson(bad_sensors))
    tree = client.get(f"/api/live/{session['id']}").json()["tree"]
    [gpu] = tree["hardware"]
    assert [s["name"] for s in gpu["sensors"]] == ["Core"]
    assert gpu["sensors"][0]["unit"] == "x" * live.MAX_TREE_UNIT


def test_the_running_figures_are_bounded(client, guest, monkeypatch):
    monkeypatch.setattr(live, "MAX_TREE_STATS", 5)
    session = open_session(client)
    for round_ in range(3):
        sensors = [
            {"name": f"r{round_}s{i}", "type": "Load", "value": i, "unit": "%"} for i in range(4)
        ]
        line = {
            "type": "tree",
            "t": round_,
            "hardware": [{"name": "Board", "kind": "Motherboard", "sensors": sensors}],
        }
        guest.post(session["samples_path"], content=ndjson(line))
    stored = live.store.get(session["id"])
    assert len(stored.tree_stats) == 5
    tree = client.get(f"/api/live/{session['id']}").json()["tree"]
    assert tree["hardware"][0]["sensors"][0]["min"] is None  # past the cap: no figures, still shown


GPU_RESULT = {
    "name": "gpu_webgl",
    "version": 1,
    "seconds": 60,
    "avg_fps": 144.2,
    "low_1pct_fps": 120.5,
    "score": 873,
    "completed": True,
    "renderer": "Some GPU",
    "t_start": 10,
    "t_end": 70,
    "extra": "dropped",
}


def test_the_master_keeps_a_load_test_result_with_the_session(client, guest):
    session = open_session(client)
    path = f"/api/live/{session['id']}/benchmark"
    saved = client.post(path, json=GPU_RESULT)
    assert saved.status_code == 201
    assert "extra" not in saved.json()
    assert guest.post(path, json=GPU_RESULT).status_code == 401
    assert client.post(path, json={**GPU_RESULT, "name": "other"}).status_code == 400
    assert client.post(path, json={**GPU_RESULT, "version": True}).status_code == 400
    assert client.post(path, json={**GPU_RESULT, "seconds": -1}).status_code == 400
    assert client.post("/api/live/nope/benchmark", json=GPU_RESULT).status_code == 404
    # The collector can send one as a line too.
    line = {**GPU_RESULT, "type": "benchmark", "name": "cpu", "avg_fps": float("nan")}
    sent = guest.post(session["samples_path"], content=json.dumps(line).encode())
    assert sent.json()["accepted"] == 1
    results = client.get(f"/api/live/{session['id']}").json()["benchmarks"]
    assert [r["name"] for r in results] == ["gpu_webgl", "cpu"]
    assert results[0]["score"] == 873 and results[0]["renderer"] == "Some GPU"
    assert "avg_fps" not in results[1]  # NaN is not a number
    # The monitor's CPU load test: its score and calculation errors.
    cpu = {
        "type": "benchmark",
        "name": "cpu",
        "version": 1,
        "seconds": 300.0,
        "score": 812.5,
        "errors": 3,
        "t_start": 12,
        "t_end": 312,
        "completed": True,
    }
    guest.post(session["samples_path"], content=json.dumps(cpu).encode())
    last = client.get(f"/api/live/{session['id']}").json()["benchmarks"][-1]
    assert last["errors"] == 3 and last["score"] == 812.5 and last["completed"] is True
    for _ in range(live.MAX_BENCHMARKS + 5):
        client.post(path, json=GPU_RESULT)
    assert len(client.get(f"/api/live/{session['id']}").json()["benchmarks"]) == live.MAX_BENCHMARKS


redis = pytest.importorskip("redis")


class FakeRedis:
    """Just enough of Redis for the live store, in memory."""

    def __init__(self) -> None:
        self.data: dict = {}

    def pipeline(self):
        return self

    def execute(self):
        return []

    def set(self, key, value, ex=None):  # noqa: ANN001
        self.data[key] = value.encode() if isinstance(value, str) else value

    def get(self, key):  # noqa: ANN001
        return self.data.get(key)

    def ttl(self, key):  # noqa: ANN001
        return 3600 if key in self.data else -2

    def expire(self, key, seconds):  # noqa: ANN001
        return True

    def zadd(self, key, mapping):  # noqa: ANN001
        self.data.setdefault(key, {}).update(mapping)

    def zrevrange(self, key, start, stop):  # noqa: ANN001
        items = sorted(self.data.get(key, {}).items(), key=lambda kv: kv[1], reverse=True)
        return [k.encode() for k, _ in items][start : stop + 1]

    def zrem(self, key, member):  # noqa: ANN001
        self.data.get(key, {}).pop(member, None)

    def zrange(self, key, start, stop):  # noqa: ANN001
        items = sorted(self.data.get(key, {}).items(), key=lambda kv: kv[1])
        stop = len(items) + stop if stop < 0 else stop
        if stop < 0:
            return []  # as Redis: an end before the start is an empty range
        return [k.encode() for k, _ in items][start : stop + 1]

    def zremrangebyscore(self, key, low, high):  # noqa: ANN001
        bucket = self.data.get(key, {})
        for member in [m for m, score in bucket.items() if score <= high]:
            del bucket[member]

    def rpush(self, key, *values):  # noqa: ANN001
        self.data.setdefault(key, []).extend(v.encode() for v in values)

    def ltrim(self, key, start, stop):  # noqa: ANN001
        items = self.data.get(key, [])
        self.data[key] = items[start:] if stop == -1 else items[start : stop + 1]

    def lrange(self, key, start, stop):  # noqa: ANN001
        items = self.data.get(key, [])
        return items[start:] if stop == -1 else items[start : stop + 1]

    def hincrby(self, key, field, amount):  # noqa: ANN001
        bucket = self.data.setdefault(key, {})
        bucket[field.encode()] = str(int(bucket.get(field.encode(), b"0")) + amount).encode()

    def hset(self, key, field, value):  # noqa: ANN001
        self.data.setdefault(key, {})[field.encode()] = str(value).encode()

    def hgetall(self, key):  # noqa: ANN001
        return self.data.get(key, {})

    def delete(self, *keys):  # noqa: ANN001
        return sum(self.data.pop(key, None) is not None for key in keys)

    # A transaction runs at once here; TxRedis below queues and checks it.
    def watch(self, *keys):  # noqa: ANN001
        pass

    def multi(self):
        pass

    def reset(self):
        pass


class TxRedis(FakeRedis):
    """FakeRedis with WATCH, MULTI and EXEC: writes after MULTI wait for
    execute(), which refuses them if a watched key was written meanwhile."""

    def __init__(self) -> None:
        super().__init__()
        self.versions: dict = {}
        self.watched: dict = {}
        self.queue: list | None = None

    def watch(self, *keys):  # noqa: ANN001
        self.watched = {key: self.versions.get(key, 0) for key in keys}

    def multi(self):
        self.queue = []

    def set(self, key, value, ex=None):  # noqa: ANN001
        if self.queue is not None:
            self.queue.append((key, value, ex))
            return
        self.versions[key] = self.versions.get(key, 0) + 1
        super().set(key, value, ex)

    def execute(self):
        queue, self.queue = self.queue, None
        changed = any(self.versions.get(k, 0) != v for k, v in self.watched.items())
        self.watched = {}
        if queue is None:
            return []
        if changed:
            raise redis.exceptions.WatchError
        for item in queue:
            self.set(*item)
        return []

    def reset(self):
        self.queue, self.watched = None, {}


def test_the_redis_store_keeps_and_trims_samples(client, guest, monkeypatch):
    live.store = live.RedisStore(FakeRedis())
    monkeypatch.setattr(live, "MAX_FRAMES", 10)
    session = open_session(client)
    frames = [{"type": "frame", "t": i, "ms": 8} for i in range(25)]
    sensor = {"type": "sensor", "t": 3, "values": {"gpu_temp_c": 66}}
    guest.post(session["samples_path"], content=ndjson(*frames, sensor, {"type": "end"}))
    seen = client.get(f"/api/live/{session['id']}").json()
    assert seen["frames_total"] == 25 and len(seen["frames"]) == 10 and seen["ended"]
    assert seen["sensors"] == [{"t": 3, "values": {"gpu_temp_c": 66}}]
    assert [s["id"] for s in client.get("/api/live").json()] == [session["id"]]
    assert client.delete(f"/api/live/{session['id']}").status_code == 204
    assert client.get(f"/api/live/{session['id']}").status_code == 404


def test_the_redis_store_keeps_the_tree_and_results(client, guest, monkeypatch):
    fake = FakeRedis()
    live.store = live.RedisStore(fake)
    monkeypatch.setattr(live, "MAX_BENCHMARKS", 2)
    session = open_session(client)
    guest.post(session["samples_path"], content=ndjson(tree_line(1, 50.0), tree_line(2, 40.0)))
    guest.post(session["samples_path"], content=ndjson(tree_line(3, 90.0)))
    for _ in range(3):
        assert (
            client.post(f"/api/live/{session['id']}/benchmark", json=GPU_RESULT).status_code == 201
        )
    seen = client.get(f"/api/live/{session['id']}").json()
    temp = seen["tree"]["hardware"][0]["sensors"][0]
    # Only the newest tree of a batch counts, so 40 then 90.
    assert (temp["value"], temp["min"], temp["max"], temp["avg"]) == (90.0, 40.0, 90.0, 65.0)
    assert len(seen["benchmarks"]) == 2
    assert client.delete(f"/api/live/{session['id']}").status_code == 204
    assert not [key for key in fake.data if session["id"] in key and "index" not in key]


def test_with_redis_the_batch_limit_is_shared_too(monkeypatch):
    import sys
    import types

    client = object()
    fake = types.SimpleNamespace(Redis=types.SimpleNamespace(from_url=lambda url, **_: client))
    monkeypatch.setitem(sys.modules, "redis", fake)
    try:
        live.use_redis("redis://:secret@redis:6379/0")
        assert isinstance(live.store, live.RedisStore) and live.ingest_limit._redis is client
    finally:
        live.use_redis("")
    assert isinstance(live.store, live.MemoryStore) and live.ingest_limit._redis is None


def test_made_up_tokens_get_no_counter_of_their_own(client, guest):
    # A counter per made-up token let anyone grow the limiter without bound
    # and skip the limit by changing the token (security audit, 2026-12-10).
    end = ndjson({"type": "end"})
    before = len(live.ingest_limit._events)
    for n in range(50):
        response = guest.post(f"/api/live/made-up-token-{n}/samples", content=end)
        assert response.status_code == 404
    assert len(live.ingest_limit._events) == before


def test_the_limiter_forgets_callers_once_their_window_has_passed(monkeypatch):
    from pcdoctor_api.services import auth

    clock = [1000.0]
    monkeypatch.setattr(auth.time, "monotonic", lambda: clock[0])
    limiter = auth.RateLimiter("test", limit=5, window=60)
    for n in range(1000):
        assert limiter.allow(f"caller-{n}")
    clock[0] += 61
    assert limiter.allow("someone-new")
    assert list(limiter._events) == ["someone-new"]


def test_the_redis_store_keeps_at_most_max_sessions_and_forgets_expired_ones(monkeypatch):
    # Review 2026-12-15: RedisStore had no cap and its index only grew.
    fake = FakeRedis()
    store = live.RedisStore(fake)
    monkeypatch.setattr(live, "MAX_SESSIONS", 3)
    clock = [1000.0]
    monkeypatch.setattr(live.time, "time", lambda: clock[0])
    made = []
    for _ in range(5):
        clock[0] += 1
        made.append(store.create("x"))
    ids = [session.id for session, _ in made]
    assert [s.id for s in store.list()] == ids[:1:-1]  # the newest three
    assert not store.knows(made[0][1])  # the oldest token stops working
    assert store.knows(made[-1][1])
    clock[0] += live.SESSION_HOURS * 3600 + 10
    store.create("later")
    assert len(fake.data[store._key("index")]) == 1  # expired entries are gone


def _launcher_app(monkeypatch, key: str):
    from pcdoctor_api.config import get_settings
    from pcdoctor_api.main import create_app

    monkeypatch.setenv("PCDOCTOR_LAUNCHER_KEY", key)
    get_settings.cache_clear()
    return create_app()


LOCAL_HOST = {"host": "127.0.0.1:8080"}


def test_the_launcher_route_is_off_without_the_key(client):
    from fastapi.testclient import TestClient

    with TestClient(client.app, client=("127.0.0.1", 50000)) as this_pc:
        answer = this_pc.post(
            "/api/live/launcher", json={}, headers={**LOCAL_HOST, "X-PCDoctor-Launcher-Key": ""}
        )
        assert answer.status_code == 404


def test_the_launcher_opens_a_session_from_this_pc_with_its_key(client, monkeypatch, guest):
    from fastapi.testclient import TestClient

    from pcdoctor_api.config import get_settings

    key = "k" * 43
    app = _launcher_app(monkeypatch, key)
    good = {**LOCAL_HOST, "X-PCDoctor-Launcher-Key": key}
    with TestClient(app, client=("127.0.0.1", 50000)) as this_pc:
        opened = this_pc.post("/api/live/launcher", json={"label": "bench 1"}, headers=good)
        assert opened.status_code == 201, opened.text
        session = opened.json()
        assert session["samples_path"] == f"/api/live/{session['token']}/samples"
        # The token adds samples; reading the session still needs the master.
        line = {"type": "sensor", "t": 1.0, "values": {"cpu_temp_c": 55.0}}
        assert this_pc.post(session["samples_path"], content=ndjson(line)).status_code == 200
        assert this_pc.get(f"/api/live/{session['id']}").status_code == 401
        assert client.get(f"/api/live/{session['id']}").status_code == 200  # the master sees it
        # Wrong or missing key, a proxy header, or a Host that is not this PC.
        refused = [
            {**LOCAL_HOST, "X-PCDoctor-Launcher-Key": "k" * 42},
            dict(LOCAL_HOST),
            {**good, "X-Forwarded-For": "203.0.113.9"},
            {**good, "Forwarded": "for=203.0.113.9"},
            {**good, "X-Forwarded-For": ""},  # present but empty: still a proxy
            {**good, "host": "evil.example:8080"},
            {**good, "host": "192.168.1.20:8080"},
        ]
        for headers in refused:
            answer = this_pc.post("/api/live/launcher", json={}, headers=headers)
            assert answer.status_code == 403, headers
    with TestClient(app, client=("::ffff:127.0.0.1", 50000)) as mapped:
        assert mapped.post("/api/live/launcher", json={}, headers=good).status_code == 201
    for other in ("192.168.1.20", "203.0.113.9", "testclient"):
        with TestClient(app, client=(other, 50000)) as lan:
            assert lan.post("/api/live/launcher", json={}, headers=good).status_code == 403
    monkeypatch.setenv("PCDOCTOR_TRUST_PROXY", "1")
    get_settings.cache_clear()
    from pcdoctor_api.main import create_app

    with TestClient(create_app(), client=("127.0.0.1", 50000)) as behind_proxy:
        assert behind_proxy.post("/api/live/launcher", json={}, headers=good).status_code == 403
    get_settings.cache_clear()


def test_two_trees_at_once_both_count_with_redis(client, guest):
    # Two batches at once on two API copies: both read the running figures,
    # and the second write used to wipe out the first tree's figures.
    fake = TxRedis()
    store = live.RedisStore(fake)
    live.store = store
    session = open_session(client)
    stats_key = store._key("treestats", session["id"])
    real_get = fake.get
    raced = []

    def get(key):  # noqa: ANN001
        value = real_get(key)
        if key == stats_key and not raced:
            raced.append(True)  # the other copy folds in a 95 degree tree first
            stats = json.loads(value) if value else {}
            live.update_tree_stats(stats, live.parse_tree(tree_line(9, 95.0)))
            fake.set(stats_key, json.dumps(stats))
        return value

    fake.get = get
    guest.post(session["samples_path"], content=ndjson(tree_line(10, 45.0)))
    temp = client.get(f"/api/live/{session['id']}").json()["tree"]["hardware"][0]["sensors"][0]
    assert (temp["min"], temp["max"], temp["avg"]) == (45.0, 95.0, 70.0)


def test_hostile_values_are_rejected_not_a_server_error(client, guest):
    # A number too big for a float, and lists or objects where a name is
    # expected (unhashable), each used to raise and answer 500.
    session = open_session(client)
    huge = "1" + "0" * 400
    lines = [
        '{"type": "frame", "t": 1, "ms": HUGE}',
        '{"type": "sensor", "t": HUGE, "values": {"cpu_temp_c": 50}}',
        '{"type": "benchmark", "name": ["cpu"], "version": 1, "seconds": 5}',
        '{"type": "benchmark", "name": "cpu", "version": 1, "seconds": HUGE}',
        json.dumps(
            {
                **tree_line(1, 50.0),
                "hardware": [{**tree_line(1, 50.0)["hardware"][0], "kind": ["Cpu"]}],
            }
        ),
        json.dumps(
            {
                "type": "tree",
                "t": 1,
                "hardware": [
                    {"name": "x", "sensors": [{"name": "s", "type": {"a": 1}, "value": 1}]}
                ],
            }
        ),
    ]
    sent = guest.post(
        session["samples_path"], content="\n".join(lines).replace("HUGE", huge).encode()
    )
    assert sent.status_code == 200, sent.text
    # The tree with a list for its kind is kept, as "Other"; the rest are refused.
    assert sent.json() == {"accepted": 1, "rejected": 5, "ended": False}
    path = f"/api/live/{session['id']}/benchmark"
    assert client.post(path, json={**GPU_RESULT, "name": ["cpu"]}).status_code == 400
    bad = json.dumps(GPU_RESULT).replace('"seconds": 60', '"seconds": ' + huge)
    assert huge in bad
    answer = client.post(path, content=bad, headers={"content-type": "application/json"})
    assert answer.status_code == 400


def test_a_lone_surrogate_in_a_name_does_not_break_the_live_page(client, guest):
    # "\\ud800" is valid JSON but cannot be written as UTF-8, so the master's
    # Live page answered 500 for the rest of the session.
    session = open_session(client)
    line = json.dumps(tree_line(1, 50.0)).replace("AMD Ryzen", "AMD\\ud800 Ryzen")
    assert "\\ud800" in line
    benchmark = json.dumps({**GPU_RESULT, "type": "benchmark", "renderer": "GPU\udc00"})
    sent = guest.post(session["samples_path"], content=(line + "\n" + benchmark).encode())
    assert sent.json()["accepted"] == 2
    seen = client.get(f"/api/live/{session['id']}")
    assert seen.status_code == 200
    assert seen.json()["tree"]["hardware"][0]["name"] == "AMD Ryzen 7 9800X3D"
    assert seen.json()["benchmarks"][0]["renderer"] == "GPU"


def test_a_sensor_name_with_a_newline_is_refused(client, guest):
    session = open_session(client)
    line = {"type": "sensor", "t": 1, "values": {"cpu_temp_c\n": 50, "gpu_temp_c": 60}}
    guest.post(session["samples_path"], content=ndjson(line))
    seen = client.get(f"/api/live/{session['id']}").json()
    assert seen["sensors"] == [{"t": 1, "values": {"gpu_temp_c": 60}}]
