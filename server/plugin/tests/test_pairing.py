"""Tests de l'appairage par code (sans iroh) : service, jeton de gestion, commande `pair`."""
import argparse
import json
import os
import stat

import pytest

from conftest import calls
from pocket_link_pkg import cli, pairing
from pocket_link_pkg.mgmt import MgmtTokens
from pocket_link_pkg.pairing import PairingService, create_pairing

PEER = "c" * 64
PEER2 = "d" * 64


class Clock:
    def __init__(self, now=1_000_000.0):
        self.now = now

    def __call__(self):
        return self.now


class FakeMgmt:
    def __init__(self, token="hmc_zzzz9999yyyy"):
        self.token, self.asked = token, []

    async def issue(self, label, peer_id):
        self.asked.append((label, peer_id))
        return self.token


def req(code, name="iPhone de test", v=1) -> bytes:
    return json.dumps({"v": v, "code": code, "name": name}).encode()


@pytest.fixture
def clock():
    return Clock()


@pytest.fixture
def make_service(state, clock):
    def factory(key="cle-de-test", mgmt=None):
        return PairingService(state, lambda: key, mgmt, clock)
    return factory


def new_code(state, clock, minutes=5, name="Mac de test"):
    return create_pairing(state, name, minutes, now=clock())


async def test_bon_code(state, clock, make_service):
    mgmt = FakeMgmt()
    code = new_code(state, clock)
    reply = await make_service(mgmt=mgmt).handle(req(code), PEER)
    assert reply == {"ok": True, "v": 1, "api_key": "cle-de-test", "mgmt_token": "hmc_zzzz9999yyyy",
                     "mac_name": "Mac de test"}
    assert state.read_pairing() is None                         # consommé
    assert state.peers()[PEER]["name"] == "iPhone de test"
    assert state.peers()[PEER]["mgmt_token_id"] == "zzzz9999"
    assert mgmt.asked == [("iPhone de test", PEER)]


async def test_sans_service_de_gestion_jeton_null(state, clock, make_service):
    code = new_code(state, clock)
    reply = await make_service().handle(req(code), PEER)
    assert reply["ok"] and reply["mgmt_token"] is None
    assert "mgmt_token_id" not in state.peers()[PEER]


async def test_mauvais_code_cinq_fois(state, clock, make_service):
    service = make_service()
    good = new_code(state, clock)
    bad = "0" * 32
    for i in range(1, 5):
        assert await service.handle(req(bad), PEER) == {"ok": False, "error": "code_invalide"}
        assert state.read_pairing()["attempts"] == i
    assert await service.handle(req(bad), PEER) == {"ok": False, "error": "code_invalide"}
    assert state.read_pairing() is None                          # supprimé au 5e échec
    assert await service.handle(req(good), PEER) == {"ok": False, "error": "aucun_code"}
    assert state.peers() == {}


async def test_code_expire(state, clock, make_service):
    code = new_code(state, clock, minutes=5)
    clock.now += 5 * 60
    assert await make_service().handle(req(code), PEER) == {"ok": False, "error": "code_expire"}
    assert state.peers() == {}
    assert await make_service().handle(req(code), PEER) == {"ok": False, "error": "aucun_code"}


async def test_rejeu(state, clock, make_service):
    service = make_service()
    code = new_code(state, clock)
    assert (await service.handle(req(code), PEER))["ok"]
    assert await service.handle(req(code), PEER2) == {"ok": False, "error": "aucun_code"}
    assert set(state.peers()) == {PEER}


async def test_pas_de_code(state, make_service):
    assert await make_service().handle(req("a" * 32), PEER) == {"ok": False, "error": "aucun_code"}


