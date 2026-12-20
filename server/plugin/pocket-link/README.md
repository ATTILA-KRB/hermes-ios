# pocket-link

Plugin Hermes (`kind: platform`) qui relie l'app mobile HermesClient à l'API locale de la gateway par
[iroh](https://www.iroh.computer) (QUIC pair-à-pair, perçage de NAT, relais chiffré). Aucun port n'est ouvert
sur le réseau : le Mac et le téléphone sortent tous deux vers le relais.

## Parcours en 3 étapes

1. **Installer** : `hermes plugins install <dépôt> --enable` (accepte les dépendances Python `iroh` et `qrcode`), puis
   redémarrer la gateway. Prérequis : l'API server de Hermes activé (`API_SERVER_ENABLED`, `API_SERVER_KEY`). Le plugin
   démarre sans aucune ligne `gateway.platforms`. Port de l'API : `extra.api_port`, sinon `API_SERVER_PORT`, sinon 8642.
2. **Appairer** : `hermes pocket-link pair [--name N] [--minutes 5]` affiche un QR (demi-blocs Unicode, 45 colonnes) et le
   lien `hermes://pair?v=1&mac=<id du Mac>&code=<128 bits>`, puis attend jusqu'à l'expiration et affiche
   « Appareil appairé : <nom> » ou « Code expiré ». Refusé si le pont n'est pas démarré.
3. **Scanner** le QR avec l'app HermesClient : elle reçoit la clé API et, si mobile-gw est installé, un jeton de gestion.

**Mise à jour** : `hermes plugins install <dépôt> --force --yes-deps --enable`, puis **redémarrer la gateway** : le pont déjà
chargé garde l'ancien code tant qu'elle tourne (la commande `hermes pocket-link`, elle, est à jour tout de suite).

`hermes pocket-link id` donne l'identifiant du Mac (adresse app : `hermes-iroh://<id>`) ; `allow <id>` reste possible
pour autoriser un appareil à la main.

## Commandes

| Commande | Effet |
|---|---|
| `hermes pocket-link id` | affiche l'identifiant du Mac (adresse app : `hermes-iroh://<id>`) |
| `hermes pocket-link allow <id> [--name N]` | autorise un appareil (id de 64 caractères hexadécimaux) |
| `hermes pocket-link list` | liste les appareils autorisés |
| `hermes pocket-link revoke <id\|préfixe>` | retire l'appareil, coupe sa connexion (en moins de 2 s) et révoque son jeton de gestion (au mieux) |
| `hermes pocket-link pair [--name N] [--minutes 5]` | crée un code d'appairage à usage unique, affiche le QR et attend |
| `hermes pocket-link status` | pont, API locale, clé API présente/absente, port de gestion joignable/injoignable, code en attente, appareils |

`allow` et `revoke` sont pris en compte sans redémarrage : la gateway relit la liste à chaque connexion et à chaque flux.

## Fichiers d'état

Dans `<HERMES_HOME>/plugin-data/pocket-link/` (dossier 0700, fichiers 0600, écritures atomiques) :
`iroh.key` (clé secrète de 32 octets, donne l'identifiant stable du Mac), `peers.json`
(`{id: {"name", "added", "mgmt_token_id"?}}`), `endpoint-id`, `bridge.json` (PID, ports, script de gestion ; lu par `status`),
`pairing.json` (code en attente : `{"hash", "expires", "name", "attempts"}`, le code en clair n'y figure jamais).

## Protocole

ALPN `hermes-api/1` : un flux bidirectionnel QUIC = une requête HTTP/1.1 brute relayée octet pour octet vers
`127.0.0.1:<port API>` ; le client envoie `Connection: close` puis termine son côté d'écriture ; la fin du flux marque
la fin de la réponse. Aucun octet de préfixe, aucun en-tête ajouté. Appareil inconnu : connexion fermée (403,
`non appaire`) avant tout flux. 
ALPN `hermes-mgmt/1` : même relais, réservé aux appareils autorisés (même refus 403 `non appaire`), vers
`127.0.0.1:<port de gestion>` (`extra.mgmt_port`, sinon `POCKET_LINK_MGMT_PORT`, sinon 9122). Le pont insère
exactement une ligne `X-Hermes-Peer: <64 hexa du pair>` juste après la ligne de requête (ligne > 8 Kio : flux refusé) ;
port fermé : flux fermé, pont intact.

ALPN `hermes-pair/1` : ouvert à tout pair. Le client envoie `{"v":1,"code":"<32 hexa>","name":"<≤ 64 car.>"}` puis termine
son écriture (1024 octets et 10 s au plus) ; réponse `{"ok":true,"v":1,"api_key","mgmt_token","mac_name"}` ou
`{"ok":false,"error":E}` avec E ∈ `code_invalide`, `code_expire`, `aucun_code`, `api_indisponible`, `requete_invalide`.
Le code est supprimé avant la réponse ; 5 codes faux le suppriment ; `api_indisponible` (clé API introuvable) ne le consomme
pas ; 2 appairages simultanés au plus. La clé API est lue dans le processus de la gateway comme le fait l'API server
(`API_SERVER_KEY`, profil par défaut).

Jeton de gestion : si le script mobile-gw existe (`~/.hermes/mobile-gw/bin/hermes_mobile_gw.py`, ou `extra.mgmt_script`),
le pont lance `/usr/bin/python3 <script> token issue --label <nom> --device iroh-<10 hexa> --rotate --stdout` (10 s au
plus). Échec ou script absent : `mgmt_token` vaut `null` et l'appairage réussit. `revoke` lance `token revoke <id8>`.

Limites (constantes de `bridge.py`) : 32 flux simultanés par connexion, 8 connexions simultanées, 5 s pour joindre
l'API locale, 15 min d'inactivité sans octet dans aucun sens. Un dépassement refuse ou ferme le flux, jamais le pont.
API locale éteinte : le flux est terminé sans réponse et le pont continue de servir.

## Modèle de sécurité

1. Seuls les appareils dont l'identifiant (clé publique iroh) figure dans `peers.json` peuvent ouvrir un flux
   `hermes-api/1` ou `hermes-mgmt/1`.
2. L'identité d'un appareil est prouvée par QUIC/TLS : connaître l'identifiant du Mac ne donne aucun accès.
3. Les autres appareils sont déconnectés avant tout flux ; rien n'atteint l'API ni la gestion. Seul `hermes-pair/1`
   accepte un inconnu, et il ne répond qu'à qui présente le bon code.
4. Appairage : le code (128 bits aléatoires, vu seulement dans le QR et le lien du terminal) est la seule preuve. Il vaut
   5 minutes par défaut (`--minutes`, 60 au plus), sert une seule fois (supprimé avant la réponse), s'éteint après 5 essais
   faux, et un nouveau `pair` remplace l'ancien. Seul son hachage SHA-256 est stocké (`pairing.json`, 0600), comparé en
   temps constant. Qui voit le QR pendant sa validité peut appairer un appareil : ne l'affichez pas en public.
5. L'appareil appairé reçoit : la clé API Hermes (à garder dans le Trousseau) et, si mobile-gw est installé, un jeton de
   gestion `hmc_…` propre à l'appareil (un nouvel appairage du même appareil remplace l'ancien jeton). La clé API
   donne accès à toute l'API : `revoke` coupe l'accès par iroh, mais pour invalider la clé elle-même il faut la changer
   dans `API_SERVER_KEY`.
6. Le relais iroh ne voit que du trafic QUIC chiffré de bout en bout, avec les identifiants des deux pairs et les volumes.
7. Le pont ne parle qu'à `127.0.0.1` (API et gestion) ; il n'ouvre aucun port d'écoute sur le réseau.
8. Les journaux ne contiennent ni requêtes, ni en-têtes, ni code, ni clé, ni jeton ; les identifiants sont tronqués à 10 caractères.
9. `revoke` ferme aussi la connexion ouverte ; la gateway le détecte seule.
10. Qui lit `iroh.key` peut se faire passer pour le Mac : le fichier est en 0600, ne le copiez pas.
11. Le pont ne retire pas un éventuel `X-Hermes-Peer` envoyé par l'appareil : mobile-gw exige exactement un en-tête et
    répond 403 sinon.

## Tests

```sh
python3.11 -m venv .venv && .venv/bin/pip install iroh pytest pytest-asyncio qrcode   # depuis server/plugin/
.venv/bin/pytest -m "not integration"   # état et CLI : hors réseau
.venv/bin/pytest -m integration         # vrais endpoints iroh : dépend du réseau (relais n0)
hermes plugins validate pocket-link
```

Les tests `integration` démarrent de vrais endpoints iroh contre un faux serveur HTTP local ; ils exigent un accès au
relais n0 et prennent environ 45 s.
