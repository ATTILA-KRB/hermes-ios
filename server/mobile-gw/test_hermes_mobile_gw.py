"""Tests de contrat hermes-mobile-gw (ADR-0001 rév. 3, amendements de sécurité A1–A12).

Lancement : python3 -m unittest -v server/mobile-gw/test_hermes_mobile_gw.py
Le proxy tourne en vrai (socket) devant un dashboard factice qui enregistre ce qu'il reçoit.
"""
import http.client
import importlib
import json
import os
import socket
import sys
import tempfile
import threading
import time
import unittest
import re
import urllib.parse
from unittest import mock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
PUBLIC = "mac.test.ts.net"
LOGIN = "utilisateur@github"
SESSION_TOKEN = "SESSION-TOKEN-NE-DOIT-JAMAIS-SORTIR-0123456789abcdef"


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class Upstream(BaseHTTPRequestHandler):
    seen = []
    mode = {}
    override = {}   # chemin -> objet JSON renvoyé tel quel (200)
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _json(self, code, obj, extra=None):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.send_header("Set-Cookie", "dash=1")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(b)
        except (ConnectionResetError, BrokenPipeError):   # le proxy coupe volontairement les réponses trop grosses
            pass

    def _any(self):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else b""
        Upstream.seen.append({"method": self.command, "path": self.path, "headers": dict(self.headers.items()),
                              "body_len": len(body)})
        Upstream.seen[-1]["body"] = body
        path = self.path.split("?")[0]
        m = Upstream.mode.get(path)
        if m == "nan":
            raw = b'{"ok": NaN}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)
            return
        if path in Upstream.override:
            return self._json(200, Upstream.override[path])
        if m == "redirect":
            return self._json(302, {}, {"Location": "http://evil/"})
        if m == "401":
            return self._json(401, {"detail": "nope"})
        if m == "huge":
            return self._json(200, {"x": "a" * (3 * 1024 * 1024)})
        data = {
            "/api/health": {"ok": True, "version": "0.23.5", "displayVersion": "0.23.5", "commit": "abc",
                            "auth_required": False},
            "/api/profiles": {"profiles": [
                {"name": "main", "path": "/Users/x/.hermes/profiles/main", "has_env": True, "model": "m",
                 "bot_title": "Mac", "ui_meta": {"a": 1}, "api_key": "sk-xxx"},
                {"name": "confidentiel", "path": "/Users/x/.hermes/profiles/confidentiel", "model": "m"}]},
            "/api/profiles/active": {"active": "confidentiel", "current": "main"},
            "/api/profiles/sessions/sidebar": {
                "recents": {"sessions": [{"id": "s1", "profile_name": "main", "cwd": "/x", "session_key": "k",
                                          "title": "ok"},
                                         {"id": "s2", "profile_name": "confidentiel", "title": "secret"},
                                         {"id": "s3", "profile_name": "main", "title": "Ticket CONFIDENTIEL 42"},
                                         {"id": "s4", "profile_name": "qa", "display_name": "Confidentiel interne"},
                                         {"id": "s5", "profile_name": "qa", "title": "t",
                                          "last_activity_description": "relance confidentiel"}],
                            "profiles_usage": {"main": {"tokens": 1}, "confidentiel": {"tokens": 2}},
                            "profiles_truncated": {"main": False, "confidentiel": True}},
                "cron": {"sessions": []}, "messaging": {"sessions": [{"id": "m1", "profile_name": "main",
                                                                       "title": "Confidentiel"}], "total": 3},
                "errors": ["/path"]},
            "/api/skills": [{"name": "a", "description": "d", "category": "c", "enabled": True, "path": "/p"},
                            {"name": "confidentiel-crm", "category": "productivity"},
                            {"name": "x", "category": "confidentiel"}],
            "/api/plugins/kanban/boards": {"boards": [{"slug": "default", "db_path": "/db", "total": 1},
                                                      {"slug": "confidentiel-board", "total": 9}], "current": "confidentiel-board"},
            "/api/plugins/kanban/board": {"columns": [{"name": "todo", "tasks": [
                {"id": "t_00000001", "title": "ok", "assignee": "main", "workspace_path": "/w", "claim_lock": "l"},
                {"id": "t_00000002", "title": "S", "assignee": "confidentiel"},
                {"id": "t_00000003", "title": "S2", "assignee": "qa", "created_by": "confidentiel"},
                {"id": "t_00000004", "title": "S3", "assignee": "qa", "tenant": "confidentiel"},
                {"id": "t_00000005", "title": "R", "assignee": "qa", "latest_summary": "rapport CONFIDENTIEL interne"},
                {"id": "t_00000006", "title": "B", "assignee": "qa", "body": "voir Confidentiel"}]}],
                "assignees": ["main", "confidentiel"], "tenants": ["confidentiel", "x"], "latest_event_id": 1, "now": 2},
            "/api/plugins/kanban/assignees": {"assignees": [{"name": "main"}, {"name": "confidentiel"}]},
            "/api/plugins/kanban/stats": {"by_status": {"todo": 5}, "by_assignee": {"confidentiel": {"todo": 2},
                                                                                    "main": {"todo": 3}}},
        }
        if path.startswith("/api/plugins/kanban/tasks/"):
            tid = path.rsplit("/", 1)[1]
            if tid == "t_0000000f":
                return self._json(404, {"detail": "no"})
            who = "confidentiel" if tid == "t_000000aa" else "main"
            tbody = "ticket Confidentiel" if tid == "t_000000bb" else "b"
            return self._json(200, {"task": {"id": tid, "assignee": who, "body": tbody, "workspace_path": "/w",
                                             "session_id": "x"},
                                    "comments": [{"id": 1, "author": "qa", "body": "c"},
                                                 {"id": 2, "author": "confidentiel", "body": "s"},
                                                 {"id": 3, "author": "qa", "body": "cf. interne confidentiel"}],
                                    "events": [{"payload": {"workspace_path": "/w"}}], "runs": []})
        if path in data:
            return self._json(200, data[path])
        return self._json(404, {"detail": "Not Found"})

    do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = _any


