"""Commandes ``hermes pocket-link …``. Le CLI tourne hors de la gateway : il ne touche qu'aux fichiers d'état."""
from __future__ import annotations

import socket
import sys
import time

from .mgmt import MgmtTokens
from .pairing import DEFAULT_MINUTES, create_pairing, pair_link
from .state import DEFAULT_MGMT_PORT, PocketState, resolve_api_port, short, valid_peer_id

MAX_MINUTES = 60
TOKEN_GRACE = 15.0          # secondes d'attente de l'entrée du pair après consommation du code
POLL_INTERVAL = 0.5


def setup_parser(parser) -> None:
    sub = parser.add_subparsers(dest="action")
    sub.add_parser("id", help="Affiche l'identifiant du Mac")
    allow = sub.add_parser("allow", help="Autorise un appareil")
    allow.add_argument("peer", help="identifiant de l'appareil (64 caractères hexadécimaux)")
    allow.add_argument("--name", default="", help="nom de l'appareil")
    sub.add_parser("list", help="Liste les appareils autorisés")
    revoke = sub.add_parser("revoke", help="Révoque un appareil (et coupe sa connexion)")
    revoke.add_argument("peer", help="identifiant complet ou préfixe non ambigu")
    sub.add_parser("status", help="État du pont")
    pair = sub.add_parser("pair", help="Appaire un nouvel appareil (QR dans le terminal)")
    pair.add_argument("--name", default="", help="nom du Mac affiché sur l'appareil (défaut : nom de la machine)")
    pair.add_argument("--minutes", type=float, default=DEFAULT_MINUTES,
                      help=f"durée de validité du code (défaut {DEFAULT_MINUTES})")
    parser.set_defaults(_pocket_parser=parser)


def api_reachable(port: int, timeout: float = 1.0) -> bool:
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=timeout):
            return True
    except OSError:
        return False


def qr_lines(link: str, color: bool = False) -> list[str] | None:
    """QR en demi-blocs Unicode (deux rangées de modules par ligne), ou None si ``qrcode`` manque."""
    try:
        import qrcode
    except Exception:
        return None
    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_L, border=2)
    qr.add_data(link)
    qr.make(fit=True)
    matrix = qr.get_matrix()                       # True = module sombre, quiet zone comprise
    if len(matrix) % 2:
        matrix.append([False] * len(matrix[0]))
    glyph = {(True, True): "█", (True, False): "▀", (False, True): "▄", (False, False): " "}
    lines = []
    for top, bottom in zip(matrix[::2], matrix[1::2]):
        line = "".join(glyph[(t, b)] for t, b in zip(top, bottom))
        lines.append(f"\x1b[30;47m{line}\x1b[0m" if color else line)
    return lines


def mgmt_tokens(state: PocketState) -> MgmtTokens:
    info = state.bridge_info()
    return MgmtTokens((info or {}).get("mgmt_script") or None)


def _resolve_key() -> str:
    from .adapter import resolve_api_key
    return resolve_api_key()


def wait_for_pairing(state: PocketState, before: dict, expires: float, *, clock=time.time, sleep=time.sleep) -> int:
    """Attend la consommation du code : « Appareil appairé : <nom> » ou « Code expiré »."""
    def new_peer():
        for peer_id, info in state.peers().items():
            if peer_id not in before or info != before[peer_id]:
                return info.get("name") or short(peer_id)
        return None

    deadline = None
    while True:
        name = new_peer()
        if name:
            print(f"Appareil appairé : {name}")
            return 0
        if state.read_pairing() is None:
            # code supprimé : consommé (l'entrée du pair arrive après l'émission du jeton) ou annulé
            deadline = deadline or clock() + TOKEN_GRACE
            if clock() >= deadline:
                print("Code expiré." if clock() >= expires else "Code annulé (trop d'essais ou remplacé).")
                return 1
        elif clock() >= expires:
            state.clear_pairing()
            print("Code expiré.")
            return 1
        sleep(POLL_INTERVAL)


