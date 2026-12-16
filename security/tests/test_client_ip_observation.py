"""Phase 1 client-IP observation: records proxy-chain SHAPES, changes nothing.

Proves that the observation hook
* does not change client_ip(), rate-limit keys, ProxyFix or HTTPS detection;
* never writes an IP address or raw header to the logs;
* survives malformed and oversized headers;
* keeps its memory bounded under many distinct shapes;
* can be switched off completely (no hook registered).
"""

import logging
import re

import pytest

import config.settings as settings_mod
from services import proxy_observation as obs

CF_EDGE = "104.16.5.9"          # inside 104.16.0.0/13 (Cloudflare)
CF_EDGE_V6 = "2606:4700::6810:1"
CLIENT = "81.2.69.160"          # a public, non-Cloudflare address
CLIENT_V6 = "2001:4860::1234"
RENDER_A = "10.28.62.37"
RENDER_B = "10.25.31.190"
ALL_TEST_IPS = (CF_EDGE, CF_EDGE_V6, CLIENT, CLIENT_V6, RENDER_A, RENDER_B,
                "6.6.6.6", "198.51.100.66", "8.8.8.8")

# A spread of realistic and hostile header shapes.
SHAPES = [
    {},                                                         # no proxy headers
    {"X-Forwarded-For": "{}, {}".format(CLIENT, CF_EDGE)},
    {"X-Forwarded-For": "{}, {}, {}".format(CLIENT, CF_EDGE, RENDER_A),
     "CF-Connecting-IP": CLIENT, "X-Forwarded-Proto": "https"},
    {"X-Forwarded-For": "6.6.6.6, {}, {}, {}".format(CLIENT, CF_EDGE, RENDER_B),
     "CF-Connecting-IP": CLIENT, "X-Forwarded-Proto": "http, https"},
    {"X-Forwarded-For": "{}:5678, {}".format(CLIENT, CF_EDGE)},   # ip:port form
    {"X-Forwarded-For": "[{}]:443, {}".format(CLIENT_V6, CF_EDGE_V6)},
    {"X-Forwarded-For": "::ffff:{}".format(CLIENT)},              # IPv4-mapped
    {"X-Forwarded-For": "not-an-ip, , ;;;, {}".format(RENDER_A)},
    {"X-Forwarded-For": ""},
    {"X-Forwarded-For": ",,,,"},
    {"X-Forwarded-For": "8.8.8.8, " * 500 + RENDER_A},            # very long
    {"X-Forwarded-For": "x" * 10000},
    {"CF-Connecting-IP": "garbage" * 50},
    {"CF-Connecting-IP": "198.51.100.66"},
    {"X-Forwarded-Proto": "https" * 200},
]


def _make_app(monkeypatch, observe, hops=1):
    """A real app (production code paths) with a probe route that reports
    exactly what the application derives today."""
    if observe:
        monkeypatch.setenv("CLIENT_IP_OBSERVATION", "true")
    else:
        monkeypatch.delenv("CLIENT_IP_OBSERVATION", raising=False)
    monkeypatch.setattr(settings_mod.Config, "TRUSTED_PROXY_HOPS", hops)
    import app as app_module
    from flask import request

    from services.client_ip import client_ip, rate_limit_ip_key

    application = app_module.create_app()

    @application.route("/__obs_probe")
    def _probe():
        return {
            "client_ip": client_ip(),
            "rate_limit_ip_key": rate_limit_ip_key(),
            "rate_limit_key": app_module._rate_limit_key(),
            "remote_addr": request.remote_addr,
            "is_secure": request.is_secure,
        }

    return application


def _probe(application, headers, peer=RENDER_A):
    resp = application.test_client().get(
        "/__obs_probe", headers=headers, environ_base={"REMOTE_ADDR": peer})
    return resp


@pytest.fixture(autouse=True)
def _clean_counters():
    obs.reset()
    yield
    obs.reset()


# ----------------------------------------------------------------------
# 1 + 2 + 6. Nothing the application derives changes
# ----------------------------------------------------------------------

@pytest.mark.parametrize("hops", [0, 1])
def test_observation_changes_no_derived_value(app, monkeypatch, hops):
    off = _make_app(monkeypatch, observe=False, hops=hops)
    baseline = []
    for headers in SHAPES:
        resp = _probe(off, headers)
        baseline.append((resp.status_code, resp.get_json(),
                         resp.headers.get("Strict-Transport-Security")))

    on = _make_app(monkeypatch, observe=True, hops=hops)
    observed = []
    for headers in SHAPES:
        resp = _probe(on, headers)
        observed.append((resp.status_code, resp.get_json(),
                         resp.headers.get("Strict-Transport-Security")))

    # The probe really ran (not two identical error pages)...
    assert all(status == 200 and body["rate_limit_key"] for status, body, _ in baseline)
    # ...and client_ip(), rate_limit_ip_key(), _rate_limit_key(), ProxyFix's
    # remote_addr, is_secure and the HSTS header are identical.
    assert observed == baseline
    assert obs.snapshot()["total"] == len(SHAPES)


