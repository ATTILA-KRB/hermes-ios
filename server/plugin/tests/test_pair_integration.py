"""Appairage et gestion avec de vrais endpoints iroh (relais n0 requis) contre de faux serveurs HTTP locaux."""
import asyncio
import json
import socket
import sys

import pytest

from conftest import FakeApi, calls, connect, get, request, request_or_error
from pocket_link_pkg import bridge as bridge_mod
from pocket_link_pkg.mgmt import MgmtTokens
from pocket_link_pkg.pairing import PairingService, create_pairing

pytestmark = pytest.mark.integration

KEY = "cle-api-de-test"


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


async def pair(client, bridge, code, name="iPhone de test", raw=None):
    conn = await connect(client, bridge, bridge_mod.ALPN_PAIR)
    payload = raw if raw is not None else json.dumps({"v": 1, "code": code, "name": name}).encode()
    return json.loads(await request(conn, payload))


@pytest.fixture
async def mgmt_api():
    server = await FakeApi().start()
    yield server
    server.release.set()
    await server.stop()


@pytest.fixture
def make_paired_bridge(state, api, mgmt_api, make_bridge, fake_script):
    async def factory(key=KEY, **kwargs):
        service = PairingService(state, lambda: key, MgmtTokens(fake_script, python=sys.executable))
        return await make_bridge(api.port, mgmt_port=mgmt_api.port, mgmt_script=str(fake_script),
                                 pairing=service, **kwargs)
    return factory


async def test_appairage_complet_puis_requete_api(state, api, make_paired_bridge, make_client, fake_script):
    bridge = await make_paired_bridge()
    code = create_pairing(state, "Mac de test", 5)
    client = await make_client()
    reply = await pair(client, bridge, code)
    assert reply == {"ok": True, "v": 1, "api_key": KEY, "mgmt_token": "hmc_abcd1234efgh5678ijkl",
                     "mac_name": "Mac de test"}
    assert state.read_pairing() is None
    assert state.peers()[str(client.id())]["mgmt_token_id"] == "abcd1234"
    assert calls(fake_script) == [
        f"token issue --label=iPhone de test --device=iroh-{str(client.id())[:10]} --rotate --stdout"]
    # le client appairé passe maintenant sur hermes-api/1
    conn = await connect(client, bridge)
    assert (await request(conn, get())).startswith(b"HTTP/1.1 200")
    assert len(api.received) == 1


async def test_rejeu_refuse(state, make_paired_bridge, make_client):
    bridge = await make_paired_bridge()
    code = create_pairing(state, "Mac", 5)
    first, second = await make_client(), await make_client()
    assert (await pair(first, bridge, code))["ok"]
    assert await pair(second, bridge, code) == {"ok": False, "error": "aucun_code"}
    assert str(second.id()) not in state.peers()
    conn = await connect(second, bridge)
    data, _ = await request_or_error(conn, get())
    assert data == b""                                  # toujours inconnu sur hermes-api/1


async def test_mauvais_code_puis_requete_invalide_puis_api_indisponible(state, make_paired_bridge, make_client):
    bridge = await make_paired_bridge(key="")
    code = create_pairing(state, "Mac", 5)
    client = await make_client()
    assert await pair(client, bridge, "0" * 32) == {"ok": False, "error": "code_invalide"}
    assert await pair(client, bridge, None, raw=b"x" * 2000) == {"ok": False, "error": "requete_invalide"}
    assert await pair(client, bridge, code) == {"ok": False, "error": "api_indisponible"}
    assert state.read_pairing() is not None             # non consommé


async def test_pair_inconnu_refuse_sur_mgmt(state, make_paired_bridge, make_client, mgmt_api):
    bridge = await make_paired_bridge()
    intrus = await make_client()
    conn = await connect(intrus, bridge, b"hermes-mgmt/1")
    data, _ = await request_or_error(conn, get())
    assert data == b"" and mgmt_api.received == []
    await asyncio.sleep(0.3)
    assert "403" in str(conn.close_reason()) or "non appaire" in str(conn.close_reason())


async def test_mgmt_en_tete_pair_insere_une_fois(state, api, mgmt_api, make_paired_bridge, make_client):
    bridge = await make_paired_bridge()
    client = await make_client()
    state.allow(str(client.id()), "iPhone")
    conn = await connect(client, bridge, b"hermes-mgmt/1")
    body = b'{"a":1}'
    first = b"POST /api/kanban HTTP/1.1\r\n"
    others = (b"Host: 127.0.0.1\r\nX-Test: valeur\r\n"
              b"Content-Length: %d\r\nConnection: close\r\n\r\n" % len(body)) + body
    resp = await request(conn, first + others)
    assert resp.startswith(b"HTTP/1.1 200")
    peer = str(client.id()).encode()
    expected = first + b"X-Hermes-Peer: " + peer + b"\r\n" + others
    assert mgmt_api.received == [expected]
    assert expected.count(b"X-Hermes-Peer") == 1
    assert api.received == []                           # le port de l'API n'a rien reçu


async def test_mgmt_ligne_de_requete_trop_longue_refusee(state, mgmt_api, make_paired_bridge, make_client):
    bridge = await make_paired_bridge()
    client = await make_client()
    state.allow(str(client.id()))
    conn = await connect(client, bridge, b"hermes-mgmt/1")
    raw = b"GET /" + b"a" * 9000 + b" HTTP/1.1\r\nHost: x\r\n\r\n"
    data, err = await request_or_error(conn, raw, timeout=15)
    assert data == b"" and mgmt_api.received == []
    assert (await request(conn, get())).startswith(b"HTTP/1.1 200")      # le flux suivant passe


async def test_mgmt_port_ferme_flux_ferme_et_pont_vivant(state, api, make_bridge, make_client):
    bridge = await make_bridge(api.port, mgmt_port=free_port())
    client = await make_client()
    state.allow(str(client.id()))
    conn = await connect(client, bridge, b"hermes-mgmt/1")
    data, _ = await request_or_error(conn, get(), timeout=15)
    assert data == b""
    conn_api = await connect(client, bridge)
    assert (await request(conn_api, get())).startswith(b"HTTP/1.1 200")


async def test_jeton_de_gestion_revoque_par_revoke(state, make_paired_bridge, make_client, fake_script):
    from test_pairing import parse
    from pocket_link_pkg import cli
    bridge = await make_paired_bridge()
    code = create_pairing(state, "Mac", 5)
    client = await make_client()
    assert (await pair(client, bridge, code))["mgmt_token"] == "hmc_abcd1234efgh5678ijkl"
    mgmt = MgmtTokens(fake_script, python=sys.executable)
    assert await asyncio.to_thread(cli.run, parse("revoke", str(client.id())[:12]), state, mgmt=mgmt) == 0
    assert calls(fake_script)[-1] == "token revoke abcd1234"
    assert state.peers() == {}
