# ADR-0002 — Transport iroh : pont dans la gateway, appairage par code, gestion par le même pont

Statut : accepté. Pas d'audit de sécurité externe à ce jour.
Complète ADR-0001 sans le remplacer : le proxy de gestion, sa liste blanche et le cloisonnement des profils confidentiels sont inchangés.

## Contexte
L'app ne joignait le Mac que par Tailscale (`tailscale serve`). Objectif : piloter Hermes hors du réseau local sans imposer
Tailscale, avec une installation en une commande côté Mac et un scan côté iPhone. Le protocole de chat (HTTP + SSE vers
l'API locale) ne devait pas changer.

## Décision
1. **Transport** : iroh (QUIC pair-à-pair par clé publique, perçage de NAT, repli sur relais chiffré de bout en bout).
   L'app passe par un `URLProtocol` posé sur son unique `URLSession` ; adresse `hermes-iroh://<identifiant du Mac>`.
2. **Pont** : plugin Hermes `pocket-link` (`kind: platform`), démarré et arrêté par la gateway. Il ne parle qu'à 127.0.0.1.
   Trois ALPN : `hermes-api/1` (API locale), `hermes-mgmt/1` (proxy de gestion), `hermes-pair/1` (appairage).
3. **Contrôle d'accès** : liste d'identifiants d'appareils (`peers.json`). Un inconnu est déconnecté avant tout flux, sauf
   sur `hermes-pair/1` qui ne répond qu'au bon code.
4. **Appairage** : code de 128 bits à usage unique (5 min, 5 essais), affiché en QR par `hermes pocket-link pair`. L'appareil
   reçoit la clé API et, si le proxy de gestion est installé, un jeton `hmc_` en lecture seule propre à l'appareil.
5. **Gestion** : le pont insère `X-Hermes-Peer` ; mobile-gw a une écoute locale dédiée (`iroh_listen_port`) qui l'exige et
   n'accepte qu'une requête par connexion. Cet en-tête sert aux limites et à l'audit ; seul le jeton `hmc_` authentifie.
6. Tailscale reste possible (adresse HTTPS, écoute 9121) ; `tailscale_enabled: false` permet de s'en passer côté gestion.

## Modèle de menace
| Menace | Réponse | Reste à charge |
|---|---|---|
| Inconnu sur Internet qui connaît l'identifiant du Mac | refus avant tout flux (identité prouvée par QUIC/TLS) ; 8 connexions et 2 appairages simultanés au plus | déni de service par saturation de ces limites |
| Relais iroh (tiers) | ne voit que du QUIC chiffré, les identifiants des pairs et les volumes | métadonnées ; disponibilité du relais public, sans garantie |
| QR vu ou photographié pendant sa validité | usage unique, 5 min, remplacé par un nouveau `pair` | qui scanne en premier obtient la clé API : ne pas afficher le QR en public |
| iPhone volé ou compromis | `hermes pocket-link revoke` coupe iroh et révoque le jeton de gestion | la clé API reste valable par un autre chemin (Tailscale) : la changer |
| Processus local sur le Mac | fichiers d'état en 0600, dossier 0700 | il peut joindre 127.0.0.1 directement : hors périmètre, comme avant |
| Appareil appairé malveillant sur la gestion | une requête par connexion côté proxy, liste blanche, lecture seule, cloisonnement ADR-0001 | il a de toute façon la clé API, plus puissante que la gestion |
| Plugin lui-même | tourne dans le processus de la gateway avec ses droits ; `hermes plugins validate` ; dépendances `iroh`, `qrcode` | chaîne d'approvisionnement de ces deux paquets |

## Relecture de sécurité interne
- Corrigé : seconde requête sur une connexion de gestion (elle aurait porté un `X-Hermes-Peer` choisi par le client) → une
  requête par connexion sur l'écoute iroh, avec test.
- Corrigé : nom d'appareil passé au script de jetons sous la forme `--label=<nom>` (un nom commençant par « - » n'est plus lu
  comme une option).
- Vérifié par essai : clé, code et jeton absents des journaux et de l'audit ; `X-Hermes-Peer` non relayé à l'amont ;
  révocation effective sur une connexion ouverte.

## Conséquences
- L'app embarque IrohLib (Release : 11 Mo → 26 Mo) ; première dépendance externe.
- Mise à jour du plugin : `hermes plugins install … --force --yes-deps --enable` remplace les fichiers, mais le pont déjà
  chargé garde l'ancien code **jusqu'au redémarrage de la gateway** .
- Pas encore de relais auto-hébergé : le plugin et l'app utilisent le relais public d'iroh. À ajouter si la 4G est trop lente
  ou si le relais public devient payant ou indisponible.
- Le nom « pocket-link » est provisoire.
