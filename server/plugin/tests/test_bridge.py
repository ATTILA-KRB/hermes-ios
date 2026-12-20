"""Tests d'intégration : vrais endpoints iroh en local (relais n0 requis) contre un faux serveur HTTP."""
import asyncio
import hashlib
import os
import time

import pytest

from conftest import connect, get, request, request_or_error
from pocket_link_pkg import bridge as bridge_mod

pytestmark = pytest.mark.integration


async def allowed_client(state, make_client, name="test"):
    client = await make_client()
    state.allow(str(client.id()), name)
    return client


async def test_get_relaye_octet_pour_octet(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port)
    client = await allowed_client(state, make_client)
    conn = await connect(client, bridge)
    raw = b"GET /health?x=1 HTTP/1.1\r\nHost: 127.0.0.1:8642\r\nAuthorization: Bearer cle-de-test\r\nConnection: close\r\n\r\n"
    resp = await request(conn, raw)
    assert api.received == [raw]                       # rien ajouté, rien retiré
    digest = hashlib.sha256(b"").hexdigest().encode()
    assert resp == b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % len(digest) + digest


async def test_post_corps_300ko(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port)
    client = await allowed_client(state, make_client)
    conn = await connect(client, bridge)
    body = os.urandom(300 * 1024)
    raw = (b"POST /v1/chat HTTP/1.1\r\nHost: x\r\nContent-Type: application/octet-stream\r\n"
           b"Content-Length: %d\r\nConnection: close\r\n\r\n" % len(body)) + body
    resp = await request(conn, raw)
    assert api.received == [raw]
    assert resp.endswith(hashlib.sha256(body).hexdigest().encode())


async def test_sse_chunked_au_fil_de_l_eau(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port)
    client = await allowed_client(state, make_client)
    conn = await connect(client, bridge)
    stamps = []
    t0 = time.monotonic()
    resp = await request(conn, get("/sse"),
                         on_chunk=lambda c: stamps.append(time.monotonic() - t0) if b"data:" in c else None)
    assert resp.count(b"data: jeton") == 4
    assert resp.endswith(b"0\r\n\r\n")
    assert len(stamps) == 4
    gaps = [b - a for a, b in zip(stamps, stamps[1:])]
    print("écarts SSE mesurés (s):", [round(g, 2) for g in gaps])
    assert all(0.25 < g < 0.8 for g in gaps)           # le serveur émet toutes les 0,4 s : pas de tampon


async def test_pair_inconnu_refuse(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port)
    intrus = await make_client()
    conn = await connect(intrus, bridge)
    data, err = await request_or_error(conn, get())
    assert data == b""
    assert api.received == []                          # rien n'a atteint l'API
    await asyncio.sleep(0.3)
    assert "403" in str(conn.close_reason()) or "non appaire" in str(conn.close_reason())


async def test_alpn_inconnu_refuse(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port)
    client = await allowed_client(state, make_client)
    for alpn in (b"hermes-api/2", b"autre/1"):
        with pytest.raises(Exception):
            await connect(client, bridge, alpn)
    assert api.received == []
    conn = await connect(client, bridge)                # l'ALPN valide fonctionne toujours
    assert (await request(conn, get())).startswith(b"HTTP/1.1 200")


async def test_api_eteinte_flux_ferme_et_pont_continue(state, make_bridge, make_client):
    import socket
    from conftest import FakeApi
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    bridge = await make_bridge(port)
    client = await allowed_client(state, make_client)
    conn = await connect(client, bridge)
    resp, err = await request_or_error(conn, get(), timeout=15)
    assert resp == b""                                  # flux terminé sans réponse
    # l'API revient sur le même port : le pont sert à nouveau, sur la même connexion
    api = await FakeApi().start(port)
    try:
        assert (await request(conn, get())).startswith(b"HTTP/1.1 200")
        conn2 = await connect(client, bridge)
        assert (await request(conn2, get())).startswith(b"HTTP/1.1 200")
    finally:
        await api.stop()


async def test_revocation_coupe_la_connexion_ouverte(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port, revoke_poll=0.2)
    client = await allowed_client(state, make_client)
    conn = await connect(client, bridge)
    assert (await request(conn, get())).startswith(b"HTTP/1.1 200")
    state.revoke(str(client.id())[:12])                # comme le ferait le CLI, autre processus
    deadline = time.monotonic() + 10
    while conn.close_reason() is None and time.monotonic() < deadline:
        await asyncio.sleep(0.1)
    assert conn.close_reason() is not None, "la connexion révoquée est restée ouverte"
    assert "revoque" in str(conn.close_reason()) or "403" in str(conn.close_reason())
    # une nouvelle connexion du même appareil est refusée
    conn2 = await connect(client, bridge)
    data, _ = await request_or_error(conn2, get())
    assert data == b""


async def test_allow_pris_en_compte_sans_redemarrage(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port)
    client = await make_client()
    conn = await connect(client, bridge)
    data, _ = await request_or_error(conn, get())
    assert data == b""
    state.allow(str(client.id()))
    conn = await connect(client, bridge)
    assert (await request(conn, get())).startswith(b"HTTP/1.1 200")


async def test_identifiant_stable_apres_redemarrage(state, api, make_bridge):
    first = await make_bridge(api.port)
    ident = first.endpoint_id
    assert len(ident) == 64 and state.read_endpoint_id() == ident
    assert state.bridge_info()["api_port"] == api.port
    await first.stop()
    assert state.bridge_info() is None
    second = await make_bridge(api.port)
    assert second.endpoint_id == ident


async def test_limite_de_flux_simultanes(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port, max_streams=2)
    client = await allowed_client(state, make_client)
    conn = await connect(client, bridge)
    held = [asyncio.create_task(request(conn, get("/hold"))) for _ in range(2)]
    while len(api.received) < 2:
        await asyncio.sleep(0.05)
    data, err = await request_or_error(conn, get("/health"), timeout=15)    # 3e flux : refusé
    assert data == b"" and err is not None
    api.release.set()
    results = await asyncio.gather(*held)
    assert all(r.endswith(b"fini") for r in results)
    assert (await request(conn, get("/health"))).startswith(b"HTTP/1.1 200")   # place libérée


async def test_limite_de_connexions_simultanees(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port, max_connections=1)
    c1 = await allowed_client(state, make_client)
    c2 = await allowed_client(state, make_client)
    conn1 = await connect(c1, bridge)
    assert (await request(conn1, get())).startswith(b"HTTP/1.1 200")
    conn2 = await connect(c2, bridge)
    data, _ = await request_or_error(conn2, get())
    assert data == b""
    assert (await request(conn1, get())).startswith(b"HTTP/1.1 200")        # la première continue


async def test_flux_inactif_coupe(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port, idle_timeout=1.0)
    client = await allowed_client(state, make_client)
    conn = await connect(client, bridge)
    t0 = time.monotonic()
    data, err = await request_or_error(conn, get("/silence"), timeout=20)
    elapsed = time.monotonic() - t0
    assert err is not None and data == b""             # coupure par réinitialisation, pas fin propre
    assert 0.9 < elapsed < 8
    assert (await request(conn, get())).startswith(b"HTTP/1.1 200")        # le pont continue
