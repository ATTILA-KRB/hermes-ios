# hermes-mobile-gw — proxy gestion HermesClient (ADR-0001 rév. 3)

```
iPhone ──tailnet──▶ tailscale serve --https=8443 ──▶ 127.0.0.1:9121 hermes-mobile-gw ──▶ 127.0.0.1:9120 hermes dashboard
iPhone ──tailnet──▶ tailscale serve --https=443 (/) ──▶ 127.0.0.1:8642 API gateway (INCHANGÉ)
iPhone ──iroh────▶ pont pocket-link (ALPN hermes-mgmt/1) ──▶ 127.0.0.1:9122 hermes-mobile-gw (optionnel) ──▶ 127.0.0.1:9120
iPhone ──iroh────▶ pont pocket-link (ALPN hermes-api/1)  ──▶ 127.0.0.1:8642 API gateway (INCHANGÉ)
```

URL cible (après GO) : **`https://<nom MagicDNS complet du Mac>:8443`**

| Fichier | Rôle |
|---|---|
| `hermes_mobile_gw.py` | proxy + CLI jetons (stdlib, Python ≥ 3.9 : `/usr/bin/python3`) |
| `test_hermes_mobile_gw.py` | tests de contrat (table d'attaque, liste blanche exacte, A1–A12) |
| `install.sh` | installe/maj les 2 LaunchAgents (sans root, sans toucher à Tailscale ; n'active pas l'écoute iroh) |
| `config.example.json` | copiée en `~/.hermes/mobile-gw/config.json` (0600) au 1er install |
| `SCHEMAS.md` | schémas JSON réels relevés à travers le proxy |

## Liste blanche : 10 GET, aucun POST (figée par `test_allowlist_is_exactly_10_get_and_no_post`)

| Méthode | Route | Scope | Query autorisée |
|---|---|---|---|
| GET | `/api/health` | read | — |
| GET | `/api/profiles` | read | — |
| GET | `/api/profiles/active` | read | — |
| GET | `/api/profiles/sessions/sidebar` | read | `recents_profile` (≠ isolé), `recents_limit` 1–200 |
| GET | `/api/skills` | read | — |
| GET | `/api/plugins/kanban/boards` | read | — |
| GET | `/api/plugins/kanban/board` | read | `board` ∈ {default, equipe}, `tenant` (≠ isolé) |
| GET | `/api/plugins/kanban/tasks/{id}` (`t_[0-9a-f]{8}`) | read | `board` |
| GET | `/api/plugins/kanban/assignees` | read | `board` |
| GET | `/api/plugins/kanban/stats` | read | `board` |

`board` absent ⇒ le proxy injecte `board=default` (jamais le « board courant » de l'install).
Tout le reste : **404 `{"error":"not_found"}`** ; méthode erronée sur une route connue : 405 (HEAD/OPTIONS : 404).

> Rév. 3 de l'ADR appliquée (2026-12-11) : `POST /api/chat/file-upload` (route de la surface `webapp`, absente de
> `hermes dashboard`, donc 404 en amont) est **retirée** du proxy : plus de route POST, plus de lecture de corps
> (toute requête avec `Content-Length` non nul ⇒ 400), plus de limite d'upload. Le scope `upload` n'est plus
> émissible (`token issue --scopes …upload` est refusé) ; un jeton déjà émis qui le porte reste accepté pour ses GET
> `read` (le scope ne donne plus accès à aucune route). L'app joint les fichiers texte directement dans le message.

## Contrôles (renvois aux amendements de sécurité)

- **A1** chemin brut `^/[A-Za-z0-9_/-]*$` (rejette `%`, `.`, `;`, `\`, NUL, non-ASCII, `//`, `/` final), URL ≤ 512 o, URL amont reconstruite depuis le gabarit.
- **A2** query en liste blanche par route, valeurs `^[a-z0-9_-]{1,64}$`, entiers bornés, doublon/inconnu = 404.
- **A3** amont : Host `127.0.0.1:9120` fixe, aucun en-tête client relayé, pas de redirection (3xx ⇒ 502), réponse ≤ 2 Mo lue en streaming, en-têtes de réponse réémis par le proxy (pas de Set-Cookie).
- **A4** `X-Hermes-Session-Token` lu dans un fichier 0600 sous `~/.hermes/secrets/` (créé par `install.sh`) à chaque requête, jamais loggé/renvoyé ; 401/403 amont ⇒ 502 générique.
- **A5** projection par route (champs autorisés) + suppression récursive des clés `/token|secret|key|password|env|path/i` ; cloisonnement des profils confidentiels (voir plus bas) : profil, sessions, cartes (assignee/created_by/tenant), commentaires, agrégats `stats`, boards, skills ⇒ 404.
- **A6** jeton `hmc_<id8>_<secret43>` (256 bits), SHA-256 seul stocké, lookup par id, hash factice si id inconnu, même 401.
- **A7** `expires` 90 j par défaut, `--days` borné 1–365 ; un jeton dont `expires` est absent, `null`, `0` ou non numérique est **refusé** (jamais éternel) ; un jeton actif par appareil (`--rotate`), écriture atomique + `flock`, tokens.json illisible ⇒ 503 (fail closed). Scopes émis par défaut : `read` seul.
- **A8** `Tailscale-User-Login` = `tailscale_login` de la config (ex. `utilisateur@github`) sinon 403 ; `tailscale_login` vide ⇒ démarrage refusé (et 403 systématique si vide malgré tout) ; écoute 127.0.0.1 (assertion au démarrage).
  **`Tailscale-User-Login` n'authentifie pas un processus local** : hypothèse du modèle de menace : l'en-tête n'authentifie pas un processus local ; la barrière est le jeton `hmc_…`. L'en-tête n'est qu'une défense en profondeur contre un accès tailnet inattendu.
- **A9** Host exact `…ts.net:8443`, Origin/Referer ⇒ 403, Upgrade/Transfer-Encoding ⇒ 400, pas de CORS.
- **A10** 60 req/min/jeton, 8 requêtes simultanées. Verrou d'authentification : les échecs sont comptés **par login** (10 / 5 min) **et globalement** (50 / 5 min), jamais par jeton présenté ; le limiteur passe **avant** la vérification du jeton, donc un verrou actif refuse aussi un jeton valide (429 `Retry-After`) — compromis assumé : un processus local peut provoquer ce déni de service, pas obtenir un accès. La table des échecs est bornée (1024 clés, 10 horodatages par clé) et purgée toutes les 60 s.
- **Flot de refus pré-authentification** : au-delà de `pre_auth_max_per_min` (60) refus (403/421/400/401…) par minute, les requêtes reçoivent 429 sans traitement et **sans ligne d'audit** (une ligne `audit_suppressed` résume le nombre ensuite) : un flot de 403 ne fait plus tourner la rotation 5 × 10 Mo.
- **A11** `~/.hermes/mobile-gw/audit.jsonl` (0600, rotation 10 Mo × 5) : gabarit de route, sans query, `login` réduit à 64 caractères imprimables ; alertes `alerts.jsonl` (+ ntfy si `alert_ntfy_url`).
- **A12b** démarrage refusé si `tailscale serve status --json` contient un `AllowFunnel` actif. CLI Tailscale cherché dans l'ordre : app (`/Applications/Tailscale.app/…`), `/opt/homebrew/bin`, puis `/usr/local/bin`.
- **Cloisonnement (rév. 3 + durcissement)** : toute comparaison passe par NFKC + suppression des caractères de format (largeur nulle, trait d'union conditionnel, marques bidi) + `casefold()`. Les champs structurés (`assignee`, `created_by`, `tenant`, `profile_name`, `author`, `name`, clés `by_assignee`/`profiles_usage`…) sont testés par **sous-chaîne** contre `isolated_profiles` ∪ `isolated_tenants` ∪ `isolated_keywords` ; le texte libre (`title`, `body`, `latest_summary`, `result`, commentaires, `description`/`display_name`/`bot_title` des profils, `description` des skills, `name`/`description` des boards) contre `isolated_keywords`. `tenant`, `recents_profile` et `profile` en query sont refusés (404) s'ils contiennent un nom isolé, quelle que soit la casse. Reste une heuristique : le primaire est le profil.
- **Écoute iroh** (`iroh_listen_port`) : voir la section dédiée ci-dessous ; mêmes contrôles A1–A7, A10, A11, liste blanche, projection et cloisonnement, seuls A8 et A9 changent sur cette écoute.
- **Slowloris** : la lecture de la ligne de requête + des en-têtes a une échéance **totale** (`header_deadline_s`, 10 s) en plus du délai par lecture (`read_timeout_s`) ; `max_connections` (64) connexions TCP simultanées, les suivantes sont fermées aussitôt.
- **Divers** : `alert_ntfy_url` doit être en `https://` (sinon démarrage refusé / ignorée) ; NaN/Infinity renvoyés par l'amont ⇒ 502 (`allow_nan=False`).
- **Revue de sécurité** :
  - lecture socket bornée à `read_timeout_s` = 15 s (anti-slowloris) ;
  - (les contrôles d'upload — plafond, nom de fichier, type MIME, chemin de la réponse — ont disparu avec la route, rév. 3 appliquée) ;
  - cloisonnement étendu : carte masquée si titre/`body`/`latest_summary`/`result` cite un mot de `isolated_keywords` ; commentaires idem ;
  - `public_host` non codé en dur : absent de la config ⇒ `Self.DNSName` lu via `tailscale status --json` au démarrage ;
  - `--keychain` : jeton écrit via `security -i` (stdin), jamais en argv.

## Exploitation

```bash
G="/usr/bin/python3 $HOME/.hermes/mobile-gw/bin/hermes_mobile_gw.py"
$G routes
$G token issue --label "Mon iPhone" --device mon-iphone --keychain hermes-mobile-gw          # scope read (défaut)
$G token list
$G token revoke <id8>                      # effet immédiat (relecture mtime)
$G token issue ... --rotate                # remplace le jeton actif de l'appareil
tail -f ~/.hermes/mobile-gw/audit.jsonl
launchctl kickstart -k gui/$(id -u)/ai.hermes.mobile-gw
```

`token issue … --stdout` écrit le jeton seul sur la sortie standard (usage : le plugin `pocket-link`, qui le remet à l'iPhone
lors de l'appairage) ; exclusif de `--keychain`. Sans option, la sortie est identique (jeton seul).

Remise du jeton : `--keychain` le dépose dans le trousseau de session (Trousseaux d'accès → « hermes-mobile-gw »),
jamais sur stdout ni dans un canal de discussion. Après saisie dans HermesClient, supprimer l'élément du trousseau Mac.

Tests : `python3 -m unittest -v server/mobile-gw/test_hermes_mobile_gw.py` (à relancer après chaque `hermes update`).

## Écoute iroh (optionnelle, désactivée par défaut)

Seconde écoute **127.0.0.1** réservée au pont `pocket-link` (ALPN `hermes-mgmt/1`), pour joindre la gestion sans Tailscale.
Rien n'est activé par `install.sh`. Pour l'activer, ajouter dans `~/.hermes/mobile-gw/config.json` puis redémarrer le service :

```json
{ "iroh_listen_port": 9122 }
```

- Le type d'écoute est porté par le serveur (jamais déduit d'un en-tête) : `X-Hermes-Peer` sur l'écoute Tailscale ou
  `Tailscale-User-Login` sur l'écoute iroh ne donnent rien.
- **A8 (iroh)** : exactement un en-tête `X-Hermes-Peer` de 64 hexadécimaux minuscules, injecté par le pont, sinon 403.
  Comme `Tailscale-User-Login`, il n'authentifie pas un processus local (il peut le forger) : seul le jeton `hmc_…` authentifie.
- **A9 (iroh)** : `Host` exactement `127.0.0.1` (sinon 421) ; Origin/Referer 403, Upgrade/Transfer-Encoding 400, comme ailleurs.
- **A10/A11** : la clé « login » (verrou d'authentification, audit) est `iroh:<10 premiers hexa du pair>`.
- `iroh_listen_port` : entier 1–65535, différent de `listen_port` ; absent ou `null` = pas d'écoute iroh.

### Mode sans Tailscale

```json
{ "tailscale_enabled": false, "iroh_listen_port": 9122 }
```

Pas d'écoute 9121 ; ni `tailscale_login`, ni `public_host`, ni A12b (`require_tailscale_guard`) ne sont exigés, et le CLI
Tailscale n'est pas appelé. Au moins une écoute doit être active, sinon le démarrage est refusé
(`tailscale_enabled` vrai par défaut : comportement inchangé).

## Ouverture : uniquement après revue de sécurité

```bash
# 1. Publication tailnet (jamais funnel) ; ne touche pas au "/" → :8642 du port 443
tailscale serve --bg --https=8443 http://127.0.0.1:9121
tailscale serve status            # attendu : :443 "/" → 8642 et :8443 "/" → 9121, "(tailnet only)"
# coupure : tailscale serve --https=8443 off
```

2. ACL (console Tailscale → Access controls), révision 3 : le Mac n'est **pas** tagué (le taguer changerait son
identité et casserait des flux PC/NAS) ; la destination est désignée par `hosts` (IP tailnet du Mac). L'iPhone n'est pas
tagué non plus (sinon `Tailscale-User-Login` disparaît ⇒ 403) :

```jsonc
"hosts":  { "mon-mac": "100.64.0.10" },     // IP tailnet du Mac (placeholder) ; à mettre à jour si le nœud est ré-enregistré
"grants": [
  { "src": ["utilisateur@github"], "dst": ["mon-mac"], "ip": ["tcp:443", "tcp:8443"] }
],
"tests": [
  { "src": "utilisateur@github", "accept": ["mon-mac:8443"] },
  { "src": "autre@github",       "deny":   ["mon-mac:8443"] }
]
// Retirer la règle par défaut "*" -> "*:*" (flux PC/NAS conservés par des règles explicites), sinon le grant ne
// restreint rien. Aucun nodeAttr funnel. La barrière principale est dans le proxy (login Tailscale + jeton hmc_) ;
// l'ACL est une défense en profondeur.
```

Aucun `tailscale up --advertise-tags` n'est nécessaire. Key expiry sur l'iPhone, tailnet lock recommandé (A12d).
