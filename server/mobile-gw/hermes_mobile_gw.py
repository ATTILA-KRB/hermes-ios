#!/usr/bin/env python3
"""hermes-mobile-gw — proxy à liste blanche devant le dashboard Hermes (ADR-0001 rév. 3).

    iPhone --tailnet--> tailscale serve --https=8443 --> 127.0.0.1:9121 (ce proxy)
           --> 127.0.0.1:9120 (hermes dashboard, jeton de session dédié, fichier 0600)
    iPhone --iroh-----> pont pocket-link (ALPN hermes-mgmt/1) --> 127.0.0.1:<iroh_listen_port> (ce proxy, X-Hermes-Peer)
           --> 127.0.0.1:9120

Surface v1 = 10 GET, aucun POST (scope `read`) ; aucun corps de requête accepté.
Tout le reste : 404 sans détail. Amendements de sécurité A1–A12 appliqués (renvois `# A<n>` dans le code).

Stdlib uniquement (Python ≥ 3.9, /usr/bin/python3) : aucune dépendance à reconstruire après
`hermes update`. Configuration : ~/.hermes/mobile-gw/config.json (voir README.md).

CLI :
  hermes_mobile_gw.py serve
  hermes_mobile_gw.py token issue --label L --device D [--scopes read] [--days 90 (1–365)] [--rotate] [--keychain SERVICE | --stdout]
  hermes_mobile_gw.py token list | token revoke <id>
  hermes_mobile_gw.py routes
"""
from __future__ import annotations

import argparse
import contextlib
import fcntl
import hashlib
import hmac
import http.client
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import threading
import time
import unicodedata
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# ------------------------------------------------------------------ config ----
GW_HOME = os.environ.get("HERMES_MOBILE_GW_HOME", os.path.join(os.path.expanduser("~"), ".hermes", "mobile-gw"))

DEFAULTS = {
    "listen_host": "127.0.0.1",
    "listen_port": 9121,
    "upstream_host": "127.0.0.1",
    "upstream_port": 9120,
    "public_host": None,                                # None = DNSName du nœud lu via `tailscale status --json`
    "public_port": 8443,
    "tailscale_enabled": True,                          # faux : pas d'écoute Tailscale (9121), ni login, ni public_host, ni A12b
    "iroh_listen_port": None,                           # entier = seconde écoute 127.0.0.1 réservée au pont iroh
    "tailscale_login": "",                              # A8 : OBLIGATOIRE si Tailscale actif (vide = démarrage refusé) ; différent = 403
    "session_token_file": os.path.join(os.path.expanduser("~"), ".hermes", "secrets", "dashboard", "session-token"),
    "exposed_boards": ["default", "equipe"],            # A5 : `board` limité à cette liste
    "default_board": "default",                         # injecté si le client n'en donne pas
    "isolated_profiles": [],                            # A5 : cloisonnement des profils confidentiels (vide = rien de masqué)
    "isolated_tenants": [],
    "isolated_keywords": [],                            # cartes/commentaires dont le texte cite ces mots : masqués
    "read_timeout_s": 15,                               # anti-slowloris : délai de lecture par socket
    "header_deadline_s": 10,                            # anti-slowloris : durée TOTALE ligne de requête + en-têtes
    "max_connections": 64,                              # connexions TCP simultanées (au-delà : fermées aussitôt)
    "pre_auth_max_per_min": 60,                         # refus avant authentification / min (au-delà : 429, plus d'audit)
    "rate_per_min": 60,                                 # A10
    "max_concurrency": 8,
    "auth_fail_max": 10,
    "auth_fail_window_s": 300,
    "auth_fail_global_max": 50,                         # échecs d'authentification tous logins confondus / fenêtre
    "max_response_bytes": 2 * 1024 * 1024,              # A3
    "upstream_timeout_s": 20,
    "token_default_days": 90,                           # A7
    "require_tailscale_guard": True,                    # A12b
    "alert_ntfy_url": None,                             # A11 : alertes poussées si renseigné (https:// uniquement)
}


def load_config() -> dict:
    cfg = dict(DEFAULTS)
    path = os.path.join(GW_HOME, "config.json")
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            cfg.update(json.load(f))
    return cfg


def validate_config(cfg: dict) -> None:
    """Refus au démarrage des configurations dangereuses."""
    ts = cfg.get("tailscale_enabled", True)
    port = cfg.get("iroh_listen_port")
    if not isinstance(ts, bool):
        raise SystemExit("tailscale_enabled doit être un booléen")
    if port is not None and (isinstance(port, bool) or not isinstance(port, int) or not 1 <= port <= 65535):
        raise SystemExit("iroh_listen_port doit être un entier entre 1 et 65535 (ou absent)")
    if not ts and port is None:
        raise SystemExit("aucune écoute active (tailscale_enabled faux et iroh_listen_port absent) : démarrage refusé")
    if ts and port is not None and port == cfg.get("listen_port"):
        raise SystemExit("iroh_listen_port doit différer de listen_port")
    if ts and not str(cfg.get("tailscale_login") or "").strip():
        raise SystemExit("tailscale_login vide : démarrage refusé (A8 : l'identité Tailscale attendue est obligatoire)")
    url = cfg.get("alert_ntfy_url")
    if url and not str(url).startswith("https://"):
        raise SystemExit("alert_ntfy_url doit commencer par https://")


CFG = load_config()
TOKENS_FILE = os.path.join(GW_HOME, "tokens.json")
LOCK_FILE = os.path.join(GW_HOME, ".tokens.lock")
AUDIT_FILE = os.path.join(GW_HOME, "audit.jsonl")
ALERTS_FILE = os.path.join(GW_HOME, "alerts.jsonl")
AUDIT_MAX = 10 * 1024 * 1024
AUDIT_KEEP = 5