def run_pair(args, state: PocketState, api_key=None, clock=time.time, sleep=time.sleep) -> int:
    endpoint_id = state.read_endpoint_id()
    if not state.bridge_info() or not endpoint_id:
        print("Le pont n'est pas démarré : lancez la gateway (hermes gateway run) puis réessayez.")
        return 1
    if not 0 < args.minutes <= MAX_MINUTES:
        print(f"Durée invalide : entre 0 et {MAX_MINUTES} minutes.")
        return 2
    if not (api_key or _resolve_key)():
        print("Attention : clé API (API_SERVER_KEY) introuvable, l'appairage échouera tant qu'elle manque.")
    name = args.name.strip() or socket.gethostname().split(".")[0]
    before = state.peers()
    code = create_pairing(state, name, args.minutes, now=clock())
    link = pair_link(endpoint_id, code)
    lines = qr_lines(link, color=sys.stdout.isatty())
    if lines:
        print("\n".join(lines))
    else:
        print("QR indisponible (paquet « qrcode » absent) : ouvrez ce lien sur l'iPhone.")
    print(f"\n{link}\n")
    print(f"Code valable {args.minutes:g} min, à usage unique. Scannez-le avec l'app HermesClient (Ctrl-C pour annuler).")
    try:
        return wait_for_pairing(state, before, clock() + args.minutes * 60, clock=clock, sleep=sleep)
    except KeyboardInterrupt:
        state.clear_pairing()
        print("\nCode annulé.")
        return 1


def run(args, state: PocketState | None = None, *, api_key=None, mgmt: MgmtTokens | None = None,
        clock=time.time, sleep=time.sleep) -> int:
    state = state or PocketState()
    action = getattr(args, "action", None)

    if action == "id":
        endpoint_id = state.read_endpoint_id()
        if not endpoint_id:
            print("Pont jamais démarré : lancez la gateway (hermes gateway run) puis réessayez.")
            return 1
        print(endpoint_id)
        return 0

    if action == "allow":
        peer = args.peer.strip().lower()
        if not valid_peer_id(peer):
            print("Identifiant invalide : 64 caractères hexadécimaux attendus.")
            return 2
        new = state.allow(peer, args.name)
        print(f"{'Autorisé' if new else 'Déjà autorisé (nom mis à jour)'} : {short(peer)}")
        return 0

    if action == "list":
        peers = state.peers()
        if not peers:
            print("Aucun appareil autorisé.")
            return 0
        for peer, info in sorted(peers.items(), key=lambda kv: kv[1].get("added", "")):
            print(f"{peer}  {info.get('name') or '-'}  {info.get('added') or '-'}")
        return 0

    if action == "revoke":
        try:
            peer, entry = state.revoke_entry(args.peer)
        except (KeyError, ValueError) as exc:
            print(exc.args[0])
            return 1
        print(f"Révoqué : {short(peer)} (la connexion ouverte est coupée par la gateway en quelques secondes)")
        token_id = entry.get("mgmt_token_id")
        if token_id:
            ok = (mgmt or mgmt_tokens(state)).revoke(token_id)
            print("Jeton de gestion révoqué." if ok else "Jeton de gestion non révoqué : à révoquer avec le script mobile-gw.")
        return 0

    if action == "pair":
        return run_pair(args, state, api_key, clock, sleep)

    if action == "status":
        info = state.bridge_info()
        port = info["api_port"] if info else resolve_api_port()
        print(f"Pont : {'démarré' if info else 'arrêté'}")
        print(f"Identifiant du Mac : {state.read_endpoint_id() or 'inconnu'}")
        print(f"API locale (127.0.0.1:{port}) : {'joignable' if api_reachable(port) else 'injoignable'}")
        print(f"API : clé {'présente' if (api_key or _resolve_key)() else 'absente'}")
        mgmt_port = info.get("mgmt_port", DEFAULT_MGMT_PORT) if info else DEFAULT_MGMT_PORT
        print(f"Gestion : port {'joignable' if api_reachable(mgmt_port) else 'injoignable'} (127.0.0.1:{mgmt_port})")
        pending = state.read_pairing()
        waiting = bool(pending) and float(pending.get("expires", 0)) > clock()
        print(f"Code d'appairage en attente : {'oui' if waiting else 'non'}")
        print(f"Appareils autorisés : {len(state.peers())}")
        return 0

    parser = getattr(args, "_pocket_parser", None)
    if parser:
        parser.print_help()
    return 0


def handler(args) -> None:
    code = run(args)
    if code:
        raise SystemExit(code)