@pytest.mark.parametrize("raw", [
    b"", b"pas du json", b"[]", b"\xff\xfe",
    json.dumps({"v": 2, "code": "a" * 32, "name": "x"}).encode(),
    json.dumps({"v": True, "code": "a" * 32, "name": "x"}).encode(),
    json.dumps({"v": 1, "code": "A" * 32, "name": "x"}).encode(),       # majuscules refusées
    json.dumps({"v": 1, "code": "a" * 31, "name": "x"}).encode(),
    json.dumps({"v": 1, "code": "a" * 32, "name": "x" * 65}).encode(),
    json.dumps({"v": 1, "code": "a" * 32, "name": 5}).encode(),
    json.dumps({"v": 1, "code": "a" * 32}).encode(),
    json.dumps({"v": 1, "code": "a" * 32, "name": "x", "pad": "y" * 1100}).encode(),   # > 1024 octets
])
async def test_requete_invalide_ne_touche_pas_au_code(state, clock, make_service, raw):
    code = new_code(state, clock)
    assert await make_service().handle(raw, PEER) == {"ok": False, "error": "requete_invalide"}
    assert state.read_pairing()["attempts"] == 0
    assert (await make_service().handle(req(code), PEER))["ok"]


async def test_api_indisponible_ne_consomme_pas(state, clock, make_service):
    code = new_code(state, clock)
    assert await make_service(key="").handle(req(code), PEER) == {"ok": False, "error": "api_indisponible"}
    assert state.read_pairing() is not None and state.read_pairing()["attempts"] == 0
    assert state.peers() == {}
    assert (await make_service(key="cle").handle(req(code), PEER))["ok"]


async def test_nouveau_code_remplace_l_ancien(state, clock, make_service):
    old = new_code(state, clock)
    new = new_code(state, clock)
    assert await make_service().handle(req(old), PEER) == {"ok": False, "error": "code_invalide"}
    assert (await make_service().handle(req(new), PEER))["ok"]


def test_pairing_json_0600_sans_code_en_clair(state, clock):
    code = new_code(state, clock)
    assert stat.S_IMODE(os.stat(state.pairing_path).st_mode) == 0o600
    data = json.loads(state.pairing_path.read_text())
    assert set(data) == {"hash", "expires", "name", "attempts"}
    assert code not in state.pairing_path.read_text()
    assert data["hash"] == pairing.hash_code(code) and data["expires"] == clock() + 300


def test_lien():
    assert pairing.pair_link("a" * 64, "b" * 32) == f"hermes://pair?v=1&mac={'a' * 64}&code={'b' * 32}"


# --- jeton de gestion (faux script) ---

async def test_jeton_emis_par_le_faux_script(fake_script):
    import sys
    token = await MgmtTokens(fake_script, python=sys.executable).issue("iPhone", PEER)
    assert token == "hmc_abcd1234efgh5678ijkl"
    assert calls(fake_script) == [f"token issue --label=iPhone --device=iroh-{PEER[:10]} --rotate --stdout"]


async def test_jeton_script_absent_ou_en_echec(tmp_path, fake_script):
    import sys
    assert await MgmtTokens(tmp_path / "absent.py").issue("x", PEER) is None
    broken = tmp_path / "broken.py"
    broken.write_text("import sys; sys.exit(3)\n")
    assert await MgmtTokens(broken, python=sys.executable).issue("x", PEER) is None
    garbage = tmp_path / "garbage.py"
    garbage.write_text("print('pas un jeton')\n")
    assert await MgmtTokens(garbage, python=sys.executable).issue("x", PEER) is None


def test_revoke_du_jeton(fake_script):
    import sys
    mgmt = MgmtTokens(fake_script, python=sys.executable)
    assert mgmt.revoke("abcd1234") is True
    assert calls(fake_script) == ["token revoke abcd1234"]
    assert MgmtTokens(fake_script.with_name("absent.py")).revoke("abcd1234") is False


# --- commande pair et status ---

def parse(*argv):
    parser = argparse.ArgumentParser()
    cli.setup_parser(parser)
    return parser.parse_args(list(argv))


def test_pair_refuse_si_pont_arrete(state, capsys):
    assert cli.run(parse("pair"), state, api_key=lambda: "k") == 1
    assert "pas démarré" in capsys.readouterr().out
    assert state.read_pairing() is None