TOKEN_RX = re.compile(r"\Ahmc_([0-9a-f]{8})_([A-Za-z0-9_-]{43})\Z")      # A6
PEER_RX = re.compile(r"\A[0-9a-f]{64}\Z")                                  # X-Hermes-Peer (écoute iroh)
SLUG_RX = re.compile(r"\A[a-z0-9_-]{1,64}\Z")                              # A2
PROFILE_RX = re.compile(r"\A[a-z0-9_-]{1,32}\Z")
RAW_PATH_RX = re.compile(r"\A/[A-Za-z0-9_/-]*\Z")                           # A1 (ASCII strict, sans % . ; \)
SENSITIVE_KEY_RX = re.compile(r"token|secret|key|password|env|path", re.I)  # A5
# `upload` n'est plus émis (rév. 3 appliquée) : un jeton déjà émis qui le porte reste valable pour ses GET `read`.
ISSUABLE_SCOPES = {"read"}                                                 # write = v2 (refusé)


# ------------------------------------------------------------------ routes ----
class Q:
    """Paramètre de query autorisé : slug (regex A2) ou entier borné."""

    def __init__(self, kind="slug", lo=1, hi=200):
        self.kind, self.lo, self.hi = kind, lo, hi

    def ok(self, v: str) -> bool:
        if self.kind == "int":
            return v.isdigit() and len(v) <= 4 and self.lo <= int(v) <= self.hi
        if self.kind == "profile":
            return bool(PROFILE_RX.match(v))
        return bool(SLUG_RX.match(v))


# (méthode, gabarit, regex du chemin brut, scope, params de query autorisés, projection)
ROUTES = [
    ("GET", "/api/health", r"/api/health", "read", {}, "health"),
    ("GET", "/api/profiles", r"/api/profiles", "read", {}, "profiles"),
    ("GET", "/api/profiles/active", r"/api/profiles/active", "read", {}, "active"),
    ("GET", "/api/profiles/sessions/sidebar", r"/api/profiles/sessions/sidebar", "read",
     {"recents_profile": Q("profile"), "recents_limit": Q("int", 1, 200)}, "sidebar"),
    ("GET", "/api/skills", r"/api/skills", "read", {}, "skills"),
    ("GET", "/api/plugins/kanban/boards", r"/api/plugins/kanban/boards", "read", {}, "boards"),
    ("GET", "/api/plugins/kanban/board", r"/api/plugins/kanban/board", "read",
     {"board": Q(), "tenant": Q()}, "board"),
    ("GET", "/api/plugins/kanban/tasks/{id}", r"/api/plugins/kanban/tasks/(?P<id>t_[0-9a-f]{8})", "read",
     {"board": Q()}, "task"),
    ("GET", "/api/plugins/kanban/assignees", r"/api/plugins/kanban/assignees", "read", {"board": Q()}, "assignees"),
    ("GET", "/api/plugins/kanban/stats", r"/api/plugins/kanban/stats", "read", {"board": Q()}, "stats"),
]
COMPILED = [(m, tpl, re.compile(r"\A" + rx + r"\Z"), sc, qp, pj) for m, tpl, rx, sc, qp, pj in ROUTES]
KANBAN_BOARD_ROUTES = {"board", "task", "assignees", "stats"}


# ---------------------------------------------------------------- jetons ----
def _sha(s: str) -> str:
    return hashlib.sha256(s.encode("utf-8")).hexdigest()


_DUMMY_HASH = _sha(secrets.token_urlsafe(32))


