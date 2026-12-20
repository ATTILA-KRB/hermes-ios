[English](README.md) · **Français**

# Hermes iOS

Client iPhone natif (SwiftUI) pour [Hermes Agent](https://github.com/NousResearch/hermes-agent) de Nous Research.
La tache tourne sur ton Mac, pas dans l'app : tu lances une demande depuis l'iPhone, tu le poses, tu reviens lire le
resultat. Prerequis : un Mac qui fait tourner Hermes (serveur API), et soit Tailscale, soit l'appairage iroh
(plugin `server/plugin/pocket-link`) pour joindre ce Mac depuis l'iPhone. Projet independant, non affilie a Nous Research.

Les identifiants `com.attilakrb.*` (bundle id, App Group, tache de fond) sont ceux de l'auteur : remplace le prefixe par
le tien et choisis ta Team dans Xcode avant de compiler sur ton appareil.

- iOS 27+, iPhone et iPad, aucune dependance externe
- Cle API stockee dans le Keychain
- Chat en streaming, bouton stop, nouvelle conversation, copie des reponses
- Progression des outils repliable sous chaque reponse
- Projets : regroupent des taches, avec un dossier du Mac facultatif ou l'agent travaille
- Arriere-plan : l'execution continue sur le Mac si l'app est suspendue ou tuee

### Arriere-plan (invariants)

- La tache tourne sur le Mac (`/v1/runs`), jamais dans l'app. Le message garde `runID` et
  `lastSeq` (sauvegardes a chaque outil, au passage en arriere-plan et a la fermeture).
- Au retour (premier plan, reouverture, ouverture de la tache), l'app reprend le flux avec
  `Last-Event-ID: lastSeq` ; si le flux a expire (404), elle lit `GET /v1/runs/{id}` (`output`).
- Un message en cours AVEC `runID` n'est jamais marque « interrompu » au chargement.
- En arriere-plan : quelques dizaines de secondes de suivi (`beginBackgroundTask`), puis
  actualisation iOS (`BGAppRefreshTask` `com.attilakrb.hermesclient.runs`) et notification locale.
- Stop = `POST /v1/runs/{id}/stop`. `Idempotency-Key` = id du message : pas de double execution.

### Synchro avec les conversations du Mac (invariants)

- Liste : `GET /api/sessions` par pages de 200 (plafond 2000) a l'ouverture de l'app et de la liste (10 s mini entre
  deux appels), au tirage vers le bas, au retour au premier plan et en actualisation iOS.
  Le Mac fait reference pour ses sessions (titre, activite) ; archivees/masquees ignorees.
- Jamais de doublon : une session du Mac deja representee par une conversation de l'app
  (`sessionID`, ou `runID` d'un de ses messages) n'est pas importee. Pendant qu'une demande
  attend son `run_id`, aucun import (sa session est deja listee par le Mac).
- Supprimer dans l'app ne supprime rien sur le Mac : les sessions sont ecartees des synchros
  suivantes (`hermes.hiddenSessions`, UserDefaults).
- Fil : `GET /api/sessions/{id}/messages?order=latest&limit=500`, charge a l'ouverture si
  `message_count` a change, jamais pendant une reponse. Resultats d'outils, messages
  `hidden`/`process_complete` et notifications du gateway (pied `[INTERNAL NOTIFICATION`) masques.
  Les demandes envoyees par `/v1/runs` arrivent marquees `internal_notification` (Hermes) : on
  ne masque donc que sur le pied de page, pas sur `display_kind`.
- Envoi : `POST /v1/runs` avec `session_id` et sans `conversation_history` (le Mac recharge
  l'historique de la session). Une nouvelle conversation de l'app prend pour session le run de
  sa premiere demande. Les conversations d'avant la synchro (sans `sessionID`) renvoient
  toujours leur historique.

### Projets

Locaux a l'app (`conversations.projects.json`), l'API Hermes n'exposant pas les projets du Mac.
Le dossier part en `cwd` de `POST /v1/runs` : le Mac l'enregistre sur la session (le desktop la
range alors sous le projet dont un dossier contient ce chemin) et l'agent y travaille. Invariants :
- `cwd` n'est envoye que pour une tache d'un projet avec dossier ; sinon le champ est absent.
- Un 400 `invalid_cwd` (dossier absent sur le Mac) relance la meme demande sans `cwd`, meme
  `Idempotency-Key` : la tache part toujours, rangee dans « Accueil ».
- La consigne `instructions` (« place-toi dans ce dossier ») reste envoyee : un Hermes sans le
  champ `cwd` l'ignore et l'agent suit encore le dossier.
- Cote Mac, le gateway doit accepter le champ `cwd` de `POST /v1/runs` ; sinon il est ignore (repli ci-dessus).
  Si ton Hermes ne le gere pas, il faut un correctif local du gateway (non fourni ici).
Pre-import en dev : `DEVICECTL_CHILD_HERMES_PROJECTS='[{"name":"…","path":"/Users/…"}]'`
(liste JSON de `{name, path}`, a produire depuis tes propres projets).

### Transport iroh (invariants)

- Une adresse `hermes-iroh://<64 hexa>` fait passer toutes les requetes par iroh (`IrohURLProtocol`, installe dans
  l'unique `URLSession` de `HermesAPIClient.makeSession()`). Le HTTPS n'est pas modifie.
- Contrat de fil : un flux QUIC = une requete HTTP/1.1 brute, `Connection: close`,
  ALPN `hermes-api/1`. Ne pas ajouter d'octet ni d'en-tete cote pont.
- Jamais de rejeu d'une requete dont des octets sont partis ; seule l'ouverture du flux est retentee une fois.
- La cle de l'appareil (Trousseau, apres premier deverrouillage) ne doit jamais etre remplacee par une cle ephemere :
  son identifiant est ce que le Mac autorise (`hermes pocket-link allow <id>`, affiche dans les reglages).
- Cote Mac : plugin `server/plugin/pocket-link/` (voir son README). Tests : `server/plugin/.venv/bin/pytest`.
- E2E app : `TEST_RUNNER_HERMES_IROH_E2E_ID=<id du pont> xcodebuild test -only-testing:HermesClientTests/IrohE2ETests`.
- Une connexion iroh par couple (Mac, ALPN). Le port de l'URL choisit l'ALPN : aucun = API (`hermes-api/1`), 8443 = gestion
  (`hermes-mgmt/1`), tout autre port = erreur. L'adresse saisie ou appairee ne porte jamais de port.
- Appairage : `hermes pocket-link pair` sur le Mac (QR + lien `hermes://pair?...`), scan ou lien colle dans l'app. Le code
  est a usage unique ; l'app enregistre adresse, cle API et jeton de gestion des la reponse, puis verifie par `/health`.
- Gestion par iroh : le pont ajoute `X-Hermes-Peer`, mobile-gw l'exige sur son ecoute iroh (`iroh_listen_port`) mais cet
  en-tete n'authentifie pas : seul le jeton `hmc_<8 hexa>_<43 car.>` le fait. Le type d'ecoute vient du serveur, jamais d'un en-tete.
- E2E appairage : `TEST_RUNNER_HERMES_IROH_E2E_PAIR_LINK=<lien>` et `TEST_RUNNER_HERMES_IROH_E2E_MGMT_ID=<id>`
  (`-only-testing:HermesClientTests/IrohPairE2ETests`).

### Bots

Un bot est un profil Hermes du Mac (`~/.hermes/profiles/<profil>`), servi par le meme gateway sous
`/p/<profil>/…` (`multiplex_profiles: true`). L'API ne liste pas les profils : on les ajoute dans
Reglages > Bots (nom, profil, cle). Invariants :
- Chaque bot a sa propre cle (`API_SERVER_KEY` dans `~/.hermes/profiles/<profil>/.env`, lue a chaud
  par le gateway) ; le Mac refuse la cle du principal sous `/p/<profil>/`. Cles au Trousseau,
  compte `hermes.apiKey.<profil>` ; le bot n'est enregistre qu'apres un `GET /api/sessions` reussi.
- Une conversation garde son bot (`Conversation.profile`, nil = principal) : demandes, suivi,
  arret, approbations et fil partent toujours vers lui, quel que soit le filtre courant.
- Un numero de session n'est unique qu'au sein d'un bot : fusion et masquage apres suppression
  sont faits par bot (cle de masquage `<profil>/<session>`, inchangee pour le principal).
- Le « Bot Chat » d'un bot est masque (`hidden`) de la liste du desktop : il est lu a part
  (`/api/sessions?title=Bot Chat&include_hidden=true`) et epingle en tete. Y repondre = `/v1/runs`
  avec son `session_id`, comme toute conversation du Mac.
- Le filtre de la liste (Tous / Principal / un bot) choisit aussi le bot d'une nouvelle tache ;
  modifiable dans la fiche tant qu'elle n'a pas commence. Projets et `cwd` : principal seulement.
- Sessions vides du Mac (`message_count` 0, onglet ouvert puis laisse) : jamais importees.
- Retirer un bot ne supprime rien sur le Mac et ne masque pas ses sessions.

### iPad, widgets, Keychain (Lot 4)

- iPad : en largeur « regular » (plein ecran, split view large) la liste des taches est une colonne
  permanente (`NavigationSplitView`) ; en largeur compacte (iPhone, split view etroit) elle reste une feuille.
- Widget « Taches Hermes » (`HermesWidgets`, App Group `group.com.attilakrb.hermesclient`) : l'app ecrit un
  instantane (compteur en cours + 4 derniers titres tronques a 60 car., jamais de reponse ni de cle) a chaque
  sauvegarde de l'historique reel ; titres `privacySensitive`. Le widget ne fait aucun appel reseau.
- Skills : liste en lecture (`/api/skills`) deja dans Gestion. Cron : NON expose par le proxy en v1
  (ADR-0001, exclu toutes methodes) : pas d'ecran tant qu'une route liste blanche n'existe pas.
- Keychain (`KeychainMigration`, versionnee `hermes.keychainVersion`) : cles API (principal + bots)
  `AfterFirstUnlockThisDeviceOnly` (invariant arriere-plan : ne jamais durcir) ; jeton `hmc_`
  `WhenUnlockedThisDeviceOnly` (les jetons enregistres avant sont reecrits au lancement). Scope `write`
  (v2) : `BiometricKeychain` (`.biometryCurrentSet`, `WhenPasscodeSetThisDeviceOnly`), lecture = invite Face ID ;
  non branche tant que le proxy refuse `write`.
- INVARIANT : migration Keychain non destructive, jamais hors protected data. `KeychainStore.save` =
  `SecItemUpdate` (sinon `SecItemAdd`), jamais de delete avant ecriture reussie ; la migration ne tourne que si
  `UIApplication.isProtectedDataAvailable`, sinon differee a `protectedDataDidBecomeAvailable` ; un echec laisse
  la valeur lisible et la version non ecrite ; aucune classe n'est retrogradee (seule la cle API trop stricte est
  ramenee au plancher `AfterFirstUnlockThisDeviceOnly`).
- INVARIANT adresse : `ServerAddressValidator.validate` (pure) refuse port, chemin (y compris `/` final), http, IP litterale, IPv6, nom court, `user@`, query, fragment, non-ASCII ; localhost/127.0.0.1 seulement en DEBUG. Une adresse refusee n'emet aucune requete ; les messages sont fixes, jamais la saisie. Une valeur deja enregistree et refusee n'est pas testee, un message s'affiche dans Reglages.
- INVARIANT jeton : `contracts/hmc-token.regex` (corps sans ancres) + `hmc-token.cases.json` (valeurs factices) partages entre `ManagementTokenFormat` (Swift) et `TOKEN_RX` du proxy (`\A…\Z`), croises par les tests des deux cotes. Champ « Jeton » : nettoyage des espaces/retours, format invalide = aucune ecriture Keychain, jamais d'echo.
- Journal migration Keychain : os_log notice `.public`, versions, resultat, categorie fixe + classes ancienne/nouvelle ; jamais valeur, compte ni service.
- Tests Keychain : necessitent un build signe (ne pas passer `CODE_SIGNING_ALLOWED=NO`).

## 1. Preparer Hermes sur le Mac

Dans `~/.hermes/.env` :

```env
API_SERVER_ENABLED=true
API_SERVER_PORT=8642
API_SERVER_HOST=127.0.0.1
# + la variable de cle API indiquee dans la doc Hermes (section API Server)
```

Puis lancer le gateway :

```bash
hermes gateway
```

Verifier en local :

```bash
curl -H "Authorization: Bearer <cle>" http://127.0.0.1:8642/v1/models
```

## 2. Rendre Hermes joignable depuis l'iPhone (appairage, sans Tailscale)

Aucun port ouvert, aucun compte : le Mac et l'iPhone se joignent par iroh, partout (ADR-0002).

1. Installer le pont dans Hermes, puis redemarrer la gateway :

   ```bash
   hermes plugins install ATTILA-KRB/hermes-ios/server/plugin/pocket-link --yes-deps --enable
   hermes pocket-link status   # « Pont : demarre », « API : cle presente »
   ```

2. Afficher le QR code d'appairage (valable 5 minutes, usage unique) :

   ```bash
   hermes pocket-link pair
   ```

3. Dans l'app : « Scanner le QR code du Mac » (ou « Coller le lien d'appairage »). L'app enregistre l'adresse et la cle.

Retirer un appareil : `hermes pocket-link list` puis `hermes pocket-link revoke <debut de l'identifiant>`.
Mise a jour du pont : meme commande d'installation avec `--force`, puis redemarrage de la gateway.
Gestion (kanban, skills, bots) par ce chemin : `"iroh_listen_port": 9122` dans `~/.hermes/mobile-gw/config.json`
(voir `server/mobile-gw/README.md`), puis appairer de nouveau pour recevoir le jeton.

## 2 bis. Variante : adresse HTTPS par Tailscale

Hermes reste sur `127.0.0.1`, Tailscale fournit une URL HTTPS privee avec un vrai certificat.

1. Installer Tailscale sur le Mac et sur l'iPhone, meme compte.
2. Activer HTTPS dans la console Tailscale (DNS > HTTPS Certificates) si ce n'est pas fait.
3. Sur le Mac :

   ```bash
   tailscale serve --bg 8642
   tailscale serve status   # affiche l'URL, ex: https://mon-mac.tailnet.ts.net
   ```

4. Empecher la mise en veille du Mac sur secteur (Reglages > Batterie / Economiseur d'energie).

Pas d'alternative en HTTP ou par adresse IP : l'app refuse toute adresse qui n'est pas un nom
de domaine complet en `https` (voir « Adresse et cle »). En build Debug seulement, une adresse
locale est toleree pour le simulateur.

## 3. Generer et lancer le projet Xcode

Le projet Xcode est genere a partir de `project.yml` avec [XcodeGen](https://github.com/yonaskolb/XcodeGen) :

```bash
brew install xcodegen
xcodegen generate
open HermesClient.xcodeproj
```

Dans Xcode :

1. Cible `HermesClient` > Signing & Capabilities : choisir ta Team (compte Apple Developer).
   Si le bundle id est deja pris, changer `PRODUCT_BUNDLE_IDENTIFIER` dans `project.yml`.
2. Brancher l'iPhone en USB, le choisir comme destination, puis Run (Cmd+R).
3. Sur l'iPhone, la premiere fois : Reglages > Confidentialite et securite > Mode developpeur, activer et redemarrer.
4. Dans l'app : Reglages > coller l'URL Tailscale et la cle > Tester la connexion.

Tests unitaires : Cmd+U dans Xcode, ou

```bash
xcodebuild test -project HermesClient.xcodeproj -scheme HermesClient \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Structure

```
HermesClient/
  App/            point d'entree SwiftUI
  Models/         messages et etapes d'outils
  Networking/     client HTTP, parseur SSE, decodage des evenements Hermes
  Storage/        Keychain, reglages, conversations, synchro avec le Mac
  ViewModels/     logique du chat
  Views/          ecrans SwiftUI
HermesClientTests/  tests du parseur SSE, du decodage et du client
```

## Limites connues

- Un evenement inconnu du flux est ignore, sans plantage.
- Seules les 2000 sessions les plus recentes du Mac sont synchronisees, et les 500 derniers
  messages d'une session.
- Une conversation creee dans l'app avant la synchro renvoie son historique a chaque message.
- Le Mac ne garde le flux d'une execution que quelques minutes et le statut tant que le
  gateway ne redemarre pas : au-dela, la reponse est marquee « resultat introuvable ».

## Acces gestion (proxy :8443, ADR-0001)

- Lecture seule en v1 : profils, skills, kanban, via la proxy `hermes-mobile-gw` publie par `tailscale serve --https=8443` (meme hote que le gateway, sans prefixe de chemin, jamais funnel ; ADR-0001 rev. 2).
- Jeton `hmc_…` dedie a l'app, au Keychain (`hermes.mgmtToken`, `WhenUnlockedThisDeviceOnly` ; la cle API reste `AfterFirstUnlock` pour l'arriere-plan), jamais en UserDefaults ni dans les logs/URL. Distinct de la cle API du gateway.
- Les runs, sessions et l'arriere-plan restent sur le gateway (`/v1/runs`) : aucun second pipeline de run.
- 401 = jeton revoque : effacer le Keychain et inviter a rappairer. Le jeton `hmc_` ne va jamais au gateway :8642, la cle API jamais au :8443.
- 404/403 = fonction masquee (`ManagementError.unavailable`), pas une erreur. Decodage tolerant (champs inconnus ignores).
- Bots : `GET /api/profiles` (+ `/active`, `/sessions/sidebar`). Pas de `GET /api/profiles/{name}` cote Hermes : le detail d'un Bot est un element de la liste (`HermesManagementClient.profile(named:)`). 429 = `Retry-After` expose par `ManagementError.rateLimited`.

### Pieces jointes (`/v1/runs`)

- Images : parties `image_url` en `data:image/jpeg;base64,…` dans `input` (message utilisateur a parties), reduites a 2048 px et 4 Mo avant envoi (`AttachmentPreparer`). Sans image, `input` reste une chaine (corps inchange).
- Fichiers texte UTF-8 (48 Ko max) : inseres dans le texte du message entre delimiteurs nommes ; tout autre type est refuse avec la raison. Le Mac tronque en silence a 65 536 caracteres : l'app refuse l'envoi au-dela. Aucun passage par le proxy (GET seul, 10 routes). Voie future pour PDF/Office : `file_id` natif (`/v1/files`).
- Seules les metadonnees (nom, type, taille) sont gardees dans la conversation ; les octets ne sont jamais sauvegardes. Les invariants d'arriere-plan sont inchanges : l'envoi du fichier precede `POST /v1/runs`, le run lui-meme reste suivi par `RunMonitor`.

### Lot 3 : kanban, recherche, export, outils (invariants)
- Fiche kanban : `GET :8443/api/plugins/kanban/tasks/{id}` seul, id validé `^t_[0-9a-f]{8}$` côté client ; commentaires triés par date ; 404 = fiche indisponible, pas d'alerte.
- :8642 n'a pas de recherche plein texte (`title=` = égalité exacte) : la recherche de sessions filtre côté client (`RemoteSession.matches`, 200 plus récentes).
- Export : Markdown composé localement à partir du fil chargé (aucune route d'export), fichier temporaire, aperçu QuickLook ; la clôture de code s'allonge si le contenu contient déjà ```.
- Cartes d'outils : arguments/résultat lus dans `/api/sessions/{id}/messages` (rattachés par `tool_call_id`), bornés à 4000 caractères ; le suivi en direct ne donne qu'un résumé. Champs optionnels : anciennes sauvegardes décodables.

## Navigation : rail, tiroir et scene

`RootView` est la coquille, calquee sur l'app desktop : un rail des lieux (Chat, Agents, Salles, Routines,
Capacites, Kanban, Mac ; Reglages en bas), le panneau des conversations, puis la scene. Sur iPhone le cote
gauche est un tiroir ; sur iPad large il est ancre. Le langage visuel est decrit dans `DESIGN.md`
(jetons : `Views/Theme.swift`, primitives : `Views/DesignSystem.swift`). Invariants :

- La conversation reste montee quand une page est affichee (opacite 0, sans interaction) : y revenir ne perd ni le brouillon ni la position.
- Le glissement depuis le bord gauche n'ouvre le tiroir que sur la conversation ; dans une page empilee il reste le retour d'iOS.
- Les pages qui lisent le Mac (Routines, Capacites, Mac) partagent le bot memorise sous `nav.more.profile`.
- Un fil plus court que l'ecran n'est jamais defile « vers le bas » (`contentOverflows` dans `ChatView`) : sinon il se decolle de la bande et laisse un vide au-dessus du premier message.
- Une serie de plus de 4 outils terminee s'affiche repliee (`ToolTable.collapseThreshold`) ; pendant l'execution tout reste visible.
- Aucune couleur ni police litterale hors de `Theme.swift` (exception : le widget, qui n'a pas acces a la cible de l'app).
- Polices embarquees : Oswald et Mona Sans (OFL, licences dans `HermesClient/Fonts`), declarees par `UIAppFonts` dans `project.yml`.
- Captures sur simulateur (build Debug seulement) : `-shell.menu YES` ouvre le tiroir, `-shell.destination <lieu>` ouvre une page, `-shell.open N` rouvre la N-ieme conversation. Apres `xcodebuild test`, redemarrer le simulateur : les tests laissent l'alerte de notifications au premier plan.

- Le fil de conversation est unique : `ChatViewModel` appartient a `RootView` et est partage ; ouvrir un bot depuis Bots rouvre son Bot Chat (ou sa conversation la plus recente) dans Conversations.
- Les non-lus sont purement locaux (`ReadMarkers`, UserDefaults, jamais envoyes au Mac). Un repere absent est initialise a l'etat courant (`seed`) : l'historique existant n'est jamais compte comme non lu. Un message de l'utilisateur ou une reponse en cours de streaming ne compte pas.
- Salles : `/api/groups` reste servi par :8642 (route servie par le gateway), jamais par le proxy :8443. Une 404 = liste vide.
- Creation de groupe (feuille « Nouveau groupe », bouton dans Conversations et Salles) : `POST :8642/api/groups` avec la cle API, jamais :8443 ni `hmc_`. Corps `{client_request_id, name, members:[{profile, handle}]}`, sans `room_id` ; participants tries/dedoublonnes, 2 a 6 Bots, profils prives (Reglages) et `default` exclus des choix, nom trime (200 max, caracteres Cc/Cf retires). `client_request_id` est genere une fois par ouverture de feuille, reutilise pour un retry a l'identique (200 `idempotent` : salle existante ouverte, jamais dupliquee) et regenere si nom ou participants changent ou apres un 409 (un 400 « meme cle, corps different » du serveur actuel donne le message 400 fixe). Erreurs 400/403/409/429/reseau : messages fixes, sans echo de la saisie. Le sujet de depart part via `sendGroupMessage` apres la creation ; en cas d'echec la salle s'ouvre avec un bandeau et « Renvoyer », qui n'appelle jamais `createGroup`. Tests : `GroupCreateTests` (faux URLProtocol, route non deployee).
- Page Agents : l'etat de la passerelle vient du proxy de gestion (:8443) et n'est affiche que si le jeton de gestion est regle.
- Markdown : en plus des titres, listes et code, citations `>`, filets, listes de taches et tableaux (alignements `:--`/`:-:`/`--:`, defilement horizontal). Un bloc non ferme en streaming reste rendu tel quel.

## Nouveau groupe : membres sans cle (invariant)

- Un membre de salle est un simple nom de profil : seul l'hote (gateway) utilise une cle d'API. Ne jamais conditionner le choix d'un membre a un Bot « teste et enregistre ».
- Candidats = Bots de l'app + `GET /api/profiles` (proxy :8443, si jeton `hmc_`) ; les profils de la liste « Profils privés » (Réglages, vide par défaut) et `default` sont toujours exclus ; le serveur refuse aussi ces profils.
- Repli proxy injoignable : saisie libre d'un nom valide (`Bot.normalizedProfile`), ajoute et coche.

## Liste des conversations : pagination (invariant)

- `listSessions` suit `has_more` avec `offset` (pages de 200, plafond serveur) jusqu'a 2000 conversations ; une page unique ne suffit pas (le profil racine en a > 1000). Un `limit` < 200 reste une seule page (test de connexion).
- Les autres Bots sans cle (profil-a, profil-b…) ne sont lisibles que via `GET /api/profiles/sessions/sidebar` du proxy :8443 ; les profils prives restent exclus.

## Parite desktop (2026-12) : invariants

### Adresse et cle
- Le champ Adresse des reglages est une saisie locale : l'adresse et la cle ne sont ecrites qu'apres
  un test reussi (`AppSettings.testAndSave`). Une frappe partielle ne part jamais sur le reseau.
- `AppSettings.configuration` repasse l'adresse enregistree par `ServerAddressValidator` a chaque
  envoi : une adresse refusee (http, IP, port, chemin) n'est jamais utilisee, meme heritee.

### Historique
- L'historique n'est jamais ecrase par une lecture ratee : fichier illisible = aucune ecriture tant
  qu'une lecture n'a pas reussi ; fichier corrompu ou ampute = copie `*.corrupt-<horodatage>.json`
  d'abord (3 copies gardees) ; chaque conversation est decodee separement.
- `upsert` sans changement de contenu ne modifie ni `updatedAt` ni l'ordre.
- Ecriture JSON hors du thread principal (file serielle, coalescee, atomique,
  `completeFileProtectionUntilFirstUserAuthentication`), synchrone au passage en arriere-plan et en
  fin d'actualisation de fond. Echec expose par `lastSaveError` (bandeau a la racine).
- `conversations*.json` et les copies `corrupt-*` sont exclus des sauvegardes.
- Exports Markdown : supprimes a la fermeture de l'apercu et au lancement.

### Menu modele du chat (INVARIANT)
- Source du menu : `GET /api/model/options?include_unconfigured=false` (meme inventaire que le
  selecteur Hermes Desktop, fournisseurs authentifies par defaut), lu via `apiRoot` donc propre a
  chaque bot. Les raccourcis `/v1/models` (`model_routes`, `moa-*`) restent dans la section « Raccourcis ».
- Le choix est un couple `{provider, model}` : `hermes.modelProvider` + `hermes.model`, envoye ensemble
  (`provider` a cote de `model`) sur `/v1/runs` et `/v1/chat/completions` ; le Mac honore toujours un
  `provider` explicite.
- Repli : sans `provider` (ancienne valeur, raccourci, saisie libre des reglages) le corps n'a pas de
  cle `provider` et le Mac resout seul le modele. Choisir un raccourci ou modifier le champ « Modele »
  des reglages efface `hermes.modelProvider`.

### Runs
- Annulation avant la reponse de `startRun` : le `runID` est quand meme enregistre ; un Stop
  utilisateur arrete le run, sinon le message reste reprenable.
- Un Stop dont l'appel echoue est rejoue (premier plan, `RunMonitor`) ; l'app n'affiche pas
  « arretee » a tort. Un 401 en suivi ne clot pas un message dont le run continue.
- `RunMonitor.refresh` : l'echec d'un run n'arrete pas le traitement des autres.
- « Reessayer » renvoie les pieces jointes du message.
- Approbations : `approval.request` → encart dans le fil → `POST /v1/runs/{id}/approval`
  (`once`/`session`/`always`/`deny`) ; « toujours » demande confirmation. Clarifications :
  `POST /v1/runs/{id}/clarify`. Consigne en cours de run : `POST /v1/runs/{id}/steer`.
  La notification d'attente ne contient jamais le texte de la commande.
- Salles : chaque page d'evenements est fusionnee avant d'avancer le curseur ; les salles d'un
  hote en echec sont conservees.

### Sessions
- Un titre renomme hors ligne (`pendingTitle`) n'est pas ecrase par la synchro avant que le Mac
  l'affiche. Aucune suppression distante sans confirmation explicite ; un echec du `DELETE`
  conserve la tache. Un fork n'est jamais ajoute en double.

### Affichage et confidentialite
- Liens Markdown : `https` seulement (ou `http` vers l'hote regle), confirmation avec l'hote reel ;
  les images Markdown ne sont jamais chargees. Tout rendu passe par `MarkdownText.inline`.
- Copie : `Pasteboard.copy` (`localOnly`, expiration 120 s).
- Masque opaque (fenetre dediee) des que la scene n'est pas active.
- Code et resultats d'outils de plus de 20 000 caracteres : tronques, « Afficher tout ».
- Un etat n'est jamais porte par la couleur seule (symbole + texte).

### Widget
- Le widget lit l'instantane dans l'App Group `group.com.attilakrb.hermesclient`. Le groupe n'est
  PAS encore declare : il doit d'abord exister sur le portail developpeur (Identifiers > App Groups,
  puis l'associer aux deux App ID ; ou cocher la capacite dans Xcode connecte au compte). Ensuite,
  decommenter `properties` sous `entitlements` dans `project.yml` (xcodegen regenere les
  `.entitlements` : ne pas les editer a la main). Sans cela le widget reste vide, l'app fonctionne.
- `generatedAt` n'entre pas dans la deduplication.

### Ecrans Mac (pages Routines, Capacites, Mac)
- Modeles : le fournisseur courant est liste en premier et son modele courant en tete (`ModelOptions.visibleProviders`) ; le reste garde l'ordre du serveur. « Courant » = modele par defaut du profil vise, pas celui d'une session du desktop.
- Etat du Mac, taches planifiees (`/api/jobs`), skills, outils, modeles : API principale, sans jeton
  de gestion. Le bot vise est memorise sous `nav.more.profile` (nom de profil, jamais de secret).

### Hors de portee de l'app
- Fichiers, terminal, git, MCP, fournisseurs, configuration et sauvegardes du desktop passent par le
  dashboard local, non expose a l'iPhone. Toute ouverture = nouvel ADR + revue securite.

## Licence

Code sous licence MIT (voir `LICENSE`). Les polices embarquees Oswald et Mona Sans sont sous SIL Open Font License
(textes dans `HermesClient/Fonts`). Securite : voir `SECURITY.md`.
