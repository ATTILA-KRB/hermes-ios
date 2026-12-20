"""État persistant du plugin : clé iroh, liste des appareils, identifiant du Mac.

Tout vit dans ``<HERMES_HOME>/plugin-data/pocket-link/`` (dossier 0700, fichiers 0600).
Ce module n'importe ni iroh ni la gateway : il est testable seul.
"""
from __future__ import annotations

import json
import os
import re
import tempfile
from datetime import datetime, timezone
from pathlib import Path

PEER_ID_RE = re.compile(r"^[0-9a-f]{64}$")
DEFAULT_API_PORT = 8642
DEFAULT_MGMT_PORT = 9122


def hermes_home() -> Path:
    try:
        from hermes_constants import get_hermes_home
        return Path(get_hermes_home())
    except Exception:
        return Path(os.environ.get("HERMES_HOME") or Path.home() / ".hermes")


def short(peer_id: str) -> str:
    """Identifiant tronqué pour les journaux et les messages."""
    return peer_id[:10]


def valid_peer_id(peer_id: str) -> bool:
    return bool(PEER_ID_RE.match(peer_id))


def resolve_api_port(extra: dict | None = None) -> int:
    """Port de l'API server : ``extra.api_port``, sinon ``API_SERVER_PORT``, sinon 8642."""
    for raw in ((extra or {}).get("api_port"), os.environ.get("API_SERVER_PORT")):
        try:
            port = int(raw)
        except (TypeError, ValueError):
            continue
        if 0 < port < 65536:
            return port
    return DEFAULT_API_PORT


def resolve_mgmt_port(extra: dict | None = None) -> int:
    """Port de gestion (mobile-gw) : ``extra.mgmt_port``, sinon ``POCKET_LINK_MGMT_PORT``, sinon 9122."""
    for raw in ((extra or {}).get("mgmt_port"), os.environ.get("POCKET_LINK_MGMT_PORT")):
        try:
            port = int(raw)
        except (TypeError, ValueError):
            continue
        if 0 < port < 65536:
            return port
    return DEFAULT_MGMT_PORT


