"""Appairage par code (ALPN ``hermes-pair/1``) : vérification, tentatives, expiration, usage unique.

Jamais de code, de clé API ni de jeton dans les journaux ou les messages d'erreur.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import logging
import re
import secrets
import time
from typing import Callable

from .mgmt import MgmtTokens, token_id
from .state import PocketState, short

logger = logging.getLogger("pocket_link.pairing")

PROTOCOL_VERSION = 1
MAX_REQUEST_BYTES = 1024
READ_TIMEOUT = 10.0               # secondes pour recevoir la requête complète
MAX_ATTEMPTS = 5
MAX_CONCURRENT = 2
DEFAULT_MINUTES = 5
MAX_NAME_LENGTH = 64
CODE_RE = re.compile(r"^[0-9a-f]{32}$")

ERR_INVALID_CODE = "code_invalide"
ERR_EXPIRED = "code_expire"
ERR_NO_CODE = "aucun_code"
ERR_API_UNAVAILABLE = "api_indisponible"
ERR_BAD_REQUEST = "requete_invalide"


def hash_code(code: str) -> str:
    return hashlib.sha256(code.encode()).hexdigest()


def create_pairing(state: PocketState, name: str, minutes: float = DEFAULT_MINUTES,
                   now: float | None = None) -> str:
    """Crée un code de 128 bits (le précédent est remplacé) et renvoie le code en clair."""
    code = secrets.token_hex(16)
    state.write_pairing({
        "hash": hash_code(code),
        "expires": (time.time() if now is None else now) + minutes * 60,
        "name": name,
        "attempts": 0,
    })
    return code


def pair_link(endpoint_id: str, code: str) -> str:
    return f"hermes://pair?v={PROTOCOL_VERSION}&mac={endpoint_id}&code={code}"


def _fail(error: str) -> dict:
    return {"ok": False, "error": error}


def parse_request(raw: bytes) -> tuple[str, str] | None:
    """(code, nom de l'appareil) d'une requête valide, sinon None."""
    if not raw or len(raw) > MAX_REQUEST_BYTES:
        return None
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        return None
    if not isinstance(data, dict) or data.get("v") != PROTOCOL_VERSION or isinstance(data.get("v"), bool):
        return None
    code, name = data.get("code"), data.get("name")
    if not isinstance(code, str) or not CODE_RE.match(code):
        return None
    if not isinstance(name, str) or len(name) > MAX_NAME_LENGTH or not name.isprintable():
        return None
    return code, name.strip()


class PairingService:
    def __init__(self, state: PocketState, api_key: Callable[[], str], mgmt: MgmtTokens | None = None,
                 clock: Callable[[], float] = time.time):
        self.state = state
        self.api_key = api_key
        self.mgmt = mgmt
        self.clock = clock

    async def handle(self, raw: bytes, peer_id: str) -> dict:
        """Traite une requête d'appairage ; la partie qui vérifie et consomme le code n'attend rien."""
        request = parse_request(raw)
        if request is None:
            return _fail(ERR_BAD_REQUEST)
        code, device_name = request
        verdict = self._verify_and_consume(code)
        if isinstance(verdict, str):
            logger.info("appairage refusé pour %s : %s", short(peer_id), verdict)
            return _fail(verdict)
        key, mac_name = verdict
        label = device_name or f"appareil {short(peer_id)}"
        token = await self.mgmt.issue(label, peer_id) if self.mgmt else None
        self.state.allow(peer_id, label, token_id(token) if token else "")
        logger.info("appareil appairé : %s (jeton de gestion : %s)", short(peer_id), "oui" if token else "non")
        return {"ok": True, "v": PROTOCOL_VERSION, "api_key": key, "mgmt_token": token, "mac_name": mac_name}

    def _verify_and_consume(self, code: str) -> str | tuple[str, str]:
        pairing = self.state.read_pairing()
        if not pairing:
            return ERR_NO_CODE
        try:
            expected, expires = str(pairing["hash"]), float(pairing["expires"])
            attempts = int(pairing.get("attempts", 0))
        except (KeyError, TypeError, ValueError):
            self.state.clear_pairing()
            return ERR_NO_CODE
        if self.clock() >= expires:
            self.state.clear_pairing()
            return ERR_EXPIRED
        if not hmac.compare_digest(hash_code(code), expected):
            attempts += 1
            if attempts >= MAX_ATTEMPTS:
                self.state.clear_pairing()
            else:
                self.state.write_pairing({**pairing, "attempts": attempts})
            return ERR_INVALID_CODE
        key = self.api_key()
        if not key:
            return ERR_API_UNAVAILABLE            # le code n'est pas consommé
        self.state.clear_pairing()                # consommé avant toute réponse
        return key, str(pairing.get("name") or "")