class GW(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        os.chmod(cls.tmp, 0o700)
        st = os.path.join(cls.tmp, "session-token")
        with open(st, "w") as f:
            f.write(SESSION_TOKEN)
        cls.up_port, cls.gw_port = free_port(), free_port()
        cfg = {"listen_port": cls.gw_port, "upstream_port": cls.up_port, "public_host": PUBLIC, "public_port": 8443,
               "tailscale_login": LOGIN, "session_token_file": st, "require_tailscale_guard": False,
               "rate_per_min": 10000,
               "isolated_profiles": ["confidentiel"], "isolated_tenants": ["confidentiel"],
               "isolated_keywords": ["confidentiel"]}
        with open(os.path.join(cls.tmp, "config.json"), "w") as f:
            json.dump(cfg, f)
        os.environ["HERMES_MOBILE_GW_HOME"] = cls.tmp
        sys.path.insert(0, HERE)
        cls.gw = importlib.import_module("hermes_mobile_gw")
        importlib.reload(cls.gw)
        cls.upsrv = ThreadingHTTPServer(("127.0.0.1", cls.up_port), Upstream)
        threading.Thread(target=cls.upsrv.serve_forever, daemon=True).start()
        cls.srv = cls.gw.Server(("127.0.0.1", cls.gw_port), cls.gw.Handler)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.tok = cls.issue("iphone", "read")
        cls.ro = cls.issue("ro", "read")

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.srv.server_close()
        cls.upsrv.shutdown()
        cls.upsrv.server_close()

    def setUp(self):
        self.gw.LIMITER.__init__()          # état de limiteur neuf : les tests ne se contaminent pas
        Upstream.override.clear()

    @classmethod
    def issue(cls, device, scopes, days=90):
        import io
        from contextlib import redirect_stdout
        buf = io.StringIO()
        with redirect_stdout(buf):
            cls.gw.main(["token", "issue", "--label", device, "--device", device, "--scopes", scopes,
                         "--days", str(days)])
        return buf.getvalue().strip()

    def req(self, method, path, tok="__default__", headers=None, body=None, raw=False):
        h = {"Host": "%s:8443" % PUBLIC, "Tailscale-User-Login": LOGIN}
        if tok == "__default__":
            tok = self.tok
        if tok:
            h["Authorization"] = "Bearer " + tok
        h.update(headers or {})
        h = {k: v for k, v in h.items() if v is not None}
        c = http.client.HTTPConnection("127.0.0.1", self.gw_port, timeout=10)
        if raw:
            c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
            for k, v in h.items():
                c.putheader(k, v)
            c.endheaders(body)
        else:
            c.request(method, path, body=body, headers=h)
        r = c.getresponse()
        data = r.read()
        c.close()
        try:
            js = json.loads(data) if data else None
        except ValueError:
            js = None
        return r.status, js, r, data

    # --- contrat ------------------------------------------------------------
    def test_allowlist_is_exactly_10_get_and_no_post(self):
        got = sorted((m, tpl, sc) for m, tpl, _rx, sc, _q, _p in self.gw.ROUTES)
        want = sorted([
            ("GET", "/api/health", "read"), ("GET", "/api/profiles", "read"),
            ("GET", "/api/profiles/active", "read"), ("GET", "/api/profiles/sessions/sidebar", "read"),
            ("GET", "/api/skills", "read"), ("GET", "/api/plugins/kanban/boards", "read"),
            ("GET", "/api/plugins/kanban/board", "read"), ("GET", "/api/plugins/kanban/tasks/{id}", "read"),
            ("GET", "/api/plugins/kanban/assignees", "read"), ("GET", "/api/plugins/kanban/stats", "read")])
        # Rév. 3 appliquée : 10 GET, aucun POST (la route d'upload du dashboard n'est plus exposée).
        self.assertEqual(got, want)
        self.assertEqual(sum(1 for m, *_ in self.gw.ROUTES if m == "GET"), 10)
        self.assertEqual(sum(1 for m, *_ in self.gw.ROUTES if m != "GET"), 0)
        self.assertIn("10 GET, aucun POST", self.gw.__doc__)

    def test_happy_paths(self):
        for p in ("/api/health", "/api/profiles", "/api/profiles/active", "/api/profiles/sessions/sidebar",
                  "/api/skills", "/api/plugins/kanban/boards", "/api/plugins/kanban/board",
                  "/api/plugins/kanban/tasks/t_0000abcd", "/api/plugins/kanban/assignees",
                  "/api/plugins/kanban/stats", "/api/plugins/kanban/board?board=equipe",
                  "/api/profiles/sessions/sidebar?recents_profile=main&recents_limit=20"):
            st, js, r, data = self.req("GET", p)
            self.assertEqual(st, 200, p)
            self.assertNotIn(SESSION_TOKEN.encode(), data)
            self.assertIsNone(r.getheader("Set-Cookie"), p)

    # --- A1 chemin / A2 query ---------------------------------------------
    def test_attack_table_paths(self):
        bad = ["/api/profiles/../env", "/api/%2e%2e/env", "/api/profiles%2fsessions", "/api//profiles",
               "/api/profiles;x", "/api/health/", "/API/HEALTH", "/api/%252e%252e/env", "/api/he\\alth",
               "/api/env", "/api/fs/read-text", "/api/pty", "/api/ws", "/api/config", "/api/cron/jobs",
               "/api/profiles/main", "/api/profiles/main/soul", "/api/profiles/main/setup-command",
               "/api/skills/content", "/api/plugins/kanban/tasks/t_123", "/api/plugins/kanban/tasks/T_0000ABCD",
               "/api/plugins/kanban/tasks/t_0000abcd/log", "/api/plugins/kanban/runs/3",
               "/api/plugins/kanban/config", "/api/chat/other", "/api/profiles/sessions", "/",
               "/api/health#x", "/api/health?x=1", "/api/skills?profile=main",
               "/api/plugins/kanban/board?board=default&board=equipe", "/api/plugins/kanban/board?board=Equipe",
               "/api/plugins/kanban/board?board=a%2fb", "/api/profiles/sessions/sidebar?recents_limit=9999",
               "/api/profiles/sessions/sidebar?recents_limit=-1", "/api/plugins/kanban/board?board",
               "/api/plugins/kanban/board?board=confidentiel-board", "/api/plugins/kanban/board?tenant=confidentiel",
               "/api/profiles/sessions/sidebar?recents_profile=confidentiel", "/api/health?" + "a" * 600]
        n0 = len(Upstream.seen)
        for p in bad:
            st, js, _r, _d = self.req("GET", p, raw=True)
            self.assertIn(st, (400, 404), p)
        self.assertEqual(len(Upstream.seen), n0, "aucune requête refusée ne doit atteindre l'amont")

    def raw_socket(self, request_line):
        s = socket.create_connection(("127.0.0.1", self.gw_port), timeout=5)
        s.sendall(request_line + ("\r\nHost: %s:8443\r\nTailscale-User-Login: %s\r\nAuthorization: Bearer %s"
                                  "\r\n\r\n" % (PUBLIC, LOGIN, self.tok)).encode())
        data = s.recv(4096)
        s.close()
        return int(data.split(b" ", 2)[1])

    def test_raw_socket_paths(self):
        for line in ("GET /api/h\u00e9alth HTTP/1.1".encode("utf-8"), b"GET /api/health\x00 HTTP/1.1",
                     b"GET http://evil/api/env HTTP/1.1", b"GET api/health HTTP/1.1",
                     b"GET /api/health HTTP/1.1\r\nHost: evil"):
            self.assertIn(self.raw_socket(line), (400, 404, 421), line)

    # --- méthodes -----------------------------------------------------------
    def test_methods(self):
        self.assertEqual(self.req("POST", "/api/profiles", body=b"{}")[0], 405)
        self.assertEqual(self.req("DELETE", "/api/plugins/kanban/tasks/t_0000abcd")[0], 405)
        self.assertEqual(self.req("PATCH", "/api/plugins/kanban/tasks/t_0000abcd", body=b"{}")[0], 405)
        # La route d'upload n'existe plus dans la liste blanche : 404 quelle que soit la méthode, amont jamais appelé.
        n0 = len(Upstream.seen)
        for method in ("POST", "PUT", "GET"):
            self.assertEqual(self.req(method, "/api/chat/file-upload?profile=main", body=b"x" if method != "GET" else None)[0],
                             404, method)
        self.assertEqual(len(Upstream.seen), n0)
        self.assertEqual(self.req("HEAD", "/api/health")[0], 404)
        self.assertEqual(self.req("OPTIONS", "/api/health")[0], 404)
        self.assertEqual(self.req("POST", "/api/env", body=b"{}")[0], 404)

    def test_get_with_body_refused(self):
        self.assertEqual(self.req("GET", "/api/health", body=b"x")[0], 400)

    # --- A9 Host / Origin ------------------------------------------------
    def test_host_origin(self):
        self.assertEqual(self.req("GET", "/api/health", headers={"Host": "evil.com"})[0], 421)
        self.assertEqual(self.req("GET", "/api/health", headers={"Host": PUBLIC})[0], 421)
        self.assertEqual(self.req("GET", "/api/health", headers={"Host": "127.0.0.1:9120"})[0], 421)
        self.assertEqual(self.req("GET", "/api/health", headers={"Host": "%s:443" % PUBLIC})[0], 421)
        self.assertEqual(self.req("GET", "/api/health", headers={"Host": "%s:8443" % PUBLIC.upper()})[0], 200)
        self.assertEqual(self.req("GET", "/api/health", headers={"Origin": "https://%s:8443" % PUBLIC})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", headers={"Origin": "null"})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", headers={"Referer": "https://x/"})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", headers={"Upgrade": "websocket",
                                                                  "Connection": "Upgrade"})[0], 400)
        self.assertEqual(self.req("GET", "/api/health", headers={"Transfer-Encoding": "chunked"},
                                  body=b"0\r\n\r\n", raw=True)[0], 400)

    # --- A8 identité Tailscale ----------------------------------------------
    def test_tailscale_login(self):
        self.assertEqual(self.req("GET", "/api/health", headers={"Tailscale-User-Login": None})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", headers={"Tailscale-User-Login": "x@github"})[0], 403)

    # --- A6/A7 jetons -------------------------------------------------------
    def test_tokens(self):
        self.assertEqual(self.req("GET", "/api/health", tok=None)[0], 401)
        self.assertEqual(self.req("GET", "/api/health", tok="hmc_zz")[0], 401)
        tid = self.tok.split("_")[1]
        self.assertEqual(self.req("GET", "/api/health", tok="hmc_%s_%s" % (tid, "A" * 43))[0], 401)
        self.assertEqual(self.req("GET", "/api/health", tok="hmc_deadbeef_%s" % ("A" * 43))[0], 401)
        self.assertEqual(self.req("GET", "/api/health", tok=SESSION_TOKEN)[0], 401)
        self.assertEqual(self.req("GET", "/api/health", headers={"Authorization": "Basic " + self.tok})[0], 401)
        st, js, r, _ = self.req("GET", "/api/health", tok=None)
        self.assertEqual(js, {"error": "unauthorized"})

    def test_revoke_and_expiry(self):
        t = self.issue("rev", "read")
        self.assertEqual(self.req("GET", "/api/health", tok=t)[0], 200)
        self.gw.main(["token", "revoke", t.split("_")[1]])
        self.assertEqual(self.req("GET", "/api/health", tok=t)[0], 401)
        e = self.issue("exp", "read", days=1)
        self.assertEqual(self.req("GET", "/api/health", tok=e)[0], 200)
        self._mutate_token(e.split("_")[1], expires=int(time.time()) - 5)
        self.assertEqual(self.req("GET", "/api/health", tok=e)[0], 401)

    def test_one_active_token_per_device(self):
        self.issue("dev1", "read")
        with self.assertRaises(SystemExit):
            self.issue("dev1", "read")

    def test_write_scope_not_issuable(self):
        with self.assertRaises(SystemExit):
            self.issue("w", "read,write")

    def test_upload_scope_not_issuable_but_legacy_token_still_reads(self):
        with self.assertRaises(SystemExit):
            self.issue("u", "upload")
        with self.assertRaises(SystemExit):
            self.issue("u2", "read,upload")
        # Un jeton déjà émis avec `upload` reste accepté pour ses GET `read` ; la route POST n'existe plus.
        t = self.issue("legacy", "read")
        self._mutate_token(t.split("_")[1], scopes=["read", "upload"])
        self.assertEqual(self.req("GET", "/api/health", tok=t)[0], 200)
        self.assertEqual(self.req("POST", "/api/chat/file-upload?profile=main", tok=t, body=b"x")[0], 404)
        # Un jeton qui ne porte QUE `upload` n'a plus aucune route.
        only = self.issue("legacy2", "read")
        self._mutate_token(only.split("_")[1], scopes=["upload"])
        self.assertEqual(self.req("GET", "/api/health", tok=only)[0], 404)

    def test_request_body_refused_on_get(self):
        n0 = len(Upstream.seen)
        self.assertEqual(self.req("GET", "/api/health", body=b"x")[0], 400)
        self.assertEqual(len(Upstream.seen), n0)

    def test_tokens_file_stored_hashed_0600(self):
        p = os.path.join(self.tmp, "tokens.json")
        self.assertEqual(os.stat(p).st_mode & 0o777, 0o600)
        with open(p) as f:
            raw = f.read()
        self.assertNotIn(self.tok.split("_", 2)[2], raw)

    # --- A3/A4 amont --------------------------------------------------------
    def test_upstream_headers_sanitized(self):
        Upstream.seen.clear()
        self.req("GET", "/api/plugins/kanban/board", headers={"Cookie": "c=1", "X-Forwarded-For": "1.2.3.4",
                                                                "X-Hermes-Session-Token": "forged"})
        h = {k.lower(): v for k, v in Upstream.seen[-1]["headers"].items()}
        self.assertEqual(h["host"], "127.0.0.1:%d" % self.up_port)
        self.assertEqual(h["x-hermes-session-token"], SESSION_TOKEN)
        for k in ("authorization", "cookie", "x-forwarded-for", "tailscale-user-login"):
            self.assertNotIn(k, h)
        self.assertEqual(Upstream.seen[-1]["path"], "/api/plugins/kanban/board?board=default")

    def test_upstream_redirect_401_huge(self):
        for path, mode in (("/api/skills", "redirect"), ("/api/health", "401"),
                           ("/api/profiles/sessions/sidebar", "huge")):
            Upstream.mode[path] = mode
            try:
                st, js, _r, data = self.req("GET", path)
                self.assertEqual(st, 502, path)
                self.assertEqual(js, {"error": "upstream_error"})
                self.assertNotIn(b"evil", data)
            finally:
                Upstream.mode.pop(path)

    def test_upstream_404_passthrough(self):
        self.assertEqual(self.req("GET", "/api/plugins/kanban/tasks/t_0000000f")[0], 404)

    # --- A5 projection / cloisonnement Confidentiel -----------------------------
    def test_projection_and_isolation(self):
        _, js, *_ = self.req("GET", "/api/profiles")
        self.assertEqual([p["name"] for p in js["profiles"]], ["main"])
        self.assertEqual(set(js["profiles"][0]), {"name", "model", "bot_title"})
        _, js, *_ = self.req("GET", "/api/profiles/active")
        self.assertEqual(js, {"active": None, "current": "main"})
        _, js, *_ = self.req("GET", "/api/profiles/sessions/sidebar")
        self.assertEqual([s["id"] for s in js["recents"]["sessions"]], ["s1"])
        self.assertNotIn("cwd", js["recents"]["sessions"][0])
        self.assertNotIn("session_key", js["recents"]["sessions"][0])
        self.assertNotIn("confidentiel", json.dumps(js))
        self.assertNotIn("errors", js)
        _, js, *_ = self.req("GET", "/api/plugins/kanban/boards")
        self.assertEqual([b["slug"] for b in js["boards"]], ["default"])
        self.assertIsNone(js["current"])
        self.assertNotIn("db_path", json.dumps(js))
        _, js, *_ = self.req("GET", "/api/plugins/kanban/board")
        self.assertEqual([t["id"] for t in js["columns"][0]["tasks"]], ["t_00000001"])
        self.assertNotIn("workspace_path", json.dumps(js))
        self.assertNotIn("confidentiel", json.dumps(js))
        st, js, *_ = self.req("GET", "/api/plugins/kanban/tasks/t_000000aa")
        self.assertEqual(st, 404)
        _, js, *_ = self.req("GET", "/api/plugins/kanban/tasks/t_0000abcd")
        self.assertEqual(set(js), {"task", "comments"})
        self.assertEqual([c["author"] for c in js["comments"]], ["qa"])
        self.assertNotIn("workspace_path", js["task"])
        self.assertNotIn("session_id", js["task"])
        _, js, *_ = self.req("GET", "/api/plugins/kanban/stats")
        self.assertEqual(js["by_status"], {"todo": 3})
        self.assertNotIn("confidentiel", js["by_assignee"])
        _, js, *_ = self.req("GET", "/api/skills")
        self.assertNotIn("path", js[0])
        self.assertEqual([x["name"] for x in js], ["a"])
        _, js, *_ = self.req("GET", "/api/plugins/kanban/assignees")
        self.assertEqual([a["name"] for a in js["assignees"]], ["main"])

    # --- A10 rate limit / A11 audit --------------------------------------------
    def test_rate_limit(self):
        t = self.issue("rl", "read")
        self.gw.CFG["rate_per_min"] = 60  # valeur de production (A10)
        try:
            codes = [self.req("GET", "/api/health", tok=t)[0] for _ in range(61)]
        finally:
            self.gw.CFG["rate_per_min"] = 10000
        self.assertEqual(codes[:60], [200] * 60)
        self.assertEqual(codes[60], 429)

    def test_auth_lockout_per_login_not_per_token(self):
        """Chaque tentative présente un jeton différent : le verrou compte par login, pas par empreinte."""
        codes = [self.req("GET", "/api/health", tok="hmc_deadbeef_" + chr(65 + i) * 43)[0] for i in range(11)]
        self.assertEqual(codes[:10], [401] * 10)
        self.assertEqual(codes[10], 429)

    def test_auth_lockout_precedes_verify(self):
        for i in range(10):
            self.req("GET", "/api/health", tok="hmc_deadbeef_" + chr(65 + i) * 43)
        with mock.patch.object(self.gw.STORE, "verify", wraps=self.gw.STORE.verify) as v:
            st = self.req("GET", "/api/health")[0]     # même un jeton valide : le limiteur passe avant verify
        self.assertEqual(st, 429)
        v.assert_not_called()

    def test_limiter_fails_bounded_and_purged(self):
        lim = self.gw.LIMITER
        for i in range(5000):
            lim.auth_fail("login-%d" % i)
        self.assertLessEqual(len(lim.fails), lim.MAX_KEYS)
        for _ in range(500):
            lim.auth_fail("seul")
        self.assertLessEqual(len(lim.fails["seul"]), self.gw.CFG["auth_fail_max"])
        old = time.time() - 10 * self.gw.CFG["auth_fail_window_s"]
        for k in lim.fails:
            lim.fails[k] = [old]
        lim.purge()
        self.assertEqual(lim.fails, {})

    def test_global_lockout_across_logins(self):
        lim = self.gw.LIMITER
        for i in range(self.gw.CFG["auth_fail_global_max"]):
            lim.auth_fail("l%d" % i)
        self.assertTrue(lim.auth_locked("jamais-vu"))

    def test_audit_no_secrets_no_query(self):
        self.req("GET", "/api/profiles/sessions/sidebar?recents_profile=main&recents_limit=5")
        self.req("GET", "/api/health", tok="hmc_deadbeef_" + "C" * 43)
        p = os.path.join(self.tmp, "audit.jsonl")
        for _ in range(50):                      # l'audit est écrit juste après l'envoi de la réponse
            with open(p) as f:
                raw = f.read()
            if '"fp"' in raw and "/api/profiles/sessions/sidebar" in raw:
                break
            time.sleep(0.05)
        self.assertEqual(os.stat(p).st_mode & 0o777, 0o600)
        for s in (SESSION_TOKEN, self.tok, "recents_profile", "C" * 43):
            self.assertNotIn(s, raw)
        last = [json.loads(x) for x in raw.splitlines()]
        self.assertTrue(any(r["route"] == "/api/profiles/sessions/sidebar" for r in last))
        self.assertTrue(any(len(r.get("fp", "")) == 8 for r in last))

    # --- correctifs de revue de sécurité ---------------------------------------------
    def _set(self, **kw):
        old = {k: self.gw.CFG[k] for k in kw}
        self.gw.CFG.update(kw)
        self.addCleanup(self.gw.CFG.update, old)

    def test_revue_handler_timeout_slowloris(self):
        """Connexion qui n'envoie jamais la fin des en-têtes : fermée après read_timeout_s."""
        self.assertEqual(self.gw.Handler.timeout, 15)
        self.assertEqual(self.gw.DEFAULTS["read_timeout_s"], 15)
        self._set(read_timeout_s=1)
        sk = socket.create_connection(("127.0.0.1", self.gw_port), timeout=10)
        t0 = time.monotonic()
        sk.sendall(b"GET /api/health HTTP/1.1\r\nHost: x")
        data = sk.recv(4096)
        sk.close()
        self.assertLess(time.monotonic() - t0, 5)
        self.assertNotIn(b"200 OK", data)

    def test_revue_isolated_keywords(self):
        _, js, *_ = self.req("GET", "/api/plugins/kanban/board")
        ids = [t["id"] for t in js["columns"][0]["tasks"]]
        self.assertNotIn("t_00000005", ids)                       # latest_summary
        self.assertNotIn("t_00000006", ids)                       # body
        self.assertEqual(self.req("GET", "/api/plugins/kanban/tasks/t_000000bb")[0], 404)
        _, js, *_ = self.req("GET", "/api/plugins/kanban/tasks/t_0000abcd")
        self.assertEqual([c["id"] for c in js["comments"]], [1])  # commentaire citant le mot-clé retiré
        self._set(isolated_keywords=["interne"])                    # mot-clé configurable
        _, js, *_ = self.req("GET", "/api/plugins/kanban/board")
        ids = [t["id"] for t in js["columns"][0]["tasks"]]
        self.assertNotIn("t_00000005", ids)
        self.assertIn("t_00000006", ids)

    def test_revue_c1_sidebar_keywords(self):
        _, js, *_ = self.req("GET", "/api/profiles/sessions/sidebar")
        self.assertEqual([s["id"] for s in js["recents"]["sessions"]], ["s1"])   # title/display_name/last_activity
        self.assertEqual(js["messaging"], {"sessions": [], "total": 0})        # total recalculé
        self.assertNotIn("confidentiel", json.dumps(js).lower())

    def test_revue_public_host_not_hardcoded(self):
        self.assertIsNone(self.gw.DEFAULTS["public_host"])
        with open(os.path.join(HERE, "hermes_mobile_gw.py"), encoding="utf-8") as f:
            src = f.read()
        self.assertNotRegex(src, r"\.ts\.net")   # aucun nom de tailnet en dur
        fake = mock.Mock(returncode=0, stdout=json.dumps({"Self": {"DNSName": "Node-X.tail123.ts.net."}}))
        self._set(public_host=None)
        with mock.patch.object(self.gw, "_tailscale_exe", return_value="/x/tailscale"), \
                mock.patch.object(self.gw.subprocess, "run", return_value=fake):
            self.assertEqual(self.gw.resolve_public_host(), "node-x.tail123.ts.net")
        bad = mock.Mock(returncode=0, stdout=json.dumps({"Self": {"DNSName": "evil.com."}}))
        with mock.patch.object(self.gw, "_tailscale_exe", return_value="/x/tailscale"), \
                mock.patch.object(self.gw.subprocess, "run", return_value=bad):
            with self.assertRaises(SystemExit):
                self.gw.resolve_public_host()
        self.assertEqual(self.req("GET", "/api/health")[0], 421)  # sans public_host résolu : tout est refusé
        self._set(public_host="Mac.Example.ts.net")
        self.assertEqual(self.gw.resolve_public_host(), "mac.example.ts.net")

    def test_revue_keychain_secret_not_in_argv(self):
        calls = []

        def fake_run(argv, **kw):
            calls.append((argv, kw))
            return mock.Mock(returncode=0, stderr="")
        with mock.patch.object(self.gw.subprocess, "run", side_effect=fake_run):
            import io
            from contextlib import redirect_stdout
            with redirect_stdout(io.StringIO()):
                self.gw.main(["token", "issue", "--label", "kc", "--device", "kcdev", "--scopes", "read",
                              "--keychain", "hermes-mobile-gw"])
        argv, kw = calls[-1]
        self.assertEqual(argv, ["/usr/bin/security", "-i"])
        m = re.search(r'-w "(hmc_[0-9a-f]{8}_[A-Za-z0-9_-]{43})"', kw["input"])
        self.assertIsNotNone(m)
        self.assertFalse(any(m.group(1) in a for a in argv))
        with self.assertRaises(SystemExit):
            self.gw.keychain_store('a" -w "x', "svc", "l", "c", m.group(1))

    def test_zz_corrupt_store_fails_closed(self):
        p = os.path.join(self.tmp, "tokens.json")
        with open(p) as f:
            good = f.read()
        try:
            with open(p, "w") as f:
                f.write("{corrupt")
            self.assertEqual(self.req("GET", "/api/health")[0], 503)
        finally:
            with open(p, "w") as f:
                f.write(good)
        self.assertEqual(self.req("GET", "/api/health")[0], 200)

    # --- lot durcissement ------------------------------------------------------
    def _mutate_token(self, tid, **kw):
        p = os.path.join(self.tmp, "tokens.json")
        with open(p) as f:
            data = json.load(f)
        for t in data["tokens"]:
            if t["id"] == tid:
                for k, v in kw.items():
                    if v == "__del__":
                        t.pop(k, None)
                    else:
                        t[k] = v
        with open(p, "w") as f:
            json.dump(data, f)
        os.utime(p, ns=(time.time_ns() + 10**9, time.time_ns() + 10**9))   # mtime forcé : relecture garantie

    def _audit_lines(self):
        with open(os.path.join(self.tmp, "audit.jsonl")) as f:
            return [json.loads(x) for x in f.read().splitlines()]

    def test_default_scopes_read_only(self):
        import io
        from contextlib import redirect_stdout
        buf = io.StringIO()
        with redirect_stdout(buf):
            self.gw.main(["token", "issue", "--label", "d", "--device", "defscope"])
        tid = buf.getvalue().strip().split("_")[1]
        tok = [t for t in self.gw._read_tokens() if t["id"] == tid][0]
        self.assertEqual(tok["scopes"], ["read"])
        self.assertEqual(self.req("POST", "/api/chat/file-upload?profile=main", tok=buf.getvalue().strip(), body=b"x")[0], 404)

    def test_token_without_valid_expiry_refused(self):
        for i, change in enumerate(({"expires": None}, {"expires": 0}, {"expires": "__del__"}, {"expires": "demain"})):
            t = self.issue("noexp%d" % i, "read")
            self.assertEqual(self.req("GET", "/api/health", tok=t)[0], 200)
            self._mutate_token(t.split("_")[1], **change)
            self.assertEqual(self.req("GET", "/api/health", tok=t)[0], 401, change)

    def test_days_bounded(self):
        import io
        from contextlib import redirect_stderr
        for d in ("0", "-1", "366", "abc"):
            with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit, msg=d):
                self.gw.main(["token", "issue", "--label", "d", "--device", "daysdev" + d.strip("-"), "--days", d])
        self.issue("days365", "read", days=365)
        self.issue("days1", "read", days=1)

    def test_login_truncated_in_audit(self):
        self.assertEqual(self.gw._clean_login("a\x00b\u202ec\n" + "x" * 100), "abc" + "x" * 61)
        self.req("GET", "/api/health", headers={"Tailscale-User-Login": "z" * 500})
        for _ in range(50):                      # l'audit est écrit juste après l'envoi de la réponse
            last = self._audit_lines()[-1]
            if last["decision"] == "tailscale_login" and len(last["login"]) == 64:
                break
            time.sleep(0.05)
        self.assertEqual(last["decision"], "tailscale_login")
        self.assertEqual(len(last["login"]), 64)

    def test_pre_auth_flood_does_not_flood_audit(self):
        self._set(pre_auth_max_per_min=5)
        n0 = len(self._audit_lines()) if os.path.exists(os.path.join(self.tmp, "audit.jsonl")) else 0
        codes = [self.req("GET", "/api/health", headers={"Tailscale-User-Login": "x@github"})[0] for _ in range(40)]
        self.assertEqual(codes[:5], [403] * 5)
        self.assertEqual(set(codes[5:]), {429})
        self.assertLessEqual(len(self._audit_lines()) - n0, 6)

    def test_empty_tailscale_login_refused(self):
        with self.assertRaises(SystemExit):
            self.gw.validate_config(dict(self.gw.CFG, tailscale_login=""))
        with self.assertRaises(SystemExit):
            self.gw.validate_config(dict(self.gw.CFG, tailscale_login="   "))
        self.gw.validate_config(dict(self.gw.CFG))
        self._set(tailscale_login="")
        self.assertEqual(self.req("GET", "/api/health", headers={"Tailscale-User-Login": ""})[0], 403)

    def test_ntfy_https_only(self):
        with self.assertRaises(SystemExit):
            self.gw.validate_config(dict(self.gw.CFG, alert_ntfy_url="http://ntfy.example/t"))
        self.gw.validate_config(dict(self.gw.CFG, alert_ntfy_url="https://ntfy.example/t"))
        for url, expected in (("http://ntfy.example/t", False), ("https://ntfy.example/t", True)):
            self._set(alert_ntfy_url=url)
            self.gw._ALERT_LAST.clear()
            with mock.patch.object(self.gw.threading, "Thread") as th:
                self.gw.alert("test_kind", {})
            self.assertEqual(th.called, expected, url)

    def test_tailscale_exe_order(self):
        self.assertEqual(self.gw._TAILSCALE_PATHS[0], "/Applications/Tailscale.app/Contents/MacOS/Tailscale")
        with mock.patch.object(self.gw.os.path, "exists", return_value=True):
            self.assertEqual(self.gw._tailscale_exe(), self.gw._TAILSCALE_PATHS[0])
        both = {"/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"}
        with mock.patch.object(self.gw.os.path, "exists", side_effect=lambda p: p in both):
            self.assertEqual(self.gw._tailscale_exe(), "/opt/homebrew/bin/tailscale")

    def test_upstream_nan_is_502(self):
        Upstream.mode["/api/health"] = "nan"
        try:
            st, js, *_ = self.req("GET", "/api/health")
        finally:
            Upstream.mode.pop("/api/health")
        self.assertEqual((st, js), (502, {"error": "upstream_error"}))
        with self.assertRaises(ValueError):
            self.gw.json.dumps({"x": float("nan")}, allow_nan=False)

    # --- cloisonnement : variantes Unicode / casse / sous-chaîne ----------------
    ISO_VARIANTS = ["CONFIDENTIEL", "Confidentiel-qa", "x-Confidentiel", "\uff43\uff4f\uff4e\uff46\uff49\uff44\uff45\uff4e\uff54\uff49\uff45\uff4c", "con\u200bfidentiel",
                    "CoNfIdEnTiEl", "con\u00adfidentiel", "\ufeffconfidentiel", "CONFIDENTIEL\u2060"]

    def test_isolation_unicode_variants_unit(self):
        gw = self.gw
        for v in self.ISO_VARIANTS:
            self.assertTrue(gw.task_isolated({"assignee": v}), repr(v))
            self.assertTrue(gw.task_isolated({"created_by": v}), repr(v))
            self.assertTrue(gw.task_isolated({"tenant": v}), repr(v))
            self.assertTrue(gw.session_isolated({"profile_name": v}), repr(v))
            self.assertTrue(gw.comment_isolated({"author": v}), repr(v))
            self.assertTrue(gw.name_isolated(v), repr(v))
        self.assertFalse(gw.task_isolated({"assignee": "main", "title": "ok", "tenant": "acme"}))
        # mot-clé libre : mêmes normalisations
        self.assertTrue(gw.task_isolated({"title": "Ticket CON\u200bFIDENTIEL"}))
        self.assertTrue(gw.task_isolated({"body": "\uff23\uff4f\uff4e\uff46\uff49\uff44\uff45\uff4e\uff54\uff49\uff45\uff4c"}))

    def test_isolation_projection_extended_fields(self):
        gw = self.gw
        prof = gw.project("profiles", {"profiles": [
            {"name": "ok", "description": "x"}, {"name": "Confidentiel-X"}, {"name": "b", "description": "pour CONFIDENTIEL"},
            {"name": "c", "display_name": "C\u200bonfidentiel"}, {"name": "d", "bot_title": "\uff43onfidentiel bot"}]})
        self.assertEqual([p["name"] for p in prof["profiles"]], ["ok"])
        sk = gw.project("skills", [{"name": "a", "description": "d"}, {"name": "b", "description": "cf. Confidentiel"},
                                   {"name": "CON\u200bFIDENTIEL-x"}, {"name": "c", "category": "Confidentiel"}])
        self.assertEqual([s["name"] for s in sk], ["a"])
        bd = gw.project("boards", {"boards": [{"slug": "default", "description": "ok"},
                                              {"slug": "equipe", "description": "board Confidentiel"},
                                              {"slug": "default", "name": "C\u200bonfidentiel"}], "current": "default"})
        self.assertEqual([b["description"] for b in bd["boards"]], ["ok"])
        act = gw.project("active", {"active": "CONFIDENTIEL", "current": "x-confidentiel"})
        self.assertEqual(act, {"active": None, "current": None})
        asg = gw.project("assignees", {"assignees": [{"name": "main"}, {"name": "Confidentiel2"}]})
        self.assertEqual([a["name"] for a in asg["assignees"]], ["main"])
        st = gw.project("stats", {"by_status": {"todo": 5}, "by_assignee": {"CONFIDENTIEL": {"todo": 2}, "main": {"todo": 3}}})
        self.assertEqual(st["by_status"], {"todo": 3})
        self.assertEqual(list(st["by_assignee"]), ["main"])
        sb = gw.project("sidebar", {"recents": {"sessions": [], "profiles_usage": {"Confidentiel": 1, "m": 2},
                                                "profiles_truncated": {"confidentiel": True, "m": False}}})
        self.assertEqual(list(sb["recents"]["profiles_usage"]), ["m"])
        bo = gw.project("board", {"columns": [], "assignees": ["m", "CONFIDENTIEL"], "tenants": ["x", "Confidentiel"]})
        self.assertEqual((bo["assignees"], bo["tenants"]), (["m"], ["x"]))

    def test_isolation_end_to_end_variants(self):
        tasks = [{"id": "t_%08x" % (i + 1), "title": "t", "assignee": v} for i, v in enumerate(self.ISO_VARIANTS)]
        tasks.append({"id": "t_000000ff", "title": "ok", "assignee": "main"})
        Upstream.override["/api/plugins/kanban/board"] = {"columns": [{"name": "todo", "tasks": tasks}]}
        _, js, *_ = self.req("GET", "/api/plugins/kanban/board")
        self.assertEqual([t["id"] for t in js["columns"][0]["tasks"]], ["t_000000ff"])
        Upstream.override["/api/profiles/active"] = {"active": "CONFIDENTIEL", "current": "main"}
        self.assertEqual(self.req("GET", "/api/profiles/active")[1], {"active": None, "current": "main"})

    def test_tenant_query_refused_if_contains_isolated(self):
        for q in ("confidentiel", "xconfidentielx", "confidentiel-eu", "my_confidentiel"):
            self.assertEqual(self.req("GET", "/api/plugins/kanban/board?tenant=" + q)[0], 404, q)
        self.assertEqual(self.req("GET", "/api/plugins/kanban/board?tenant=acme")[0], 200)
        self.assertEqual(self.req("GET", "/api/profiles/sessions/sidebar?recents_profile=xconfidentielx")[0], 404)
        self.assertTrue(self.gw.params_isolated({"tenant": "CoNfIdEnTiEl"}))   # appel direct : toute casse
        self.assertTrue(self.gw.params_isolated({"tenant": "con\u200bfidentiel"}))

    def test_empty_or_null_isolation_lists_hide_nothing(self):
        """Défauts vides, liste vide ou `null` en config : aucun masquage, aucun plantage (pas de repli sur un défaut)."""
        gw = self.gw
        self.assertEqual([gw.DEFAULTS[k] for k in ("isolated_profiles", "isolated_tenants", "isolated_keywords")], [[], [], []])
        with tempfile.TemporaryDirectory() as d, mock.patch.object(gw, "GW_HOME", d):
            with open(os.path.join(d, "config.json"), "w") as f:
                json.dump({"isolated_profiles": None, "isolated_tenants": [], "isolated_keywords": None}, f)
            cfg = gw.load_config()
        self.assertIsNone(cfg["isolated_keywords"])           # null n'est pas remplacé par le défaut
        self._set(**{k: cfg[k] for k in ("isolated_profiles", "isolated_tenants", "isolated_keywords")})
        self.assertFalse(gw.name_isolated("confidentiel"))
        self.assertFalse(gw.task_isolated({"assignee": "confidentiel", "title": "Ticket CONFIDENTIEL 42", "tenant": "confidentiel"}))
        self.assertFalse(gw.params_isolated({"tenant": "confidentiel"}))
        js = gw.project("assignees", {"assignees": [{"name": "main"}, {"name": "confidentiel"}]})
        self.assertEqual([a["name"] for a in js["assignees"]], ["main", "confidentiel"])
        sb = gw.project("sidebar", {"recents": {"sessions": [{"id": "s", "profile_name": "confidentiel", "title": "x"}],
                                                "profiles_usage": {}, "profiles_truncated": {}}})
        self.assertEqual(len(sb["recents"]["sessions"]), 1)

    # --- slowloris / connexions -------------------------------------------------
    def test_slowloris_one_byte_per_interval(self):
        """1 octet toutes les 0,3 s : chaque lecture passe sous read_timeout_s, seule l'échéance totale coupe."""
        self._set(read_timeout_s=5, header_deadline_s=1)
        sk = socket.create_connection(("127.0.0.1", self.gw_port), timeout=10)
        self.addCleanup(sk.close)
        t0 = time.monotonic()
        payload = b"GET /api/health HTTP/1.1\r\nHost: " + b"a" * 100
        closed = False
        for b in payload:
            try:
                sk.sendall(bytes([b]))
            except OSError:
                closed = True
                break
            time.sleep(0.3)
            if time.monotonic() - t0 > 6:
                break
        if not closed:
            sk.settimeout(3)
            try:
                closed = sk.recv(4096) == b""
            except (ConnectionResetError, BrokenPipeError):
                closed = True
        self.assertTrue(closed, "connexion non coupée")
        self.assertLess(time.monotonic() - t0, 4)

    def test_normal_request_still_fine_with_deadline(self):
        self._set(header_deadline_s=1)
        self.assertEqual(self.req("GET", "/api/health")[0], 200)

    def test_connection_cap(self):
        self._set(max_connections=3)
        port = free_port()
        srv = self.gw.Server(("127.0.0.1", port), self.gw.Handler)
        th = threading.Thread(target=srv.serve_forever, daemon=True)
        th.start()
        socks = []
        try:
            for _ in range(3):
                socks.append(socket.create_connection(("127.0.0.1", port), timeout=5))
            time.sleep(0.3)
            extra = socket.create_connection(("127.0.0.1", port), timeout=5)
            socks.append(extra)
            try:
                self.assertEqual(extra.recv(10), b"")          # fermée aussitôt
            except ConnectionResetError:
                pass
            # une place libérée est réutilisable
            socks.pop(0).close()
            time.sleep(0.5)
            ok = socket.create_connection(("127.0.0.1", port), timeout=5)
            socks.append(ok)
            ok.sendall(("GET /api/health HTTP/1.1\r\nHost: %s:8443\r\nTailscale-User-Login: %s\r\n"
                        "Authorization: Bearer %s\r\n\r\n" % (PUBLIC, LOGIN, self.tok)).encode())
            self.assertEqual(int(ok.recv(4096).split(b" ", 2)[1]), 200)
        finally:
            for s_ in socks:
                s_.close()
            srv.shutdown()
            srv.server_close()
            th.join(5)