def test_proxyfix_and_https_behaviour_unchanged(app, monkeypatch):
    on = _make_app(monkeypatch, observe=True, hops=1)
    body = _probe(on, {"X-Forwarded-For": "{}, {}".format(CLIENT, CF_EDGE),
                       "X-Forwarded-Proto": "https"})
    data = body.get_json()
    # Today's behaviour, deliberately unchanged: right-most entry wins.
    assert data["remote_addr"] == CF_EDGE
    assert data["client_ip"] == CF_EDGE
    assert data["rate_limit_key"] == "ip:" + CF_EDGE
    assert data["is_secure"] is True
    assert body.headers["Strict-Transport-Security"].startswith("max-age=")


def test_rate_limit_counters_unchanged(app, monkeypatch):
    """Same requests, same limiter outcome with and without observation."""
    from services.rate_limiter import limiter

    def run(observe):
        application = _make_app(monkeypatch, observe=observe, hops=1)
        limiter.configure_bucket("DEFAULT_READ", 3, 600)
        limiter.reset()
        statuses = [
            _probe(application, {"X-Forwarded-For": "{}, {}".format(CLIENT, CF_EDGE)}).status_code
            for _ in range(5)
        ]
        limiter.configure_bucket("DEFAULT_READ", None, 600)
        limiter.reset()
        return statuses

    assert run(False) == run(True) == [200, 200, 200, 429, 429]


# ----------------------------------------------------------------------
# What is recorded
# ----------------------------------------------------------------------

def test_shape_classification():
    env = {
        "werkzeug.proxy_fix.orig": {"REMOTE_ADDR": RENDER_A},
        "HTTP_X_FORWARDED_FOR": "6.6.6.6, {}, {}, {}".format(CLIENT, CF_EDGE, RENDER_B),
        "HTTP_CF_CONNECTING_IP": CLIENT,
        "HTTP_X_FORWARDED_PROTO": "http, https",
    }
    obs.observe_environ(env)
    snap = obs.snapshot()
    assert snap["peer"] == {"private_v4": 1}
    assert snap["xff"] == {"n4:P,C,G,G": 1}
    assert snap["cf_connecting_ip"] == {"valid:R3": 1}
    assert snap["xfp"] == {"n2:last_https=1:all_https=0": 1}


@pytest.mark.parametrize("raw,expected", [
    (None, "missing"),
    ("", "empty"),
    (" , ,", "empty"),
    ("x" * 5000, "too_long"),
    ("{}, {}".format(CLIENT, CF_EDGE), "n2:C,G"),
    ("{}:5678, {}".format(CLIENT, CF_EDGE), "n2:C,X"),
    ("::ffff:{}".format(RENDER_A), "n1:P"),          # IPv4-mapped -> IPv4
    (CF_EDGE_V6, "n1:C"),
    (CLIENT_V6, "n1:G"),
    ("::1", "n1:P"),
    (", ".join(["8.8.8.8"] * 9), "n9:G,G,G,G,G,G+3"),
])
def test_xff_shapes(raw, expected):
    shape, _details, _parsed = obs.classify_xff(raw)
    assert shape == expected


def test_port_form_is_counted_not_parsed():
    obs.observe_environ({"REMOTE_ADDR": RENDER_A,
                         "HTTP_X_FORWARDED_FOR": "[{}]:443, {}:80".format(CLIENT_V6, CLIENT)})
    snap = obs.snapshot()
    assert snap["port_form_requests"] == 1
    assert snap["xff"] == {"n2:X,X": 1}


@pytest.mark.parametrize("peer,expected", [
    (RENDER_A, "private_v4"), (CLIENT, "public_v4"), ("fd00::1", "private_v6"),
    (CLIENT_V6, "public_v6"), ("::ffff:" + CLIENT, "public_v4"),
    ("garbage", "invalid"), (None, "missing"), ("", "missing"),
])
def test_peer_classes(peer, expected):
    assert obs.classify_peer(peer) == expected


# ----------------------------------------------------------------------
# 3. Privacy: no IPs or raw headers in logs
# ----------------------------------------------------------------------

def test_logs_contain_no_ip_or_raw_header(app, monkeypatch, caplog):
    on = _make_app(monkeypatch, observe=True, hops=1)
    with caplog.at_level(logging.DEBUG):
        for headers in SHAPES:
            _probe(on, dict(headers, Authorization="Bearer eyJsecret.token.value",
                            Cookie="session=secret-cookie"))
        snap = obs.maybe_emit(force=True)
    assert snap is not None and snap["total"] == len(SHAPES)
    text = "\n".join(r.getMessage() for r in caplog.records
                     if r.name == "tripora.client_ip_observation")
    assert "client-ip observation pid=" in text
    for ip in ALL_TEST_IPS:
        assert ip not in text
    assert not re.search(r"\b\d{1,3}(\.\d{1,3}){3}\b", text)
    for secret in ("eyJ", "secret", "Bearer", "garbage", "not-an-ip", "xxxx"):
        assert secret not in text


