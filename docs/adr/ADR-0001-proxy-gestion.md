# ADR-0001 — Accès gestion HermesClient : proxy liste blanche (:8443) devant un dashboard dédié (:9120)

Statut : accepté (révision 3 : upload retiré, proxy en GET seul).
Révision 2 : remplace la variante « /mgmt sur 443 ». Révision 3 : ACL par `hosts`/IP au lieu d'un tag, cloisonnement des
profils confidentiels, état déployé.

## Contexte
HermesClient doit afficher profils/Bots, kanban et skills comme l'app desktop. Ces données viennent des routeurs REST
du dashboard Hermes (`hermes_cli/web_routers/*`, plugin kanban monté sous `/api/plugins/kanban/`). Constats :
- Le dashboard de l'app desktop change de port et de jeton à chaque lancement : pas de cible stable.
- Le dashboard répond en REST sans WebSocket avec `X-Hermes-Session-Token` (`dashboard_auth/middleware.py`), jeton
  fixable par `HERMES_DASHBOARD_SESSION_TOKEN`. Ce jeton de session ouvre des routes d'écriture et d'exécution, d'où la
  liste blanche GET : le dashboard ne doit être joignable que par le proxy, jamais directement.
- Runs, sessions, arrière-plan, approbations restent sur l'API :8642 (`/` de `tailscale serve`, invariants du README
  inchangés, pipeline de run unique). Rien de ce qui suit ne touche :8642.

## Décision
1. **Dashboard dédié** : service launchd `hermes dashboard` lié à 127.0.0.1:9120 (port fixe), jeton de session dédié
   à l'iPhone (`HERMES_DASHBOARD_SESSION_TOKEN` lu depuis un fichier 0600), distinct de celui de l'app desktop.
2. **Proxy `hermes-mobile-gw`** : petite app Python (venv Hermes : Starlette/aiohttp + httpx, ~200 lignes) sur
   127.0.0.1:9121, launchd. Vérifie le jeton iPhone, applique la liste blanche, réécrit Host en 127.0.0.1:9120,
   injecte le jeton dashboard (jamais renvoyé au client), projette les réponses (A5). Pas de Caddy/nginx (ni scopes,
   ni révocation, ni projection sans module tiers), pas de service Rust/Go.
3. **Publication** : `tailscale serve --bg --https=8443 http://127.0.0.1:9121` (jamais funnel). `/` (443) → :8642
   inchangé. 8443 plutôt qu'un chemin /mgmt sur 443, car (a) aucun retrait de préfixe à gérer, (b) coupure
   indépendante (`tailscale serve --https=8443 off`) sans toucher au `/` de :8642, (c) listener distinct = séparation
   nette des deux API. Coût : l'ACL ouvre tcp:443 ET tcp:8443 à l'iPhone seul (A12c).
4. **Deux jetons, deux rôles** : jeton iPhone `hmc_` (vérifié par le proxy) ≠ jeton de session dashboard (proxy →
   :9120) ≠ clé API :8642. Aucun n'est réutilisable à la place d'un autre.
5. **Pas de `/api/ws*`**, pas de SSE via le proxy : l'app interroge (tirage, retour au premier plan, minuterie ≥ 10 s).

## Liste blanche v1 (regex exactes sur le chemin brut, tout le reste = 404 sans détail ; normalisation : A1)
Lecture (scope `read`, GET seul) :
- `/api/health`
- `/api/profiles`, `/api/profiles/active`
- `/api/profiles/sessions/sidebar`            (query : `recents_profile`, `recents_limit` ; A2)
- `/api/skills`                                (pas `/content`)
- `/api/plugins/kanban/boards`
- `/api/plugins/kanban/board`                  (query : `board`, `tenant` ; A2 ; `board` ∈ liste exposée, A5)
- `/api/plugins/kanban/tasks/{id}`             (identifiant `t_` + 8 hexadécimaux ; inclut les commentaires)
- `/api/plugins/kanban/assignees`, `/api/plugins/kanban/stats`

Soit 10 entrées GET figées par test de contrat. Tout le reste est refusé : toute autre méthode, les routes de
configuration, secrets, système de fichiers, terminal, cron, détail de profil, contenu de skill, et les sous-routes
kanban hors liste.

### Écarts constatés dans le code Hermes
- `GET /api/profiles/{name}` n'existe pas : le détail d'un Bot = élément de `GET /api/profiles`.
- `/api/chat/file-upload` est une route du dashboard, pas de :8642, et n'existe que sur la surface `webapp` ; l'activer
  sur :9120 ouvrirait d'autres routes sensibles : refusé.
- Commentaires kanban : renvoyés par `GET /tasks/{id}` (`comments`) ; colonnes : `GET /board`.
- Skills : `/v1/skills` existe aussi sur :8642 ; v1 garde `/api/skills` (même vue que le desktop), repli `/v1/skills`.