@contextlib.contextmanager
def _locked():
    os.makedirs(GW_HOME, mode=0o700, exist_ok=True)
    fd = os.open(LOCK_FILE, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


def _read_tokens() -> list:
    """Lève en cas d'erreur de lecture/parse : l'appelant échoue fermé (A7)."""
    if not os.path.exists(TOKENS_FILE):
        return []
    with open(TOKENS_FILE, encoding="utf-8") as f:
        data = json.load(f)
    toks = data["tokens"]
    if not isinstance(toks, list):
        raise ValueError("tokens.json: 'tokens' n'est pas une liste")
    return toks


def _write_tokens(tokens: list) -> None:
    os.makedirs(GW_HOME, mode=0o700, exist_ok=True)
    tmp = TOKENS_FILE + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump({"version": 1, "tokens": tokens}, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, TOKENS_FILE)  # A7 : écriture atomique


class TokenStore:
    def __init__(self):
        self._lock = threading.Lock()
        self._mtime = None
        self._by_id: dict = {}
        self._broken = False
        self._last_used: dict = {}
        self._last_flush = 0.0

    def _refresh(self):
        try:
            mt = os.stat(TOKENS_FILE).st_mtime_ns
        except FileNotFoundError:
            mt = -1
        if mt == self._mtime:
            return
        try:
            toks = _read_tokens()
            self._by_id = {t["id"]: t for t in toks}
            self._broken = False
        except Exception:  # noqa: BLE001 — A7 : fail closed
            self._by_id, self._broken = {}, True
        self._mtime = mt

    def verify(self, presented: str):
        """Retourne (token|None, raison). Même coût de hash que l'id existe ou non (A6)."""
        m = TOKEN_RX.match(presented or "")
        with self._lock:
            self._refresh()
            if self._broken:
                return None, "store_unreadable"
            tid, sec = (m.group(1), m.group(2)) if m else ("", "x")
            tok = self._by_id.get(tid)
            expected = tok["sha256"] if tok else _DUMMY_HASH
            good = hmac.compare_digest(_sha(sec), expected)
            if not (m and tok and good):
                return None, "invalid"
            if tok.get("revoked"):
                return None, "revoked"
            exp = tok.get("expires")
            # Jamais éternel : expires absent / null / 0 / non numérique = refusé.
            if isinstance(exp, bool) or not isinstance(exp, (int, float)) or exp <= 0:
                return None, "no_expiry"
            if time.time() > exp:
                return None, "expired"
            self._last_used[tid] = int(time.time())
            return tok, "ok"

    def flush_last_used(self, force=False):
        now = time.time()
        if not self._last_used or (not force and now - self._last_flush < 300):
            return
        pending, self._last_used = self._last_used, {}
        self._last_flush = now
        try:
            with _locked():
                toks = _read_tokens()
                for t in toks:
                    if t["id"] in pending:
                        t["last_used"] = pending[t["id"]]
                _write_tokens(toks)
        except Exception:  # noqa: BLE001
            pass


# ------------------------------------------------------------ rate limit ----
class Limiter:
    """Fenêtres glissantes. `fails` est borné (MAX_KEYS clés, ≤ auth_fail_max horodatages par clé) et purgé."""

    MAX_KEYS = 1024
    GLOBAL = "\x00global"

    def __init__(self):
        self.lock = threading.Lock()
        self.minute: dict = {}
        self.fails: dict = {}
        self.pre: list = []
        self.pre_suppressed = 0
        self._last_purge = time.time()

    @staticmethod
    def _window(store, key, span, limit, now):
        lst = [t for t in store.get(key, []) if now - t < span]
        store[key] = lst
        if len(lst) >= limit:
            return False, int(span - (now - lst[0])) + 1
        lst.append(now)
        return True, 0

    def allow(self, tid):
        with self.lock:
            return self._window(self.minute, tid, 60, CFG["rate_per_min"], time.time())

    # -- verrou d'authentification : compté par login et globalement, jamais par jeton présenté
    def _recent(self, key, now):
        return [t for t in self.fails.get(key, []) if now - t < CFG["auth_fail_window_s"]]

    def auth_locked(self, login) -> bool:
        now = time.time()
        with self.lock:
            return (len(self._recent(login, now)) >= CFG["auth_fail_max"]
                    or len(self._recent(self.GLOBAL, now)) >= CFG["auth_fail_global_max"])

    def auth_fail(self, login) -> int:
        now = time.time()
        with self.lock:
            if now - self._last_purge > 60:
                self._purge(now)
            n = 0
            for key, cap in ((login, CFG["auth_fail_max"]), (self.GLOBAL, CFG["auth_fail_global_max"])):
                if key not in self.fails and len(self.fails) >= self.MAX_KEYS:
                    self._purge(now)
                    if len(self.fails) >= self.MAX_KEYS:        # toujours plein : évince la clé la plus ancienne
                        oldest = min(self.fails, key=lambda k: self.fails[k][-1] if self.fails[k] else 0)
                        del self.fails[oldest]
                lst = self._recent(key, now)
                lst.append(now)
                self.fails[key] = lst[-cap:]
                if key == login:
                    n = len(self.fails[key])
            return n

    def _purge(self, now):
        self._last_purge = now
        for k in list(self.fails):
            lst = self._recent(k, now)
            if lst:
                self.fails[k] = lst
            else:
                del self.fails[k]

    def purge(self):
        with self.lock:
            self._purge(time.time())

    # -- refus avant authentification (login/Host/en-têtes/401) : plafonne audit et travail
    def pre_blocked(self) -> bool:
        now = time.time()
        with self.lock:
            self.pre = [t for t in self.pre if now - t < 60]
            return len(self.pre) >= CFG["pre_auth_max_per_min"]

    def pre_fail(self):
        """Compte un refus pré-auth. Retourne (auditer?, nb d'entrées supprimées à signaler)."""
        now = time.time()
        with self.lock:
            self.pre = [t for t in self.pre if now - t < 60]
            if len(self.pre) < CFG["pre_auth_max_per_min"]:
                self.pre.append(now)
                n, self.pre_suppressed = self.pre_suppressed, 0
                return True, n
            self.pre_suppressed += 1
            return False, 0

    def note_suppressed(self):
        with self.lock:
            self.pre_suppressed += 1


STORE = TokenStore()
LIMITER = Limiter()
SLOTS = threading.BoundedSemaphore(CFG["max_concurrency"])
_IO_LOCK = threading.Lock()
_ALERT_LAST: dict = {}


def _append_jsonl(path, rec):
    line = json.dumps(rec, ensure_ascii=False, separators=(",", ":"), allow_nan=False) + "\n"
    with _IO_LOCK:
        if path == AUDIT_FILE:
            with contextlib.suppress(FileNotFoundError):
                if os.path.getsize(path) > AUDIT_MAX:        # A11 : rotation 10 Mo × 5
                    for i in range(AUDIT_KEEP - 1, 0, -1):
                        src = "%s.%d" % (path, i)
                        if os.path.exists(src):
                            os.replace(src, "%s.%d" % (path, i + 1))
                    os.replace(path, path + ".1")
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as f:
            f.write(line)


def _clean_login(v) -> str:
    """Journalisation : caractères imprimables uniquement, 64 caractères au plus."""
    return "".join(c for c in str(v or "") if c.isprintable())[:64]


def audit(rec):
    rec = dict(rec, ts=time.strftime("%Y-%m-%dT%H:%M:%S%z"))
    _append_jsonl(AUDIT_FILE, rec)


def alert(kind, detail):
    """A11 : alertes vers alerts.jsonl (+ ntfy si configuré), au plus 1 / 10 min par type."""
    now = time.time()
    if now - _ALERT_LAST.get(kind, 0) < 600:
        return
    _ALERT_LAST[kind] = now
    rec = {"ts": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "kind": kind, "detail": detail}
    _append_jsonl(ALERTS_FILE, rec)
    url = CFG.get("alert_ntfy_url")
    if url and str(url).startswith("https://"):
        def _push():
            with contextlib.suppress(Exception):
                req = urllib.request.Request(url, data=("hermes-mobile-gw: %s %s" % (kind, json.dumps(detail))).encode(),
                                             headers={"Title": "hermes-mobile-gw", "Tags": "warning"})
                urllib.request.urlopen(req, timeout=5).close()
        threading.Thread(target=_push, daemon=True).start()


def _session_token() -> str:
    with open(CFG["session_token_file"], encoding="utf-8-sig") as f:
        return f.read().strip()


# ------------------------------------------------------------- projection ----
def _norm(v) -> str:
    """Comparaison de cloisonnement : NFKC, suppression des caractères de format (largeur nulle, trait d'union
    conditionnel, marques bidi…), casefold. Une variante typographique d'un nom isolé reste reconnue."""
    t = unicodedata.normalize("NFKC", str(v if v is not None else ""))
    t = "".join(c for c in t if unicodedata.category(c) != "Cf").casefold()
    t = unicodedata.normalize("NFKC", t)
    return "".join(c for c in t if unicodedata.category(c) != "Cf")


def _needles(*keys):
    return [n for k in keys for n in (_norm(x) for x in (CFG.get(k) or [])) if n]


def name_isolated(v) -> bool:
    """Champ structuré (assignee, created_by, tenant, profile_name, author, name…) : test par SOUS-CHAÎNE."""
    n = _norm(v)
    return any(k in n for k in _needles("isolated_profiles", "isolated_tenants", "isolated_keywords"))


def _mentions_isolated(*texts) -> bool:
    """Texte libre : mots-clés configurés (isolated_keywords), mêmes normalisations."""
    kws = _needles("isolated_keywords")
    return any(k in _norm(t) for t in texts for k in kws)


def params_isolated(params) -> bool:
    return any(name_isolated(params.get(k)) for k in ("tenant", "recents_profile", "profile") if params.get(k))


def _pick(d, keys):
    return {k: d[k] for k in keys if isinstance(d, dict) and k in d}


def mask(o):
    """A5 : supprime récursivement toute clé sensible."""
    if isinstance(o, dict):
        return {k: mask(v) for k, v in o.items() if not SENSITIVE_KEY_RX.search(k)}
    if isinstance(o, list):
        return [mask(v) for v in o]
    return o


def task_isolated(t) -> bool:
    return (name_isolated(t.get("assignee")) or name_isolated(t.get("created_by")) or name_isolated(t.get("tenant"))
            or _mentions_isolated(t.get("title"), t.get("body"), t.get("latest_summary"), t.get("result")))


def session_isolated(s) -> bool:
    return (name_isolated(s.get("profile_name"))
            or _mentions_isolated(s.get("title"), s.get("display_name"), s.get("last_activity_description")))


def comment_isolated(c) -> bool:
    return name_isolated(c.get("author")) or _mentions_isolated(c.get("body"))


def profile_isolated(p) -> bool:
    return (name_isolated(p.get("name"))
            or _mentions_isolated(p.get("description"), p.get("display_name"), p.get("bot_title")))


def skill_isolated(s) -> bool:
    return name_isolated(s.get("name")) or name_isolated(s.get("category")) or _mentions_isolated(s.get("description"))


def board_isolated(b) -> bool:
    return name_isolated(b.get("slug")) or _mentions_isolated(b.get("name"), b.get("description"))


PROFILE_F = ("name", "is_default", "model", "provider", "skill_count", "gateway_running", "description",
             "display_name", "bot_title", "has_alias")
SESSION_F = ("id", "source", "display_name", "title", "model", "profile_name", "parent_session_id", "chat_type",
             "started_at", "ended_at", "end_reason", "last_activity_at", "last_activity_description",
             "message_count", "estimated_cost_usd")
CARD_F = ("id", "title", "assignee", "status", "priority", "created_by", "created_at", "started_at",
          "completed_at", "tenant", "latest_summary", "comment_count", "progress", "link_counts", "block_kind", "age")
TASK_F = CARD_F + ("body", "result", "current_run_id", "goal_mode", "completion_contract")
COMMENT_F = ("id", "author", "body", "created_at")


def project(kind, data, params=None):
    if kind == "health":
        return _pick(data, ("ok", "version", "displayVersion"))
    if kind == "profiles":
        return {"profiles": [_pick(p, PROFILE_F) for p in data.get("profiles", []) if not profile_isolated(p)]}
    if kind == "active":
        return {k: (None if name_isolated(data.get(k)) else data.get(k)) for k in ("active", "current")}
    if kind == "sidebar":
        out = {}
        for grp in ("recents", "cron", "messaging"):
            g = data.get(grp) or {}
            raw = g.get("sessions", [])
            # C1 (revue de sécurité) : cloisonnement aussi sur le texte libre des sessions de profils non isolés.
            sess = [_pick(s, SESSION_F) for s in raw if not session_isolated(s)]
            out[grp] = {"sessions": sess}
            if grp == "messaging" and "total" in g:
                out[grp]["total"] = len(sess) if len(sess) != len(raw) or CFG.get("isolated_profiles") else g["total"]
        rec = data.get("recents") or {}
        if isinstance(rec.get("profiles_usage"), dict):
            out["recents"]["profiles_usage"] = {k: v for k, v in rec["profiles_usage"].items() if not name_isolated(k)}
        if isinstance(rec.get("profiles_truncated"), dict):
            out["recents"]["profiles_truncated"] = {k: v for k, v in rec["profiles_truncated"].items()
                                                    if not name_isolated(k)}
        return out
    if kind == "skills":
        return [_pick(s, ("name", "description", "category", "enabled", "locked", "usage", "provenance"))
                for s in (data if isinstance(data, list) else []) if not skill_isolated(s)]
    if kind == "boards":
        exp = set(CFG["exposed_boards"])
        return {"boards": [_pick(b, ("slug", "name", "description", "icon", "color", "archived", "is_current",
                                     "counts", "total"))
                           for b in data.get("boards", []) if b.get("slug") in exp and not board_isolated(b)],
                "current": data.get("current") if data.get("current") in exp else None}
    if kind == "board":
        return {"columns": [{"name": c.get("name"),
                             "tasks": [_pick(t, CARD_F) for t in c.get("tasks", []) if not task_isolated(t)]}
                            for c in data.get("columns", [])],
                "assignees": [a for a in data.get("assignees", []) if not name_isolated(a)],
                "tenants": [t for t in data.get("tenants", []) if not name_isolated(t)],
                "latest_event_id": data.get("latest_event_id"), "now": data.get("now")}
    if kind == "task":
        t = data.get("task") or {}
        if task_isolated(t):
            return None  # -> 404
        return {"task": _pick(t, TASK_F),
                "comments": [_pick(c, COMMENT_F) for c in data.get("comments", []) if not comment_isolated(c)]}
    if kind == "assignees":
        return {"assignees": [_pick(a, ("name", "on_disk", "counts")) for a in data.get("assignees", [])
                              if not name_isolated(a.get("name"))]}
    if kind == "stats":
        by_a = data.get("by_assignee") or {}
        by_s = dict(data.get("by_status") or {})
        for k, counts in by_a.items():          # retire les cartes cloisonnées des agrégats
            if name_isolated(k) and isinstance(counts, dict):
                for st, n in counts.items():
                    if isinstance(n, int) and isinstance(by_s.get(st), int):
                        by_s[st] = max(0, by_s[st] - n)
        return {"by_status": by_s, "by_assignee": {k: v for k, v in by_a.items() if not name_isolated(k)},
                "oldest_ready_age_seconds": data.get("oldest_ready_age_seconds"), "now": data.get("now")}
    raise KeyError(kind)


# ------------------------------------------------------------------- HTTP ----
class Reject(Exception):
    def __init__(self, code, decision, extra=None):
        super().__init__(decision)
        self.code, self.decision, self.extra = code, decision, extra or {}


ERR_BODY = {400: "bad_request", 401: "unauthorized", 403: "forbidden", 404: "not_found", 405: "method_not_allowed",
            408: "request_timeout", 413: "payload_too_large", 421: "misdirected_request", 429: "rate_limited", 502: "upstream_error",
            503: "unavailable"}


class _DeadlineReader:
    """Lecture tamponnée du socket avec échéance TOTALE optionnelle (anti-slowloris : 1 octet toutes les N secondes
    reste sous le délai par lecture, pas sous l'échéance). Armée pour la ligne de requête + les en-têtes,
    désarmée ensuite."""

    def __init__(self, sock):
        self.sock = sock
        self.buf = bytearray()
        self.deadline = None

    def arm(self, seconds):
        self.deadline = time.monotonic() + seconds

    def disarm(self):
        self.deadline = None
        with contextlib.suppress(OSError):
            self.sock.settimeout(CFG["read_timeout_s"])

    def _fill(self) -> bool:
        if self.deadline is not None:
            left = self.deadline - time.monotonic()
            if left <= 0:
                raise socket.timeout("header deadline")
            self.sock.settimeout(min(left, CFG["read_timeout_s"]))
        chunk = self.sock.recv(65536)
        if not chunk:
            return False
        self.buf += chunk
        return True

    def readline(self, limit=-1):
        while True:
            i = self.buf.find(b"\n")
            if i >= 0:
                n = i + 1
                break
            if 0 <= limit <= len(self.buf):
                n = limit
                break
            if not self._fill():
                n = len(self.buf)
                break
        if limit >= 0:
            n = min(n, limit)
        out = bytes(self.buf[:n])
        del self.buf[:n]
        return out

    def read1(self, n=-1):
        if not self.buf and not self._fill():
            return b""
        k = len(self.buf) if n is None or n < 0 else min(n, len(self.buf))
        out = bytes(self.buf[:k])
        del self.buf[:k]
        return out

    def read(self, n=-1):
        out = b""
        while n < 0 or len(out) < n:
            chunk = self.read1(-1 if n < 0 else n - len(out))
            if not chunk:
                break
            out += chunk
        return out

    def close(self):
        pass


class Handler(BaseHTTPRequestHandler):
    server_version = "hermes-mobile-gw"
    sys_version = ""
    protocol_version = "HTTP/1.1"
    timeout = 15  # anti-slowloris ; valeur effective : CFG["read_timeout_s"], posée dans setup()

    def setup(self):
        super().setup()
        self.connection.settimeout(CFG["read_timeout_s"])
        self.rfile.close()                       # remplace le fichier tamponné par la lecture à échéance
        self.rfile = _DeadlineReader(self.connection)

    def handle_one_request(self):
        self.rfile.arm(CFG["header_deadline_s"])  # ligne de requête + en-têtes : durée totale bornée
        try:
            super().handle_one_request()
        finally:
            self.rfile.deadline = None

    def parse_request(self):
        try:
            return super().parse_request()
        finally:
            self.rfile.disarm()

    def log_message(self, format, *args):  # noqa: A002 — l'audit JSONL remplace le log stderr
        pass

    def send_error(self, code, message=None, explain=None):  # erreurs de parsing http.server : corps neutre
        with contextlib.suppress(Exception):
            self._send(code, {"error": ERR_BODY.get(code, "error")}, close=True)

    def _send(self, code, obj, extra=None, close=False):
        body = json.dumps(obj, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        if close:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)
        return len(body)

    # -------------------------------------------------------------------------
    def _handle(self):
        t0 = time.monotonic()
        iroh = self.server.kind == "iroh"        # le type d'écoute vient du serveur, jamais d'un en-tête
        if iroh:
            # Un flux du pont = une requête : pas de seconde requête sur la même connexion (elle arriverait sans le
            # X-Hermes-Peer inséré par le pont, donc avec celui que le client aurait choisi).
            self.close_connection = True
        login = "" if iroh else self.headers.get("Tailscale-User-Login", "")
        rec = {"tok": None, "login": _clean_login(login), "method": self.command, "route": "<none>"}
        code, size = 500, 0
        acquired = SLOTS.acquire(blocking=False)
        try:
            if LIMITER.pre_blocked():            # flot de refus : plus de travail ni d'écriture d'audit
                rec["quiet"] = True
                raise Reject(429, "pre_auth_flood", {"Retry-After": "60"})
            if not acquired:
                raise Reject(429, "concurrency", {"Retry-After": "1"})
            route, params, qs = self._check_request(rec, login, iroh)
            code, size = self._forward(route, params, qs, rec)
            rec["decision"] = "proxied"
        except Reject as r:
            code, rec["decision"] = r.code, r.decision
            # Connexion fermée après tout refus : un corps éventuel non lu ne peut pas être
            # réinterprété comme requête suivante (smuggling).
            with contextlib.suppress(Exception):
                size = self._send(r.code, {"error": ERR_BODY.get(r.code, "error")}, r.extra, close=True)
        except (BrokenPipeError, ConnectionResetError):
            rec["decision"] = "client_gone"
        except Exception as exc:  # noqa: BLE001
            code, rec["decision"] = 502, "error:" + type(exc).__name__
            with contextlib.suppress(Exception):
                size = self._send(502, {"error": "upstream_error"}, close=True)
        finally:
            if acquired:
                SLOTS.release()
            rec.update(status=code, bytes=size, ms=int((time.monotonic() - t0) * 1000))
            self._audit_gated(rec)
            STORE.flush_last_used()

    @staticmethod
    def _audit_gated(rec):
        """Refus avant authentification : au plus `pre_auth_max_per_min` lignes d'audit / min (le reste est compté
        et résumé en une ligne), pour qu'un flot de 403 ne fasse pas tourner les 5 × 10 Mo."""
        quiet = rec.pop("quiet", False)
        extra = 0
        if quiet:
            LIMITER.note_suppressed()
            return
        if rec.get("tok") is None:
            ok, extra = LIMITER.pre_fail()
            if not ok:
                return
        with contextlib.suppress(OSError):
            if extra:
                audit({"tok": None, "login": "", "method": "-", "route": "<none>", "decision": "audit_suppressed",
                       "count": extra})
            audit(rec)

    def _check_request(self, rec, login, iroh=False):
        h = self.headers
        # A9 : Host exact, Origin/Referer interdits, pas d'Upgrade ni de chunked
        host = (h.get("Host") or "").strip().lower().rstrip(".")
        if iroh:                                  # écoute iroh : Host exactement 127.0.0.1
            if len(h.get_all("Host") or []) > 1 or host != "127.0.0.1":
                raise Reject(421, "bad_host")
        else:
            want = "%s:%d" % (str(CFG.get("public_host") or "").lower().rstrip("."), CFG["public_port"])
            if len(h.get_all("Host") or []) > 1 or not CFG.get("public_host") or host != want:
                raise Reject(421, "bad_host")
        if h.get("Origin") is not None or h.get("Referer") is not None:
            raise Reject(403, "origin_or_referer")
        if h.get("Upgrade") is not None or "upgrade" in (h.get("Connection") or "").lower():
            raise Reject(400, "upgrade")
        if h.get("Transfer-Encoding") is not None:
            raise Reject(400, "transfer_encoding")
        if iroh:
            # A8 (écoute iroh) : exactement un X-Hermes-Peer de 64 hexa, injecté par le pont ; la clé « login »
            # des limites et de l'audit devient iroh:<10 premiers hexa>.
            peers = h.get_all("X-Hermes-Peer") or []
            if len(peers) != 1 or not PEER_RX.match(peers[0]):
                raise Reject(403, "peer")
            login = "iroh:" + peers[0][:10]
            rec["login"] = login
        # A8 : identité Tailscale (défense en profondeur)
        elif not CFG["tailscale_login"] or login != CFG["tailscale_login"]:
            raise Reject(403, "tailscale_login")
        # A6/A10 : authentification. Les échecs sont comptés par login (et globalement), JAMAIS par jeton
        # présenté ; le limiteur passe AVANT verify.
        auth = h.get("Authorization") or ""
        presented = auth[7:].strip() if auth[:7].lower() == "bearer " else ""
        fp = _sha(presented)[:8]
        clean = _clean_login(login)
        if LIMITER.auth_locked(login):
            rec["fp"] = fp
            raise Reject(429, "auth_lockout", {"Retry-After": str(CFG["auth_fail_window_s"])})
        tok, why = STORE.verify(presented)
        if not tok:
            rec["fp"] = fp
            n = LIMITER.auth_fail(login)
            if why in ("revoked", "expired", "no_expiry"):
                alert("token_" + why, {"fp": fp, "login": clean})
            elif why == "store_unreadable":
                alert("store_unreadable", {})
                raise Reject(503, why)
            elif n >= 5:
                alert("auth_failures", {"fp": fp, "login": clean, "count": n})
            raise Reject(401, "auth_" + why, {"WWW-Authenticate": 'Bearer realm="hermes-mobile-gw"'})
        rec["tok"] = tok["id"]
        ok, retry = LIMITER.allow(tok["id"])
        if not ok:
            raise Reject(429, "rate_limited", {"Retry-After": str(retry)})
        # A1 : chemin brut
        raw = self.path
        if len(raw) > 512 or not raw.isascii():
            raise Reject(404, "bad_raw")
        path, _, query = raw.partition("?")
        if "#" in raw or not RAW_PATH_RX.match(path) or "//" in path or path.endswith("/") and path != "/":
            alert("off_allowlist", {"tok": tok["id"]})
            raise Reject(404, "bad_path")
        route = None
        for m, tpl, rx, sc, qp, pj in COMPILED:
            mt = rx.match(path)
            if mt:
                if m != self.command:
                    rec["route"] = tpl
                    raise Reject(405 if self.command not in ("HEAD", "OPTIONS") else 404, "method",
                                 {"Allow": m} if self.command not in ("HEAD", "OPTIONS") else None)
                route = (m, tpl, sc, qp, pj, mt.groupdict())
                break
        if route is None:
            alert("off_allowlist", {"tok": tok["id"]})
            raise Reject(404, "not_allowlisted")
        m, tpl, sc, qp, pj, groups = route
        rec["route"] = tpl
        if sc not in tok.get("scopes", []):
            raise Reject(404, "scope")  # pas d'indice d'existence
        # A2 : query en liste blanche
        if query:
            if not re.match(r"\A[A-Za-z0-9_=&-]*\Z", query):
                raise Reject(404, "bad_query")
            pairs = [p.split("=", 1) for p in query.split("&") if p]
            if any(len(p) != 2 for p in pairs):
                raise Reject(404, "bad_query")
            keys = [k for k, _ in pairs]
            if len(keys) != len(set(keys)) or any(k not in qp for k in keys):
                raise Reject(404, "bad_query")
            params = {k: v for k, v in pairs}
            if any(not qp[k].ok(v) for k, v in params.items()):
                raise Reject(404, "bad_query")
        else:
            params = {}
        # A5 : cloisonnement
        if "board" in params and params["board"] not in CFG["exposed_boards"]:
            raise Reject(404, "board_not_exposed")
        if pj in KANBAN_BOARD_ROUTES:
            params.setdefault("board", CFG["default_board"])
        if name_isolated(params.get("tenant")):           # sous-chaîne, toute casse / variante Unicode
            raise Reject(404, "tenant_isolated")
        for k in ("recents_profile", "profile"):
            if name_isolated(params.get(k)):
                raise Reject(404, "profile_isolated")
        if h.get("Content-Length") not in (None, "0"):
            raise Reject(400, "body_not_allowed")  # A1 : aucun corps de requête (surface GET seule)
        return route, params, groups

    def _forward(self, route, params, groups, rec):
        m, tpl, sc, qp, pj, g = route
        # A1 : URL amont reconstruite depuis le gabarit + groupes validés
        upath = tpl.replace("{id}", g.get("id", "")) if "{id}" in tpl else tpl
        if params:
            upath += "?" + urllib.parse.urlencode(sorted(params.items()))
        headers = {"Host": "%s:%d" % (CFG["upstream_host"], CFG["upstream_port"]),   # A3
                   "X-Hermes-Session-Token": _session_token(),                     # A4 (jamais loggé/renvoyé)
                   "Accept": "application/json", "Accept-Encoding": "identity", "Connection": "close"}
        conn = http.client.HTTPConnection(CFG["upstream_host"], CFG["upstream_port"],
                                          timeout=CFG["upstream_timeout_s"])
        try:
            conn.request(m, upath, headers=headers)
            resp = conn.getresponse()
            cap = CFG["max_response_bytes"]
            chunks, total = [], 0
            while True:                                   # A3 : plafond en streaming
                c = resp.read(65536)
                if not c:
                    break
                total += len(c)
                if total > cap:
                    raise Reject(502, "upstream_too_large")
                chunks.append(c)
            st = resp.status
        finally:
            conn.close()
        rec["upstream"] = st
        if 300 <= st < 400 or st in (401, 403):
            raise Reject(502, "upstream_%d" % st)        # A3/A4 : pas de redirection, refus amont = 502
        if st == 404:
            raise Reject(404, "upstream_404")
        if st == 413:
            raise Reject(413, "upstream_413")
        if st == 429:
            raise Reject(429, "upstream_429", {"Retry-After": "5"})
        if st >= 400:
            raise Reject(502 if st >= 500 else 400, "upstream_%d" % st)
        def _no_const(c):                                   # NaN / Infinity : JSON invalide
            raise ValueError(c)
        try:
            data = json.loads(b"".join(chunks).decode("utf-8"), parse_constant=_no_const)
        except ValueError:
            raise Reject(502, "upstream_not_json")
        out = project(pj, data, params)
        if out is None:
            raise Reject(404, "isolated")
        out = mask(out)
        return st, self._send(st, out)

    do_GET = do_HEAD = do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = do_TRACE = do_CONNECT = _handle


class Server(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 32

    def __init__(self, *a, kind="tailscale", **k):
        self.kind = kind                                    # "tailscale" ou "iroh" : fixé à la création de l'écoute
        super().__init__(*a, **k)
        self._conn_slots = threading.BoundedSemaphore(CFG["max_connections"])

    def process_request(self, request, client_address):
        if not self._conn_slots.acquire(blocking=False):    # plafond de connexions simultanées : fermée aussitôt
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self._conn_slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._conn_slots.release()


# ----------------------------------------------------------- démarrage ----
# Chemin de l'app et Homebrew (installés par l'utilisateur) avant /usr/local/bin (écrivable plus largement).
_TAILSCALE_PATHS = ("/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale",
                    "/usr/local/bin/tailscale")


def _tailscale_exe():
    return next((p for p in _TAILSCALE_PATHS if os.path.exists(p)), None)


def resolve_public_host():
    """public_host non codé en dur : config explicite, sinon DNSName MagicDNS du nœud (`tailscale status`)."""
    if CFG.get("public_host"):
        return str(CFG["public_host"]).lower().rstrip(".")
    exe = _tailscale_exe()
    if not exe:
        raise SystemExit("public_host absent et CLI tailscale introuvable — démarrage refusé")
    out = subprocess.run([exe, "status", "--json"], capture_output=True, text=True, timeout=10)
    name = ""
    with contextlib.suppress(ValueError, AttributeError):
        name = (json.loads(out.stdout or "{}").get("Self") or {}).get("DNSName") or ""
    name = name.lower().rstrip(".")
    if out.returncode != 0 or not re.match(r"\A[a-z0-9-]+(\.[a-z0-9-]+)*\.ts\.net\Z", name):
        raise SystemExit("public_host introuvable via `tailscale status` — démarrage refusé")
    return name


def tailscale_guard():
    """A12b : refuse de démarrer si Funnel est actif sur ce nœud."""
    exe = _tailscale_exe()
    if not exe:
        raise SystemExit("A12b: CLI tailscale introuvable — démarrage refusé")
    out = subprocess.run([exe, "serve", "status", "--json"], capture_output=True, text=True, timeout=10)
    if out.returncode != 0:
        raise SystemExit("A12b: `tailscale serve status` en échec — démarrage refusé")
    st = json.loads(out.stdout or "{}")
    if any(st.get("AllowFunnel", {}).values()):
        raise SystemExit("A12b: Funnel actif (%s) — démarrage refusé" % list(st["AllowFunnel"]))


def cmd_serve(_a):
    validate_config(CFG)
    ts = CFG["tailscale_enabled"]
    if ts and CFG["listen_host"] != "127.0.0.1":                         # A8 : assertion d'écoute
        raise SystemExit("listen_host doit être 127.0.0.1")
    if not os.path.exists(CFG["session_token_file"]):
        raise SystemExit("jeton de session dashboard absent")
    os.makedirs(GW_HOME, mode=0o700, exist_ok=True)
    os.chmod(GW_HOME, 0o700)
    _read_tokens()  # fail closed au démarrage si tokens.json illisible
    servers = []
    if ts:
        if CFG["require_tailscale_guard"]:
            tailscale_guard()
        CFG["public_host"] = resolve_public_host()
        srv = Server((CFG["listen_host"], CFG["listen_port"]), Handler)
        assert srv.server_address[0] == "127.0.0.1"
        servers.append(srv)
        print("hermes-mobile-gw %s:%d -> %s:%d, host=%s:%d" % (
            CFG["listen_host"], CFG["listen_port"], CFG["upstream_host"], CFG["upstream_port"],
            CFG["public_host"], CFG["public_port"]), file=sys.stderr, flush=True)
    if CFG["iroh_listen_port"] is not None:
        isrv = Server(("127.0.0.1", CFG["iroh_listen_port"]), Handler, kind="iroh")
        assert isrv.server_address[0] == "127.0.0.1"
        servers.append(isrv)
        print("hermes-mobile-gw iroh 127.0.0.1:%d -> %s:%d" % (
            CFG["iroh_listen_port"], CFG["upstream_host"], CFG["upstream_port"]), file=sys.stderr, flush=True)
    for extra in servers[1:]:
        threading.Thread(target=extra.serve_forever, daemon=True).start()
    servers[0].serve_forever()


_KC_ARG_RX = re.compile(r"\A[A-Za-z0-9 ._,=:()@/-]{1,200}\Z")


def keychain_store(account, service, label, comment, secret):
    """Écrit le jeton dans le Trousseau via `security -i` : le secret passe par stdin, jamais par argv
    (invisible dans `ps`). Les champs sont restreints à un jeu de caractères sans guillemet ni échappement."""
    for v in (account, service, label, comment):
        if not _KC_ARG_RX.match(v):
            raise SystemExit("champ Trousseau invalide : %r" % v)
    if not TOKEN_RX.match(secret):
        raise SystemExit("jeton invalide")
    line = 'add-generic-password -U -a "%s" -s "%s" -l "%s" -j "%s" -w "%s"\n' % (
        account, service, label, comment, secret)
    out = subprocess.run(["/usr/bin/security", "-i"], input=line, capture_output=True, text=True, timeout=30)
    if out.returncode != 0 or "error" in (out.stderr or "").lower():
        raise SystemExit("security add-generic-password en échec")


def _days(v):
    n = int(v)
    if not 1 <= n <= 365:
        raise argparse.ArgumentTypeError("--days doit être compris entre 1 et 365")
    return n


def cmd_issue(a):
    scopes = sorted({s.strip() for s in a.scopes.split(",") if s.strip()})
    if not scopes or not set(scopes) <= ISSUABLE_SCOPES:
        raise SystemExit("scope émissible : read (upload retiré en rév. 3, write = v2)")
    with _locked():
        toks = _read_tokens()
        now = int(time.time())
        active = [t for t in toks if t.get("device") == a.device and not t.get("revoked")
                  and isinstance(t.get("expires"), (int, float)) and t["expires"] >= now]
        if active and not a.rotate:
            raise SystemExit("jeton actif existant pour %s (%s) : --rotate pour le remplacer"
                             % (a.device, ",".join(t["id"] for t in active)))
        for t in active:
            t["revoked"] = now
        tid = secrets.token_hex(4)
        while any(t["id"] == tid for t in toks):
            tid = secrets.token_hex(4)
        sec = secrets.token_urlsafe(32)
        raw = "hmc_%s_%s" % (tid, sec)
        assert TOKEN_RX.match(raw)
        toks.append({"id": tid, "sha256": _sha(sec), "scopes": scopes, "label": a.label, "device": a.device,
                     "created": now, "expires": now + a.days * 86400, "last_used": None, "revoked": None})
        _write_tokens(toks)
    if a.keychain:  # remise hors canal : Trousseau de session, jamais stdout
        keychain_store(a.device, a.keychain, "%s (%s)" % (a.keychain, tid),
                       "Jeton hermes-mobile-gw scopes=%s expire=%s" % (
                           ",".join(scopes), time.strftime("%Y-%m-%d", time.localtime(now + a.days * 86400))), raw)
        print(json.dumps({"id": tid, "device": a.device, "scopes": scopes, "keychain_service": a.keychain}))
    else:                                   # défaut et --stdout : le jeton seul sur la sortie standard
        print(raw)


def cmd_list(_a):
    for t in _read_tokens():
        print(json.dumps({k: t.get(k) for k in ("id", "label", "device", "scopes", "created", "expires",
                                                "last_used", "revoked")}))


def cmd_revoke(a):
    with _locked():
        toks = _read_tokens()
        hit = [t for t in toks if t["id"] == a.id and not t.get("revoked")]
        for t in hit:
            t["revoked"] = int(time.time())
        _write_tokens(toks)
    print("révoqué" if hit else "introuvable ou déjà révoqué")


def cmd_routes(_a):
    for m, tpl, rx, sc, qp, pj in ROUTES:
        print("%-5s %-7s %s%s" % (m, sc, tpl, ("  ?" + ",".join(qp)) if qp else ""))


def main(argv=None):
    ap = argparse.ArgumentParser(prog="hermes-mobile-gw")
    sub = ap.add_subparsers(dest="cmd")
    sub.required = True
    sub.add_parser("serve").set_defaults(fn=cmd_serve)
    sub.add_parser("routes").set_defaults(fn=cmd_routes)
    tk = sub.add_parser("token").add_subparsers(dest="tcmd")
    tk.required = True
    i = tk.add_parser("issue")
    i.add_argument("--label", required=True)
    i.add_argument("--device", required=True)
    i.add_argument("--scopes", default="read")      # seul `read` est émissible
    i.add_argument("--days", type=_days, default=CFG["token_default_days"])
    i.add_argument("--rotate", action="store_true")
    dest = i.add_mutually_exclusive_group()
    dest.add_argument("--keychain")
    dest.add_argument("--stdout", action="store_true", help="jeton seul sur la sortie standard (pour le plugin)")
    i.set_defaults(fn=cmd_issue)
    tk.add_parser("list").set_defaults(fn=cmd_list)
    r = tk.add_parser("revoke")
    r.add_argument("id")
    r.set_defaults(fn=cmd_revoke)
    a = ap.parse_args(argv)
    a.fn(a)


if __name__ == "__main__":
    main()