def test_pair_minutes_invalides(state, capsys):
    state.write_bridge_info(1)
    state.write_endpoint_id("a" * 64)
    assert cli.run(parse("pair", "--minutes", "0"), state, api_key=lambda: "k") == 2


def start_pair(state, clock, *argv, key="k", sleep=None):
    state.write_bridge_info(1)
    state.write_endpoint_id("a" * 64)
    return cli.run(parse("pair", *argv), state, api_key=lambda: key, clock=clock, sleep=sleep or (lambda s: None))


def test_pair_affiche_qr_et_lien_puis_appaire(state, capsys, clock):
    seen = {}

    def sleep(_):
        # simule l'appareil : au premier passage, consomme le code et ajoute le pair
        if "done" not in seen:
            seen["done"] = True
            seen["pairing"] = state.read_pairing()
            state.clear_pairing()
            state.allow(PEER, "iPhone de test")

    assert start_pair(state, clock, "--name", "Mon Mac", sleep=sleep) == 0
    out = capsys.readouterr().out
    assert seen["pairing"]["name"] == "Mon Mac" and seen["pairing"]["expires"] == clock() + 300
    assert "hermes://pair?v=1&mac=" + "a" * 64 + "&code=" in out
    assert "Appareil appairé : iPhone de test" in out
    qr = [line for line in out.splitlines() if line and set(line) <= set("█▀▄ ")]
    assert len(qr) > 10 and max(len(line) for line in qr) <= 80


def test_pair_code_expire(state, capsys, clock):
    def sleep(_):
        clock.now += 400
    assert start_pair(state, clock, sleep=sleep) == 1
    assert "Code expiré" in capsys.readouterr().out
    assert state.read_pairing() is None


def test_pair_code_annule_apres_trop_d_essais(state, capsys, clock):
    def sleep(_):
        state.clear_pairing()
        clock.now += 20
    assert start_pair(state, clock, sleep=sleep) == 1
    assert "annulé" in capsys.readouterr().out


def test_pair_sans_cle_api_avertit(state, capsys, clock):
    def sleep(_):
        clock.now += 400
    start_pair(state, clock, key="", sleep=sleep)
    assert "clé API" in capsys.readouterr().out


def test_pair_sans_qrcode_affiche_le_lien_seul(state, capsys, clock, monkeypatch):
    monkeypatch.setitem(__import__("sys").modules, "qrcode", None)       # l'import échoue
    def sleep(_):
        clock.now += 400
    start_pair(state, clock, sleep=sleep)
    out = capsys.readouterr().out
    assert "QR indisponible" in out and "hermes://pair?v=1" in out


def test_qr_tient_dans_80_colonnes(state):
    link = pairing.pair_link("a" * 64, "b" * 32)
    lines = cli.qr_lines(link)
    assert lines and max(len(line) for line in lines) <= 80 and len(lines) <= 40


def test_revoke_revoque_aussi_le_jeton(state, capsys, fake_script):
    import sys
    state.allow(PEER, "iPhone", "abcd1234")
    mgmt = MgmtTokens(fake_script, python=sys.executable)
    assert cli.run(parse("revoke", "cccc"), state, mgmt=mgmt) == 0
    assert state.peers() == {}
    assert calls(fake_script) == ["token revoke abcd1234"]
    assert "Jeton de gestion révoqué" in capsys.readouterr().out


def test_status_nouvelles_lignes(state, capsys, clock, monkeypatch):
    monkeypatch.setattr(cli, "api_reachable", lambda port: port == 7777)
    state.write_bridge_info(4242, 7777)
    kw = dict(clock=clock)
    cli.run(parse("status"), state, api_key=lambda: "", **kw)
    out = capsys.readouterr().out
    assert "API : clé absente" in out
    assert "Gestion : port joignable (127.0.0.1:7777)" in out
    assert "Code d'appairage en attente : non" in out
    new_code(state, clock)
    cli.run(parse("status"), state, api_key=lambda: "k", **kw)
    out = capsys.readouterr().out
    assert "API : clé présente" in out and "Code d'appairage en attente : oui" in out
