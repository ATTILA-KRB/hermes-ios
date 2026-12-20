"""Amorçage des tests : charge le plugin (dossier au nom avec tiret) comme paquet ``pocket_link_pkg``."""
from __future__ import annotations

import asyncio
import hashlib
import importlib.util
import sys
from pathlib import Path

import pytest

TESTS_DIR = Path(__file__).resolve().parent
PLUGIN_DIR = TESTS_DIR.parent / "pocket-link"
if str(TESTS_DIR) not in sys.path:
    sys.path.insert(0, str(TESTS_DIR))    # les tests importent les aides de ce module


def _load_package():
    spec = importlib.util.spec_from_file_location(
        "pocket_link_pkg", PLUGIN_DIR / "__init__.py", submodule_search_locations=[str(PLUGIN_DIR)])
    module = importlib.util.module_from_spec(spec)
    sys.modules["pocket_link_pkg"] = module
    spec.loader.exec_module(module)
    return module


_load_package()

from pocket_link_pkg import bridge as bridge_mod  # noqa: E402
from pocket_link_pkg.state import PocketState  # noqa: E402

CRLF = b"\r\n"


@pytest.fixture
def state(tmp_path):
    return PocketState(tmp_path / "plugin-data" / "pocket-link")


class FakeApi:
    """Faux serveur HTTP : enregistre les octets reçus, répond selon le chemin."""

    def __init__(self):
        self.received: list[bytes] = []
        self.release = asyncio.Event()
        self.server = None
        self.port = 0

    async def start(self, port: int = 0):
        self.server = await asyncio.start_server(self._handle, "127.0.0.1", port)
        self.port = self.server.sockets[0].getsockname()[1]
        return self

    async def stop(self):
        self.server.close()
        await self.server.wait_closed()

    async def _handle(self, reader, writer):
        try:
            head = await reader.readuntil(CRLF + CRLF)
            length = 0
            for line in head.split(CRLF):
                if line.lower().startswith(b"content-length:"):
                    length = int(line.split(b":")[1])
            body = await reader.readexactly(length) if length else b""
            self.received.append(head + body)
            path = head.split(b" ")[1]
            if path == b"/sse":
                writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
                             b"Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
                for i in range(4):
                    event = f"data: jeton {i}\n\n".encode()
                    writer.write(f"{len(event):x}\r\n".encode() + event + CRLF)
                    await writer.drain()
                    await asyncio.sleep(0.4)
                writer.write(b"0\r\n\r\n")
            elif path == b"/hold":
                await self.release.wait()
                writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nfini")
            elif path == b"/silence":
                await asyncio.sleep(30)
            else:
                payload = hashlib.sha256(body).hexdigest().encode()
                writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % len(payload)
                             + payload)
            await writer.drain()
        except (asyncio.IncompleteReadError, ConnectionError, asyncio.CancelledError):
            pass
        finally:
            writer.close()


@pytest.fixture
async def api():
    server = await FakeApi().start()
    yield server
    server.release.set()
    await server.stop()


async def start_bridge(state, port, **kwargs):
    bridge = bridge_mod.Bridge(state, port, **kwargs)
    await bridge.start()
    await asyncio.wait_for(bridge.endpoint.online(), 30)
    return bridge


@pytest.fixture
async def make_bridge(state):
    created = []

    async def factory(port, **kwargs):
        b = await start_bridge(state, port, **kwargs)
        created.append(b)
        return b

    yield factory
    for b in created:
        if b.endpoint is not None:
            await b.stop()


@pytest.fixture
async def make_client():
    import iroh
    endpoints = []

    async def factory():
        ep = await iroh.Endpoint.bind(iroh.EndpointOptions(preset=iroh.preset_n0()))
        endpoints.append(ep)
        return ep

    yield factory
    for ep in endpoints:
        try:
            await ep.close()
        except Exception:
            pass


async def connect(client, bridge, alpn=bridge_mod.ALPN):
    return await asyncio.wait_for(client.connect(bridge.endpoint.addr(), alpn), 30)


async def request(conn, raw: bytes, on_chunk=None, timeout: float = 30) -> bytes:
    """Un flux = une requête ; renvoie les octets reçus jusqu'à la fin ou l'erreur du flux."""
    async def run():
        bi = await conn.open_bi()
        send, recv = bi.send(), bi.recv()
        await send.write_all(raw)
        await send.finish()
        out = b""
        while True:
            chunk = await recv.read(65536)
            if not chunk:
                return out
            out += chunk
            if on_chunk:
                on_chunk(chunk)
    return await asyncio.wait_for(run(), timeout)


async def request_or_error(conn, raw: bytes, timeout: float = 30):
    """Comme request, mais renvoie (octets, erreur ou None)."""
    out = []
    try:
        await request(conn, raw, on_chunk=out.append, timeout=timeout)
    except asyncio.TimeoutError:
        raise
    except Exception as exc:
        return b"".join(out), exc
    return b"".join(out), None


def get(path: str = "/health") -> bytes:
    return f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".encode()


FAKE_SCRIPT = '''import sys
from pathlib import Path
Path(__file__).with_name("calls.log").open("a").write(" ".join(sys.argv[1:]) + "\\n")
if sys.argv[1:3] == ["token", "issue"]:
    if "--fail" in sys.argv:
        sys.exit(3)
    print("hmc_abcd1234efgh5678ijkl")
'''


@pytest.fixture
def fake_script(tmp_path):
    """Faux script mobile-gw : consigne ses arguments dans calls.log et émet un jeton fixe."""
    script = tmp_path / "fake_gw.py"
    script.write_text(FAKE_SCRIPT)
    return script


def calls(script: Path) -> list[str]:
    log = script.with_name("calls.log")
    return log.read_text().splitlines() if log.exists() else []
