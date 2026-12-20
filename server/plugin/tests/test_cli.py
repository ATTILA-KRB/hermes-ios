"""Tests du CLI (sans iroh ni réseau externe)."""
import argparse

import pytest

from pocket_link_pkg import cli

A = "a" * 64
B = "b" * 64


def parse(*argv):
    parser = argparse.ArgumentParser()
    cli.setup_parser(parser)
    return parser.parse_args(list(argv))


def run(state, *argv):
    return cli.run(parse(*argv), state)


def test_id_avant_demarrage(state, capsys):
    assert run(state, "id") == 1
    assert "jamais démarré" in capsys.readouterr().out


def test_id(state, capsys):
    state.write_endpoint_id(A)
    assert run(state, "id") == 0
    assert capsys.readouterr().out.strip() == A


def test_allow_list_revoke(state, capsys):
    assert run(state, "allow", A, "--name", "iPhone") == 0
    assert run(state, "allow", B) == 0
    capsys.readouterr()
    assert run(state, "list") == 0
    out = capsys.readouterr().out
    assert A in out and "iPhone" in out and B in out
    assert run(state, "revoke", "aaa") == 0
    assert set(state.peers()) == {B}
    assert run(state, "revoke", "aaa") == 1


def test_allow_id_invalide(state, capsys):
    assert run(state, "allow", "trop-court") == 2
    assert state.peers() == {}
    assert "64 caractères" in capsys.readouterr().out


def test_revoke_prefixe_ambigu(state, capsys):
    state.allow("a" * 64)
    state.allow("a" + "b" * 63)
    assert run(state, "revoke", "a") == 1
    assert "ambigu" in capsys.readouterr().out
    assert len(state.peers()) == 2


def test_status_arrete_et_demarre(state, capsys, monkeypatch):
    monkeypatch.setattr(cli, "api_reachable", lambda port: port == 4242)
    assert run(state, "status") == 0
    out = capsys.readouterr().out
    assert "Pont : arrêté" in out and "injoignable" in out and "Appareils autorisés : 0" in out
    state.write_bridge_info(4242)
    state.allow(A)
    run(state, "status")
    out = capsys.readouterr().out
    assert "Pont : démarré" in out and "127.0.0.1:4242) : joignable" in out and "Appareils autorisés : 1" in out


def test_sans_action_affiche_l_aide(state, capsys):
    assert run(state) == 0
    assert "usage" in capsys.readouterr().out