## Pièces jointes
- Images : `data:image/...` en part `image_url` dans `POST /v1/runs` (:8642), redimensionnées/plafonnées côté
  client (≤ 2048 px, JPEG/HEIC → JPEG, ≤ 4 Mo encodé).
- Autres fichiers : **hors v1**. Le proxy reste en GET seul ; scope `upload` non émis. Les fichiers texte sont joints
  dans le message. v2 = `file_id` natif dans :8642, nouvel ADR, sans élargir la surface du dashboard.

## Authentification
- Jeton `hmc_<id8>_<secret43>` (secret = `secrets.token_urlsafe(32)`, 256 bits), affiché une seule fois.
- Stockage serveur : SHA-256 du secret (entropie suffisante, pas de KDF lent) dans `~/.hermes/mobile-gw/tokens.json`
  (dossier 0700, fichier 0600) : `{id, sha256, scopes, label, device, created, expires, last_used, revoked}`.
- Scopes : `read` (seul émis en v1) ; `write` réservé v2 (le CLI le refuse tant que l'ADR v2 n'existe pas).
- Vérification : `Authorization: Bearer`, `hmac.compare_digest` ; CLI `hermes-mobile-gw token issue|list|revoke` ;
  révocation à chaud (relecture mtime).
- ACL tailnet : l'iPhone de l'utilisateur seul vers le Mac, tcp:443 et tcp:8443 (détail A12).
- iOS : jeton au Keychain `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, hors sauvegarde iCloud, effacé sur 401
  de révocation ; biométrie (`SecAccessControl .biometryCurrentSet`) exigée pour le scope `write` (v2).

## Contrat client (HermesClient)
- Capacités déclarées : au démarrage et au retour au premier plan, `GET /api/health` (8443) + `GET /v1/capabilities`
  (:8642) ; chaque écran de gestion n'apparaît que si sa capacité répond. Absence de jeton `hmc_` = écrans masqués,
  le chat :8642 reste intact.
- Décodage tolérant : champs inconnus ignorés, champs absents optionnels, dates multi-format ; jamais d'échec global
  pour un élément mal formé (élément ignoré + log).
- Repli propre : 404 = fonction indisponible (écran masqué, pas d'alerte) ; 401 = jeton invalide/révoqué (effacement
  Keychain + invite d'appairage) ; 429 = attente `Retry-After` ; 5xx/réseau = état « Mac injoignable » non bloquant.
- Le jeton `hmc_` n'est jamais envoyé à :8642, la clé :8642 jamais à :8443.

## Exigences de sécurité (A1–A12)
- A1 Chemin : filtrer sur le chemin brut ; rejeter `%`, `..`, `//`, `;`, NUL, backslash et tout chemin non ASCII avant
  match. URL amont reconstruite depuis les groupes validés (jamais par concaténation). Méthode exacte par entrée
  (HEAD/OPTIONS = 405/404) ; corps refusé.
- A2 Requête : paramètres en liste blanche par route, valeurs `^[a-z0-9_-]{1,64}$` (entiers bornés pour `*_limit`),
  paramètre dupliqué/inconnu = 404, URL ≤ 512 o.
- A3 Amont : `follow_redirects=False`, Host amont fixe 127.0.0.1:9120, en-têtes client jamais relayés (Authorization,
  Cookie, X-Forwarded-*, Tailscale-* supprimés), plafond de réponse 2 Mo appliqué en streaming, en-têtes de réponse
  en liste blanche (Content-Type, Content-Length, Retry-After).
- A4 Jeton amont : `X-Hermes-Session-Token` en mémoire seulement, jamais loggé ni renvoyé ; 502 générique si refus.
- A5 Minimisation : projection par route (champs autorisés) + masquage des clés `/token|secret|key|password|env|path/i`.
  **Cloisonnement des profils confidentiels** : les profils listés dans `isolated_profiles` sont retirés de
  `/api/profiles` et du sidebar ; les cartes qui leur sont liées (ou à un tenant de `isolated_tenants`) sont retirées de
  `/board` et `tasks/{id}` répond 404 ; `board` est limité à une liste exposée (défaut : `equipe`, `default`). Un
  complément par mots-clés (`isolated_keywords`) masque les titres de sessions et de cartes correspondants. Ces trois
  listes sont vides par défaut. Toute extension de périmètre est une décision explicite du propriétaire.
- A6 Format jeton : `hmc_<id8>_<secret43>`, lookup par id public ; jeton non valide = même 401 et même durée (hash
  factice si id inconnu). Préfixe `hmc_` ajouté au secret scanning/gitleaks.
- A7 Cycle de vie : `expires` (défaut 90 j, rotation documentée) ; un jeton actif par appareil ; écriture atomique
  (tmp + rename) ; échec de lecture/parse de tokens.json = fail closed.
