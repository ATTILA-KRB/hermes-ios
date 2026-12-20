"""Adaptateur de plateforme : la gateway démarre et arrête le pont."""
from __future__ import annotations

import logging
import os

from .bridge import Bridge
from .mgmt import MgmtTokens
from .pairing import PairingService
from .state import PocketState, resolve_api_port, resolve_mgmt_port

logger = logging.getLogger("pocket_link.adapter")


def resolve_api_key() -> str:
    """Clé de l'API server, résolue comme lui (profil par défaut) ; jamais journalisée."""
    try:
        from gateway.platforms._shared import get_scoped_secret
        return str(get_scoped_secret("API_SERVER_KEY", "") or "")
    except Exception:
        return os.environ.get("API_SERVER_KEY", "")


def build_bridge(extra: dict, state: PocketState | None = None) -> Bridge:
    state = state or PocketState()
    mgmt = MgmtTokens(extra.get("mgmt_script"))
    return Bridge(state, resolve_api_port(extra), mgmt_port=resolve_mgmt_port(extra),
                  mgmt_script=str(mgmt.script), pairing=PairingService(state, resolve_api_key, mgmt))


def make_adapter_class():
    """Construit la classe à l'appel : gateway.* n'est importable que dans la gateway."""
    from gateway.config import Platform
    from gateway.platforms.base import BasePlatformAdapter, SendResult

    class PocketLinkAdapter(BasePlatformAdapter):
        def __init__(self, config):
            super().__init__(config, Platform("pocket_link"))
            self.bridge = build_bridge(config.extra or {})

        async def connect(self, *, is_reconnect: bool = False) -> bool:
            try:
                await self.bridge.start()
            except Exception as exc:
                logger.error("démarrage du pont impossible : %s", type(exc).__name__)
                await self.bridge.stop()
                return False
            self._mark_connected()
            return True

        async def disconnect(self) -> None:
            await self.bridge.stop()
            self._mark_disconnected()

        async def send(self, chat_id, content, reply_to=None, metadata=None):
            return SendResult(success=False, error="pocket-link ne transporte pas de messages")

        async def get_chat_info(self, chat_id):
            return {"name": chat_id, "type": "dm"}

    return PocketLinkAdapter


def adapter_factory(config):
    return make_adapter_class()(config)