def test_one_summary_per_interval(monkeypatch, caplog):
    monkeypatch.setenv("CLIENT_IP_OBSERVATION_INTERVAL", "600")
    with caplog.at_level(logging.INFO, logger="tripora.client_ip_observation"):
        for _ in range(500):
            obs.observe_environ({"REMOTE_ADDR": RENDER_A})
    lines = [r for r in caplog.records if r.name == "tripora.client_ip_observation"]
    assert lines == []                      # interval not reached: no per-request logs
    clock = {"t": obs._agg.started + 601}
    monkeypatch.setattr(obs.time, "time", lambda: clock["t"])
    with caplog.at_level(logging.INFO, logger="tripora.client_ip_observation"):
        obs.observe_environ({"REMOTE_ADDR": RENDER_A})
        obs.observe_environ({"REMOTE_ADDR": RENDER_A})
    lines = [r for r in caplog.records if r.name == "tripora.client_ip_observation"]
    assert len(lines) == 1
    assert '"total":501' in lines[0].getMessage()
    assert obs.snapshot()["total"] == 1     # new interval started


# ----------------------------------------------------------------------
# 4. Malformed / oversized input never breaks a request
# ----------------------------------------------------------------------

def test_hostile_headers_never_crash(app, monkeypatch):
    on = _make_app(monkeypatch, observe=True, hops=1)
    hostile = [
        {"X-Forwarded-For": "\t;;\t, 1.2.3.4, ]][[:::"},
        {"X-Forwarded-For": "%" * 8000},
        {"X-Forwarded-For": ",".join(["999.999.999.999"] * 1000)},
        {"X-Forwarded-For": "[::1]:" + "9" * 5000},
        {"CF-Connecting-IP": "1.2.3.4, 5.6.7.8"},
        {"X-Forwarded-Proto": ",".join(["https"] * 1000)},
    ]
    for headers in hostile:
        assert _probe(on, headers).status_code == 200
    assert obs.snapshot()["errors"] == 0


def test_internal_error_is_swallowed(monkeypatch):
    monkeypatch.setattr(obs, "classify_xff", lambda raw: 1 / 0)
    obs.observe_environ({"REMOTE_ADDR": RENDER_A, "HTTP_X_FORWARDED_FOR": CLIENT})
    snap = obs.snapshot()
    assert snap["errors"] == 1 and snap["total"] == 1


# ----------------------------------------------------------------------
# 5. Bounded memory
# ----------------------------------------------------------------------

def test_aggregation_is_bounded_under_many_shapes():
    letters_source = [CLIENT, CF_EDGE, RENDER_A, "garbage"]
    count = 0
    for n in range(1, 13):
        for combo in range(4 ** min(n, 5)):
            entries = []
            value = combo
            for _ in range(n):
                entries.append(letters_source[value % 4])
                value //= 4
            obs.observe_environ({"REMOTE_ADDR": RENDER_A,
                                 "HTTP_X_FORWARDED_FOR": ", ".join(entries)})
            count += 1
    snap = obs.snapshot()
    assert snap["total"] == count > 5000
    assert snap["distinct_shapes"] <= obs.MAX_SHAPES
    assert len(snap["xff"]) <= obs.MAX_SHAPES
    assert snap["other_overflow"] > 0
    assert len(snap["top_shapes"]) <= 20


# ----------------------------------------------------------------------
# 7. Can be switched off completely
# ----------------------------------------------------------------------

def test_disabled_registers_no_hook_and_records_nothing(app, monkeypatch):
    off = _make_app(monkeypatch, observe=False, hops=1)
    names = [f.__name__ for f in off.before_request_funcs.get(None, [])]
    assert "_observe_client_ip_chain" not in names
    for headers in SHAPES:
        _probe(off, headers)
    assert obs.snapshot()["total"] == 0


def test_enabled_registers_hook_before_rate_limiting(app, monkeypatch):
    on = _make_app(monkeypatch, observe=True, hops=1)
    names = [f.__name__ for f in on.before_request_funcs.get(None, [])]
    assert names.index("_observe_client_ip_chain") < names.index("enforce_rate_limits")


def test_no_public_endpoint_exposes_observation(app, monkeypatch):
    on = _make_app(monkeypatch, observe=True, hops=1)
    rules = [r.rule for r in on.url_map.iter_rules()]
    assert not [r for r in rules if "observ" in r.lower() or "client-ip" in r.lower()]
