"""Plugin Hermes « pocket-link » : pont iroh entre l'app mobile et l'API locale de la gateway."""
from __future__ import annotations

import logging

logger = logging.getLogger("pocket_link")

CHECK_MESSAGE = (
    "pocket-link : le paquet Python « iroh » est introuvable ; "
    "`hermes plugins enable pocket-link` l'installe avec les dépendances déclarées."
)


def check_iroh() -> bool:
    try:
        import iroh  # noqa: F401
    except Exception:
        logger.warning(CHECK_MESSAGE)
        return False
    return True


def _enablement() -> dict:
    # Dictionnaire non vide : active la plateforme sans aucune ligne `gateway.platforms`.
    return {"managed": True}


def register(ctx) -> None:
    from .adapter import adapter_factory
    from .cli import handler, setup_parser

    ctx.register_platform(
        name="pocket_link",
        label="Pocket Link",
        adapter_factory=adapter_factory,
        check_fn=check_iroh,
        validate_config=lambda config: True,
        required_env=[],
        install_hint=CHECK_MESSAGE,
        env_enablement_fn=_enablement,
    )
    ctx.register_cli_command("pocket-link", "Pont iroh pour l'app mobile", setup_parser, handler)
