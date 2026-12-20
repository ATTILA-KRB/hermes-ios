"""Tests unitaires de l'état (sans iroh, sans réseau)."""
import json
import os
import stat

import pytest

from pocket_link_pkg.state import PocketState, resolve_api_port, short, valid_peer_id

A = "a" * 64
B = "b" * 64
AB = "ab" + "c" * 62


def mode(path):
    return stat.S_IMODE(os.stat(path).st_mode)


def test_cle_creee_une_fois_en_0600(state):
    key = state.secret_key()
    assert len(key) == 32
    assert mode(state.key_path) == 0o600
    assert mode(state.dir) == 0o700
    assert state.secret_key() == key
    assert [p.name for p in state.dir.iterdir()] == ["iroh.key"]   # pas de fichier temporaire résiduel


def test_cle_de_mauvaise_taille_refusee(state):
    state.ensure_dir()
    state.key_path.write_bytes(b"court")
    with pytest.raises(ValueError):
        state.secret_key()


def test_allow_ecrit_objet_0600_sans_residu(state):
    assert state.allow(A, "iPhone") is True
    data = json.loads(state.peers_path.read_text())
    assert set(data) == {A}
    assert data[A]["name"] == "iPhone"
    assert data[A]["added"].endswith("+00:00")
    assert mode(state.peers_path) == 0o600
    assert sorted(p.name for p in state.dir.iterdir()) == ["peers.json"]


def test_allow_deux_fois_conserve_la_date(state):
    state.allow(A, "iPhone")
    added = state.peers()[A]["added"]
    assert state.allow(A, "") is False
    assert state.peers()[A] == {"name": "iPhone", "added": added}


@pytest.mark.parametrize("bad", ["", "abc", "g" * 64, "A" * 64, "a" * 63, "a" * 65])
def test_id_invalide(state, bad):
    assert not valid_peer_id(bad)
    with pytest.raises(ValueError):
        state.allow(bad)


def test_ancien_format_liste(state):
    state.ensure_dir()
    state.peers_path.write_text(json.dumps([A, B]))
    assert state.peers() == {A: {"name": "", "added": ""}, B: {"name": "", "added": ""}}
    state.allow(AB)
    assert set(state.peers()) == {A, B, AB}
    assert isinstance(json.loads(state.peers_path.read_text()), dict)


def test_fichier_peers_corrompu_ou_absent(state):
    assert state.peers() == {}
    state.ensure_dir()
    state.peers_path.write_text("{pas du json")
    assert state.peers() == {}


def test_revoke_par_prefixe(state):
    state.allow(A)
    state.allow(B)
    assert state.revoke("aaaa") == A
    assert set(state.peers()) == {B}


def test_prefixe_ambigu_inconnu_et_vide(state):
    state.allow(A)
    state.allow("a" + "b" * 63)
    with pytest.raises(ValueError, match="ambigu"):
        state.revoke("a")
    with pytest.raises(KeyError):
        state.revoke("ff")
    with pytest.raises(ValueError):
        state.revoke("  ")
    assert len(state.peers()) == 2


def test_endpoint_id(state):
    assert state.read_endpoint_id() is None
    state.write_endpoint_id(A)
    assert state.read_endpoint_id() == A
    assert mode(state.endpoint_id_path) == 0o600


def test_bridge_info_vivant_et_perime(state):
    assert state.bridge_info() is None
    state.write_bridge_info(1234)
    assert state.bridge_info() == {"pid": os.getpid(), "api_port": 1234, "mgmt_port": 9122, "mgmt_script": ""}
    state.write_atomic(state.bridge_path, json.dumps({"pid": 2**22 + 12345, "api_port": 1}).encode())
    assert state.bridge_info() is None
    state.clear_bridge_info()
    assert not state.bridge_path.exists()


def test_port_api(monkeypatch):
    monkeypatch.delenv("API_SERVER_PORT", raising=False)
    assert resolve_api_port({}) == 8642
    assert resolve_api_port(None) == 8642
    monkeypatch.setenv("API_SERVER_PORT", "9000")
    assert resolve_api_port({}) == 9000
    assert resolve_api_port({"api_port": "9100"}) == 9100
    assert resolve_api_port({"api_port": "nimporte"}) == 9000
    monkeypatch.setenv("API_SERVER_PORT", "99999")
    assert resolve_api_port({}) == 8642


def test_short():
    assert short(A) == "a" * 10
