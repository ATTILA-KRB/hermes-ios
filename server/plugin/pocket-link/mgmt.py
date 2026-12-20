"""Jeton de gestion : émission à l'appairage et révocation, via le script de mobile-gw.

Le script est lancé dans un sous-processus ; le jeton n'apparaît ni dans les journaux ni dans les erreurs.
Tout échec (script absent, délai, sortie invalide) donne ``None`` : l'appairage réussit quand même.
"""
from __future__ import annotations

import asyncio
import logging
import re
import subprocess
from pathlib import Path

logger = logging.getLogger("pocket_link.mgmt")

DEFAULT_PYTHON = "/usr/bin/python3"
ISSUE_TIMEOUT = 10.0
TOKEN_RE = re.compile(r"^hmc_[A-Za-z0-9_-]{8,}$")


def default_script() -> Path:
    return Path.home() / ".hermes" / "mobile-gw" / "bin" / "hermes_mobile_gw.py"


def token_id(token: str) -> str:
    """Identifiant du jeton : les 8 caractères après ``hmc_``."""
    return token[4:12]


class MgmtTokens:
    def __init__(self, script: str | Path | None = None, python: str = DEFAULT_PYTHON,
                 timeout: float = ISSUE_TIMEOUT):
        self.script = Path(script) if script else default_script()
        self.python = python
        self.timeout = timeout

    def available(self) -> bool:
        return self.script.is_file()

    async def issue(self, label: str, peer_id: str) -> str | None:
        if not self.available():
            return None
        proc = None
        try:
            proc = await asyncio.create_subprocess_exec(
                self.python, str(self.script), "token", "issue", f"--label={label}",
                f"--device=iroh-{peer_id[:10]}", "--rotate", "--stdout",
                stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL)
            out, _ = await asyncio.wait_for(proc.communicate(), self.timeout)
        except Exception as exc:
            logger.warning("émission du jeton de gestion impossible : %s", type(exc).__name__)
            if proc is not None and proc.returncode is None:
                try:
                    proc.kill()
                except ProcessLookupError:
                    pass
            return None
        token = out.decode(errors="replace").strip()
        if proc.returncode != 0 or not TOKEN_RE.match(token):
            logger.warning("émission du jeton de gestion refusée par le script")
            return None
        return token

    def revoke(self, tid: str) -> bool:
        """Au mieux : renvoie False sans lever en cas d'échec."""
        if not tid or not self.available():
            return False
        try:
            done = subprocess.run([self.python, str(self.script), "token", "revoke", tid],
                                  stdin=subprocess.DEVNULL, capture_output=True, timeout=self.timeout)
        except Exception:
            return False
        return done.returncode == 0