PEER = "ab12cd34ef" + "0123456789" * 5 + "abcd"      # 64 hexa factices
assert len(PEER) == 64


class IrohGW(GW):
    """Écoute réservée au pont iroh (contrat A3/A4) : X-Hermes-Peer, Host 127.0.0.1, mêmes contrôles ensuite.
    Les tests listés dans REPLAYED sont ceux de l'écoute Tailscale, rejoués tels quels sur la nouvelle écoute."""

    REPLAYED = (
        "test_happy_paths", "test_attack_table_paths", "test_methods", "test_get_with_body_refused",
        "test_tokens", "test_revoke_and_expiry", "test_request_body_refused_on_get",
        "test_projection_and_isolation", "test_revue_isolated_keywords", "test_revue_c1_sidebar_keywords",
        "test_isolation_end_to_end_variants", "test_tenant_query_refused_if_contains_isolated",
        "test_upstream_redirect_401_huge", "test_upstream_404_passthrough", "test_rate_limit",
        "test_auth_lockout_per_login_not_per_token", "test_auth_lockout_precedes_verify",
    )

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.iroh_port = free_port()
        cls.isrv = cls.gw.Server(("127.0.0.1", cls.iroh_port), cls.gw.Handler, kind="iroh")
        threading.Thread(target=cls.isrv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.isrv.shutdown()
        cls.isrv.server_close()
        super().tearDownClass()

    def req(self, method, path, tok="__default__", headers=None, body=None, raw=False, port=None, ts=False):
        """Par défaut : écoute iroh, Host 127.0.0.1, un X-Hermes-Peer. `ts=True` : écoute Tailscale."""
        h = ({"Host": "%s:8443" % PUBLIC, "Tailscale-User-Login": LOGIN} if ts
             else {"Host": "127.0.0.1", "X-Hermes-Peer": PEER})
        if tok == "__default__":
            tok = self.tok
        if tok:
            h["Authorization"] = "Bearer " + tok
        h.update(headers or {})
        h = {k: v for k, v in h.items() if v is not None}
        self._audit_n = self._audit_count()       # _last_audit attend la ligne de CETTE requête
        c = http.client.HTTPConnection("127.0.0.1", port or (self.gw_port if ts else self.iroh_port), timeout=10)
        if raw:
            c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
            for k, v in h.items():
                c.putheader(k, v)
            c.endheaders(body)
        else:
            c.request(method, path, body=body, headers=h)
        r = c.getresponse()
        data = r.read()
        c.close()
        try:
            js = json.loads(data) if data else None
        except ValueError:
            js = None
        return r.status, js, r, data

    def test_iroh_one_request_per_connection(self):
        """Une seconde requête sur la même connexion (donc sans passer par le pont) n'est jamais servie."""
        one = ("GET /api/health HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Hermes-Peer: %s\r\n"
               "Authorization: Bearer %s\r\n\r\n")
        sk = socket.create_connection(("127.0.0.1", self.iroh_port), timeout=10)
        sk.sendall((one % (PEER, self.tok) + one % ("f" * 64, self.tok)).encode())
        data = b""
        while True:
            chunk = sk.recv(65536)
            if not chunk:
                break
            data += chunk
        sk.close()
        self.assertEqual(data.count(b"HTTP/1.1 "), 1)
        self.assertTrue(data.startswith(b"HTTP/1.1 200"))
        time.sleep(0.2)
        self.assertFalse(any(r["login"] == "iroh:ffffffffff" for r in self._audit_lines()))

    def _audit_count(self):
        try:
            return len(self._audit_lines())
        except FileNotFoundError:
            return 0

    def _last_audit(self):
        # L'audit est écrit juste après l'envoi de la réponse : attendre la ligne de la dernière requête,
        # sinon on lit celle de la précédente (course observée par intermittence).
        n0 = getattr(self, "_audit_n", 0)
        for _ in range(100):
            lines = self._audit_lines() if self._audit_count() else []
            if len(lines) > n0:
                return lines[-1]
            time.sleep(0.02)
        self.fail("aucune ligne d'audit pour la dernière requête")

    # --- A8 : X-Hermes-Peer ----------------------------------------------------
    def test_iroh_peer_header_required(self):
        n0 = len(Upstream.seen)
        self.assertEqual(self.req("GET", "/api/health")[0], 200)
        self.assertEqual(self.req("GET", "/api/health", headers={"X-Hermes-Peer": None})[0], 403)
        # un en-tête Tailscale ne remplace pas le pair, même avec la bonne valeur
        self.assertEqual(self.req("GET", "/api/health", headers={"X-Hermes-Peer": None,
                                                                 "Tailscale-User-Login": LOGIN})[0], 403)
        # deux en-têtes (même valeur, ou deux valeurs)
        for second in (PEER, "f" * 64):
            c = http.client.HTTPConnection("127.0.0.1", self.iroh_port, timeout=10)
            c.putrequest("GET", "/api/health", skip_host=True, skip_accept_encoding=True)
            for k, v in (("Host", "127.0.0.1"), ("X-Hermes-Peer", PEER), ("X-Hermes-Peer", second),
                         ("Authorization", "Bearer " + self.tok)):
                c.putheader(k, v)
            c.endheaders()
            st = c.getresponse().status
            c.close()
            self.assertEqual(st, 403, second)
        for bad in ("", PEER[:63], PEER + "a", PEER.upper(), "g" * 64, PEER + " x", "0x" + PEER[2:],
                    PEER[:32] + "\t" + PEER[33:]):
            self.assertEqual(self.req("GET", "/api/health", headers={"X-Hermes-Peer": bad})[0], 403, repr(bad))
        self.assertEqual(len(Upstream.seen), n0 + 1, "seule la requête valide atteint l'amont")

    def test_iroh_listener_type_comes_from_server_not_headers(self):
        # Tailscale + X-Hermes-Peer : ne gagne rien (login Tailscale toujours exigé, Host Tailscale toujours exigé)
        self.assertEqual(self.req("GET", "/api/health", ts=True, headers={"Tailscale-User-Login": None})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", ts=True, headers={"Tailscale-User-Login": None,
                                                                          "X-Hermes-Peer": PEER})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", ts=True, headers={"Host": "127.0.0.1",
                                                                          "X-Hermes-Peer": PEER})[0], 421)
        st, *_ = self.req("GET", "/api/health", ts=True, headers={"X-Hermes-Peer": PEER})
        self.assertEqual(st, 200)
        self.assertEqual(self._last_audit()["login"], LOGIN)            # la clé reste le login Tailscale
        # iroh + Tailscale-User-Login : ne gagne rien (Host Tailscale refusé, pair toujours exigé)
        self.assertEqual(self.req("GET", "/api/health", headers={"X-Hermes-Peer": None,
                                                                 "Tailscale-User-Login": LOGIN})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", headers={"Host": "%s:8443" % PUBLIC,
                                                                 "Tailscale-User-Login": LOGIN})[0], 421)
        # présent en plus d'un pair valide : ignoré, et la clé d'audit est celle du pair
        self.assertEqual(self.req("GET", "/api/health", headers={"Tailscale-User-Login": "x@github"})[0], 200)
        self.assertEqual(self._last_audit()["login"], "iroh:" + PEER[:10])
        self.assertEqual(self.gw.Server.__init__.__kwdefaults__["kind"], "tailscale")

    # --- A9 : Host exactement 127.0.0.1, Origin, Upgrade -----------------------------
    def test_iroh_host_origin_upgrade(self):
        for host in ("evil.com", PUBLIC, "%s:8443" % PUBLIC, "127.0.0.1:%d" % self.iroh_port, "127.0.0.1:9120",
                     "localhost", "127.0.0.2", "", "127.0.0.1.evil.com"):
            self.assertEqual(self.req("GET", "/api/health", headers={"Host": host}, raw=True)[0], 421, repr(host))
        c = http.client.HTTPConnection("127.0.0.1", self.iroh_port, timeout=10)
        c.putrequest("GET", "/api/health", skip_host=True, skip_accept_encoding=True)
        for k, v in (("Host", "127.0.0.1"), ("Host", "127.0.0.1"), ("X-Hermes-Peer", PEER),
                     ("Authorization", "Bearer " + self.tok)):
            c.putheader(k, v)
        c.endheaders()
        self.assertEqual(c.getresponse().status, 421)
        c.close()
        self.assertEqual(self.req("GET", "/api/health", headers={"Host": "127.0.0.1."})[0], 200)   # point final toléré comme A9
        self.assertEqual(self.req("GET", "/api/health", headers={"Origin": "https://127.0.0.1"})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", headers={"Origin": "null"})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", headers={"Referer": "https://x/"})[0], 403)
        self.assertEqual(self.req("GET", "/api/health", headers={"Upgrade": "websocket",
                                                                 "Connection": "Upgrade"})[0], 400)
        self.assertEqual(self.req("GET", "/api/health", headers={"Transfer-Encoding": "chunked"},
                                  body=b"0\r\n\r\n", raw=True)[0], 400)

    # --- jeton, liste blanche, amont -----------------------------------------------------
    def test_iroh_token_and_allowlist(self):
        self.assertEqual(self.req("GET", "/api/health", tok=None)[0], 401)
        self.assertEqual(self.req("GET", "/api/health", tok="hmc_deadbeef_" + "A" * 43)[0], 401)
        self.assertEqual(self.req("GET", "/api/health", tok=SESSION_TOKEN)[0], 401)
        n0 = len(Upstream.seen)
        for p in ("/api/env", "/api/pty", "/api/profiles/main", "/api/health/", "/api/%2e%2e/env", "/"):
            self.assertEqual(self.req("GET", p, raw=True)[0], 404, p)
        self.assertEqual(self.req("POST", "/api/profiles", body=b"{}")[0], 405)
        self.assertEqual(len(Upstream.seen), n0)

    def test_iroh_upstream_headers_sanitized(self):
        Upstream.seen.clear()
        self.req("GET", "/api/plugins/kanban/board", headers={"Cookie": "c=1", "X-Forwarded-For": "1.2.3.4",
                                                              "Tailscale-User-Login": LOGIN})
        h = {k.lower(): v for k, v in Upstream.seen[-1]["headers"].items()}
        self.assertEqual(h["host"], "127.0.0.1:%d" % self.up_port)
        self.assertEqual(h["x-hermes-session-token"], SESSION_TOKEN)
        for k in ("authorization", "cookie", "x-forwarded-for", "tailscale-user-login", "x-hermes-peer"):
            self.assertNotIn(k, h)

    # --- A10 / A11 : la clé « login » est iroh:<10 hexa> ------------------------------------
    def test_iroh_lockout_and_audit_keyed_by_peer(self):
        other = "1" * 64
        codes = [self.req("GET", "/api/health", tok="hmc_deadbeef_" + chr(65 + i) * 43)[0] for i in range(11)]
        self.assertEqual(codes[:10], [401] * 10)
        self.assertEqual(codes[10], 429)
        self.assertEqual(self.req("GET", "/api/health", headers={"X-Hermes-Peer": other})[0], 200)  # autre pair : libre
        self.assertTrue(self.gw.LIMITER.auth_locked("iroh:" + PEER[:10]))
        self.assertFalse(self.gw.LIMITER.auth_locked("iroh:" + other[:10]))
        self.assertFalse(self.gw.LIMITER.auth_locked(LOGIN))                     # l'écoute Tailscale n'est pas touchée
        self.assertEqual(self.req("GET", "/api/health", ts=True)[0], 200)
        self.req("GET", "/api/health", headers={"X-Hermes-Peer": other, "Authorization": None})
        last = self._last_audit()
        self.assertEqual(last["decision"], "auth_invalid")
        self.assertEqual(last["login"], "iroh:" + other[:10])
        with open(os.path.join(self.tmp, "audit.jsonl")) as f:
            raw = f.read()
        self.assertNotIn(PEER, raw)          # seuls les 10 premiers hexa sont journalisés

    def test_iroh_refusals_before_peer_have_empty_login(self):
        self.req("GET", "/api/health", headers={"X-Hermes-Peer": None})
        last = self._last_audit()
        self.assertEqual((last["decision"], last["login"]), ("peer", ""))