- A8 Tailscale-User-Login : posé par serve pour un appareil d'utilisateur (pas un nœud tagué) → l'iPhone n'est PAS
  tagué. Comparé à une valeur fixe de configuration ; absent = 403. Écoute 127.0.0.1 seul (assertion au démarrage).
  Défense en profondeur, jamais l'authentification principale.
- A9 Host/Origin : Host exact `<machine>.<tailnet>.ts.net:8443` après normalisation ; Origin ou Referer présent = 403 ;
  pas de CORS ni d'OPTIONS ; pas de Transfer-Encoding chunked, pas d'Upgrade (WebSocket refusé).
- A10 Rate limit : 60 req/min par id de jeton ; ≤ 8 requêtes concurrentes ; échecs d'auth clés par
  (Tailscale-User-Login, empreinte du jeton présenté), jamais globaux (pas de déni de service du vrai client).
- A11 Audit : JSONL `~/.hermes/mobile-gw/audit.jsonl` via `json.dumps` ; ts, id jeton, login tailscale, méthode, route
  (gabarit, sans valeurs de query), statut, durée, taille ; échecs avec empreinte 8 hex ; 0600, rotation 10 Mo × 5 ;
  alerte sur 401 répétés, route hors liste blanche, jeton révoqué.
- A12 Publication/ACL : (a) sans objet (pas de préfixe) ; (b) garde de démarrage : `tailscale funnel status` vide et
  aucun nodeAttr funnel ; (c) grants : source = l'utilisateur/appareil iPhone, destination = le Mac, tcp:443 et tcp:8443
  seuls ; rien vers les autres ports du Mac ; ni node sharing ni sous-réseau ; (d) key expiry sur l'iPhone, tailnet lock
  recommandé ; (e) jetons distincts par port.

Tests de contrat requis : table d'attaque (traversal, `%2f`, double encodage, méthode, Host/Origin faux, jeton
révoqué/expiré/absent, scope insuffisant, plafond taille, redirection amont, profil confidentiel) + liste blanche
exacte.

## Révision 3 — mise en service
- A12(c) : le Mac n'est pas tagué ; le taguer changerait son identité. Destination = `hosts` (IP tailnet du Mac) :
  `grants: [{src: [utilisateur@github], dst: [<hôte Mac>], ip: [tcp:443, tcp:8443]}]`. Aucun tag sur l'iPhone
  (sinon `Tailscale-User-Login` disparaît → 403). Aucun nodeAttr `funnel`. La règle par défaut `*`→`*:*` doit être
  retirée, sinon le grant ne restreint rien. Contrepartie : l'IP est stable tant que le nœud n'est pas ré-enregistré ;
  tout ré-enregistrement impose de mettre à jour `hosts`. La barrière principale reste côté proxy (login Tailscale exact
  + jeton `hmc_`), l'ACL est une défense en profondeur.
- Ordre de mise en service : (1) politique Tailscale nettoyée + grant + bloc `tests` (accept utilisateur@github →
  Mac:8443, deny autre utilisateur/nœud tagué) ; (2) `tailscale serve --bg --https=8443 http://127.0.0.1:9121` (jamais
  funnel) ; (3) contrôles : `serve status`/`funnel status` (funnel vide), `public_host` du log de démarrage = FQDN
  MagicDNS complet `:8443` (sinon 421), depuis l'iPhone 401 sans jeton / 421 Host faux, port injoignable Tailscale
  coupé. Retour arrière : `tailscale serve --https=8443 off` + version précédente de la politique.
- Client : URL de base = FQDN MagicDNS complet (ni IP 100.x ni nom court) ; jeton iPhone émis par
  `token issue --device … --keychain …`, jamais par chat/fichier/console ; 90 j, `--rotate`.
- Modèle de menace du cloisonnement : le filtrage par profil est la garantie ; le filtrage par mot-clé est une
  heuristique complémentaire, pas une garantie. Garder les données confidentielles dans des profils dédiés.
- Upload avec jeton `read` seul → 404 (pas 403) : voulu, le proxy ne révèle pas l'existence d'une route.

## Conséquences
+ Surface exposée = 10 GET, aucun dépôt de fichier ; dashboard dédié isolé de l'app desktop ; révocation/audit propres ;
  aucun patch Hermes de plus (réutilise les routeurs existants).
− Deux process launchd de plus (:9120, :9121) ; la liste blanche et les projections suivent les évolutions des
  routeurs (tests de contrat à relancer après `hermes update`).
− Salles (`/api/groups`) restent servies par :8642 : pas de route proxy en v1.

v2 (nouvel ADR) : écritures kanban (commentaires) sous scope `write` + biométrie ; cron en lecture ; `file_id` natif :8642.