class PocketState:
    def __init__(self, directory: Path | None = None):
        self.dir = Path(directory) if directory else hermes_home() / "plugin-data" / "pocket-link"

    def ensure_dir(self) -> Path:
        self.dir.mkdir(parents=True, exist_ok=True)
        os.chmod(self.dir, 0o700)
        return self.dir

    @property
    def key_path(self) -> Path:
        return self.dir / "iroh.key"

    @property
    def peers_path(self) -> Path:
        return self.dir / "peers.json"

    @property
    def endpoint_id_path(self) -> Path:
        return self.dir / "endpoint-id"

    @property
    def bridge_path(self) -> Path:
        return self.dir / "bridge.json"

    @property
    def pairing_path(self) -> Path:
        return self.dir / "pairing.json"

    def write_atomic(self, path: Path, data: bytes) -> None:
        """Écrit ``data`` en 0600 par fichier temporaire + renommage."""
        self.ensure_dir()
        fd, tmp = tempfile.mkstemp(dir=self.dir, prefix=path.name + ".")
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            os.chmod(tmp, 0o600)
            os.replace(tmp, path)
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise

    def secret_key(self) -> bytes:
        """Clé secrète de 32 octets, créée une seule fois (création exclusive, donc sans course)."""
        self.ensure_dir()
        if not self.key_path.exists():
            fd, tmp = tempfile.mkstemp(dir=self.dir, prefix="iroh.key.")
            try:
                with os.fdopen(fd, "wb") as f:
                    f.write(os.urandom(32))
                os.chmod(tmp, 0o600)
                try:
                    os.link(tmp, self.key_path)   # échoue si la clé existe déjà
                except FileExistsError:
                    pass
            finally:
                os.unlink(tmp)
        key = self.key_path.read_bytes()
        if len(key) != 32:
            raise ValueError("iroh.key invalide : 32 octets attendus")
        return key

    def write_endpoint_id(self, endpoint_id: str) -> None:
        self.write_atomic(self.endpoint_id_path, endpoint_id.encode())

    def read_endpoint_id(self) -> str | None:
        try:
            return self.endpoint_id_path.read_text().strip() or None
        except OSError:
            return None

    # --- appareils ---

    def peers(self) -> dict[str, dict]:
        """{id: {"name", "added"}}. Tolère l'ancien format (liste d'identifiants)."""
        try:
            raw = json.loads(self.peers_path.read_text())
        except (OSError, ValueError):
            return {}
        if isinstance(raw, list):
            return {str(i): {"name": "", "added": ""} for i in raw}
        if isinstance(raw, dict):
            return {str(i): (v if isinstance(v, dict) else {"name": "", "added": ""})
                    for i, v in raw.items()}
        return {}

    def _save_peers(self, peers: dict[str, dict]) -> None:
        self.write_atomic(self.peers_path, (json.dumps(peers, indent=2, sort_keys=True) + "\n").encode())

    def allow(self, peer_id: str, name: str = "", mgmt_token_id: str = "") -> bool:
        """Autorise un appareil ; renvoie False s'il l'était déjà (le nom est alors mis à jour)."""
        if not valid_peer_id(peer_id):
            raise ValueError("identifiant invalide : 64 caractères hexadécimaux attendus")
        peers = self.peers()
        new = peer_id not in peers
        entry = peers.get(peer_id, {})
        peers[peer_id] = {
            "name": name or entry.get("name", ""),
            "added": entry.get("added") or datetime.now(timezone.utc).isoformat(timespec="seconds"),
        }
        token_id = mgmt_token_id or entry.get("mgmt_token_id", "")
        if token_id:
            peers[peer_id]["mgmt_token_id"] = token_id
        self._save_peers(peers)
        return new

    def resolve(self, prefix: str) -> str:
        """Identifiant complet depuis un préfixe non ambigu."""
        prefix = prefix.strip().lower()
        if not prefix:
            raise ValueError("identifiant vide")
        found = [i for i in self.peers() if i.startswith(prefix)]
        if not found:
            raise KeyError(f"aucun appareil ne correspond à « {prefix} »")
        if len(found) > 1:
            raise ValueError(f"préfixe ambigu « {prefix} » : {len(found)} appareils correspondent")
        return found[0]

    def revoke(self, prefix: str) -> str:
        return self.revoke_entry(prefix)[0]

    def revoke_entry(self, prefix: str) -> tuple[str, dict]:
        """Retire l'appareil et renvoie (identifiant, entrée supprimée)."""
        peer_id = self.resolve(prefix)
        peers = self.peers()
        entry = peers.pop(peer_id)
        self._save_peers(peers)
        return peer_id, entry

    # --- code d'appairage (un seul en attente) ---

    def read_pairing(self) -> dict | None:
        try:
            raw = json.loads(self.pairing_path.read_text())
        except (OSError, ValueError):
            return None
        return raw if isinstance(raw, dict) else None

    def write_pairing(self, pairing: dict) -> None:
        self.write_atomic(self.pairing_path, json.dumps(pairing).encode())

    def clear_pairing(self) -> None:
        try:
            self.pairing_path.unlink()
        except OSError:
            pass

    # --- état du pont (lu par `status` depuis un autre processus) ---

    def write_bridge_info(self, port: int, mgmt_port: int = DEFAULT_MGMT_PORT, mgmt_script: str = "") -> None:
        info = {"pid": os.getpid(), "api_port": port, "mgmt_port": mgmt_port, "mgmt_script": mgmt_script}
        self.write_atomic(self.bridge_path, json.dumps(info).encode())

    def clear_bridge_info(self) -> None:
        try:
            self.bridge_path.unlink()
        except OSError:
            pass

    def bridge_info(self) -> dict | None:
        """Infos du pont si le processus qui les a écrites est encore vivant."""
        try:
            info = json.loads(self.bridge_path.read_text())
            os.kill(int(info["pid"]), 0)
        except PermissionError:
            return info
        except (OSError, ValueError, KeyError, TypeError):
            return None
        return info