# Les tests hérités de l'écoute Tailscale qui ne sont pas rejoués ici ne s'exécutent pas sur cette classe.
for _name in dir(GW):
    if _name.startswith("test") and _name not in IrohGW.REPLAYED and _name not in IrohGW.__dict__:
        setattr(IrohGW, _name, None)


class ConfigAndCli(unittest.TestCase):
    """Mode sans Tailscale, validation de configuration, `token issue --stdout`, démarrage réel."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        os.chmod(cls.tmp, 0o700)
        os.environ["HERMES_MOBILE_GW_HOME"] = cls.tmp
        sys.path.insert(0, HERE)
        cls.gw = importlib.import_module("hermes_mobile_gw")
        importlib.reload(cls.gw)

    def test_defaults(self):
        self.assertIs(self.gw.DEFAULTS["tailscale_enabled"], True)
        self.assertIsNone(self.gw.DEFAULTS["iroh_listen_port"])

    def test_validate_config(self):
        base = dict(self.gw.DEFAULTS, tailscale_login=LOGIN)
        self.gw.validate_config(dict(base))                                          # inchangé : Tailscale seul
        self.gw.validate_config(dict(base, iroh_listen_port=9122))                   # les deux
        self.gw.validate_config(dict(base, tailscale_enabled=False, tailscale_login="", iroh_listen_port=9122))
        for bad in (dict(base, tailscale_enabled=False),                              # aucune écoute
                    dict(base, tailscale_enabled=False, iroh_listen_port=None),
                    dict(base, tailscale_enabled="non", iroh_listen_port=9122),
                    dict(base, iroh_listen_port=0), dict(base, iroh_listen_port=70000),
                    dict(base, iroh_listen_port="9122"), dict(base, iroh_listen_port=True),
                    dict(base, iroh_listen_port=base["listen_port"]),
                    dict(base, tailscale_login="")):                                  # login toujours exigé si Tailscale actif
            with self.assertRaises(SystemExit, msg=repr(bad)):
                self.gw.validate_config(bad)

    def test_issue_stdout(self):
        import io
        from contextlib import redirect_stdout, redirect_stderr
        buf = io.StringIO()
        with redirect_stdout(buf):
            self.gw.main(["token", "issue", "--label", "l", "--device", "stdout-dev", "--stdout"])
        self.assertRegex(buf.getvalue(), r"\Ahmc_[0-9a-f]{8}_[A-Za-z0-9_-]{43}\n\Z")      # le jeton, rien d'autre
        with redirect_stderr(io.StringIO()), redirect_stdout(io.StringIO()) as out:
            with self.assertRaises(SystemExit) as cm:
                self.gw.main(["token", "issue", "--label", "l", "--device", "excl", "--stdout", "--keychain", "svc"])
        self.assertEqual((cm.exception.code, out.getvalue()), (2, ""))
        self.assertFalse(any(t["device"] == "excl" for t in self.gw._read_tokens()))   # rien d'émis

    def _serve(self, cfg, up_port):
        """Lance `serve` en vrai (processus séparé, ports libres) ; retourne (Popen, répertoire)."""
        import subprocess
        d = tempfile.mkdtemp()
        os.chmod(d, 0o700)
        st = os.path.join(d, "session-token")
        with open(st, "w") as f:
            f.write(SESSION_TOKEN)
        cfg = dict(cfg, upstream_port=up_port, session_token_file=st, require_tailscale_guard=False)
        with open(os.path.join(d, "config.json"), "w") as f:
            json.dump(cfg, f)
        env = dict(os.environ, HERMES_MOBILE_GW_HOME=d)
        p = subprocess.Popen([sys.executable, os.path.join(HERE, "hermes_mobile_gw.py"), "serve"], env=env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(lambda: (p.kill(), p.wait(), p.stdout.close(), p.stderr.close()))
        return p, d

    @staticmethod
    def _wait_port(port, proc):
        for _ in range(100):
            if proc.poll() is not None:
                return False
            try:
                socket.create_connection(("127.0.0.1", port), timeout=0.2).close()
                return True
            except OSError:
                time.sleep(0.1)
        return False

    def test_serve_refuses_without_any_listener(self):
        p, _ = self._serve({"tailscale_enabled": False}, free_port())
        out, err = p.communicate(timeout=20)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("aucune écoute active", err)

    def test_serve_iroh_only_real_run(self):
        up, iroh = free_port(), free_port()
        ups = ThreadingHTTPServer(("127.0.0.1", up), Upstream)
        threading.Thread(target=ups.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (ups.shutdown(), ups.server_close()))
        p, d = self._serve({"tailscale_enabled": False, "tailscale_login": "", "iroh_listen_port": iroh}, up)
        self.assertTrue(self._wait_port(iroh, p), "écoute iroh absente")
        env = dict(os.environ, HERMES_MOBILE_GW_HOME=d)
        import subprocess
        tok = subprocess.run([sys.executable, os.path.join(HERE, "hermes_mobile_gw.py"), "token", "issue", "--label",
                              "l", "--device", "dev", "--stdout"], env=env, capture_output=True, text=True, timeout=20)
        self.assertEqual(tok.returncode, 0, tok.stderr)
        token = tok.stdout.strip()
        self.assertRegex(token, r"\Ahmc_[0-9a-f]{8}_[A-Za-z0-9_-]{43}\Z")

        def get(port, headers):
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            c.request("GET", "/api/health", headers=headers)
            r = c.getresponse()
            r.read()
            c.close()
            return r.status
        auth = {"Authorization": "Bearer " + token}
        self.assertEqual(get(iroh, dict(auth, Host="127.0.0.1", **{"X-Hermes-Peer": PEER})), 200)
        self.assertEqual(get(iroh, dict(auth, Host="127.0.0.1")), 403)
        self.assertEqual(get(iroh, dict(auth, Host="127.0.0.1", **{"X-Hermes-Peer": PEER, "Authorization": "Bearer x"})), 401)
        self.assertIsNone(p.poll(), "le processus doit rester vivant")

    def test_serve_both_listeners_real_run(self):
        up, ts_port, iroh = free_port(), free_port(), free_port()
        ups = ThreadingHTTPServer(("127.0.0.1", up), Upstream)
        threading.Thread(target=ups.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (ups.shutdown(), ups.server_close()))
        p, d = self._serve({"listen_port": ts_port, "public_host": PUBLIC, "tailscale_login": LOGIN,
                            "iroh_listen_port": iroh}, up)
        self.assertTrue(self._wait_port(iroh, p) and self._wait_port(ts_port, p), "écoutes absentes")
        import subprocess
        token = subprocess.run([sys.executable, os.path.join(HERE, "hermes_mobile_gw.py"), "token", "issue", "--label",
                                "l", "--device", "dev", "--stdout"], env=dict(os.environ, HERMES_MOBILE_GW_HOME=d),
                               capture_output=True, text=True, timeout=20).stdout.strip()

        def get(port, headers):
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            c.request("GET", "/api/health", headers=dict(headers, Authorization="Bearer " + token))
            r = c.getresponse()
            r.read()
            c.close()
            return r.status
        ts_h = {"Host": "%s:8443" % PUBLIC, "Tailscale-User-Login": LOGIN}
        self.assertEqual(get(ts_port, ts_h), 200)
        self.assertEqual(get(iroh, {"Host": "127.0.0.1", "X-Hermes-Peer": PEER}), 200)
        self.assertEqual(get(iroh, ts_h), 421)
        self.assertEqual(get(ts_port, {"Host": "127.0.0.1", "X-Hermes-Peer": PEER}), 421)


class TokenContract(unittest.TestCase):
    """Contrat partage avec l'app iOS : contracts/hmc-token.regex + hmc-token.cases.json (valeurs factices)."""
    ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))

    @classmethod
    def setUpClass(cls):
        sys.path.insert(0, HERE)
        cls.gw = importlib.import_module("hermes_mobile_gw")
        with open(os.path.join(cls.ROOT, "contracts", "hmc-token.regex"), encoding="utf-8") as f:
            cls.body = f.read()
        with open(os.path.join(cls.ROOT, "contracts", "hmc-token.cases.json"), encoding="utf-8") as f:
            cls.cases = json.load(f)

    def test_contract_file_is_one_line_unanchored(self):
        self.assertNotIn("\n", self.body)
        self.assertFalse(self.body.startswith(("^", "\\A")) or self.body.endswith(("$", "\\Z")))

    def test_token_rx_is_anchored_contract(self):
        self.assertEqual(self.gw.TOKEN_RX.pattern, r"\A" + self.body + r"\Z")

    def test_shared_cases_raw(self):
        for s in self.cases["valid"]:
            self.assertIsNotNone(self.gw.TOKEN_RX.match(s), s)
        for s in self.cases["invalid"]:
            self.assertIsNone(self.gw.TOKEN_RX.match(s), repr(s))
        self.assertIsNone(self.gw.TOKEN_RX.match(self.cases["valid"][0] + "\n"))


if __name__ == "__main__":
    unittest.main()
