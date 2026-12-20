# Spec UI gestion (Bots, Kanban, Skills, appairage), ADR-0001 rév. 2

Spécification ; certaines parties ne sont pas encore implémentées.

Direction DESIGN.md inchangée : filets, aucun avatar/carte/bulle, une teinte, état = forme + libellé, verre seulement pour ce qui flotte.

## TabBar (iOS 27, `TabView`, 4 onglets)
Conversations (`text.bubble`) · Bots (`square.grid.2x2`) · Salles (`person.2`, servies par :8642) · Plus (`ellipsis`).
- Badge système sur Bots = total non-lus ; pas de badge sur Plus.
- Plus (List) : Kanban, Skills (masqués si capacité absente), Historique des tâches, Réglages. Kanban/Skills y vivent pour tenir 4 onglets.

## Bots (liste = `/api/profiles`)
- Ligne : `StateMark` (11 pt de padding vertical, min 44 pt) · nom (`subheadline` 600) + profil en SF Mono secondaire · ligne 2 : libellé d'état · activité · non-lus en chiffres tabulaires teinte, à droite, + chevron.
- États : En ligne `circle.fill` teinte · Au travail `circle.dotted` (rotation, figée en réduction d'animations) · Hors ligne `circle` secondaire · Échec `circle.slash` rouge.
- Ligne de synthèse sous la recherche (« 2 au travail · 4 en ligne »). `searchable` natif.
- VoiceOver ligne : « Main, en ligne, 3 non lus ».
- Détail Bot : poussé depuis la ligne, **sans requête dédiée** ; champs du profil seulement (nom, modèle, skills, activité), champ absent = masqué. Action : ouvrir la conversation.

## Kanban (lecture seule v1)
- Une colonne par page : puces défilantes (Triage, À faire, Prêt, En cours, Revue, Bloqué, Terminé + compteur) liées à un `TabView(.page)` ; ouverture par défaut sur « En cours ». Sélecteur de board en barre de navigation (menu).
- Ligne tâche : repère · identifiant de tâche mono + priorité · titre 2 lignes max · assigné en mono. Tap = feuille détail (medium/large) : titre, état, assigné, priorité, parent/enfants. Aucun bouton d'écriture ; commentaires affichés en lecture (champ `comments` de `GET /tasks/{id}`), journal hors liste blanche.
- Pull-to-refresh ; « mis à jour HH:MM » en pied.

## Skills (`/api/skills`)
Liste groupée par catégorie (en-têtes de section + compteur), recherche, nom mono, description 1 ligne, état Activé (teinte) / Désactivé (secondaire), toujours en texte. Pas de détail ni contenu.

## Appairage jeton (Réglages › Gestion › Jeton de gestion)
- Section « Gestion » dans Réglages sous Serveur. Non appairé : ligne « Appairer » → feuille : explication, commande `hermes-mobile-gw token issue --label iphone` (bloc code + Copier), champ adresse (préremplie `https://<machine>.<tailnet>.ts.net:8443`, ADR-0001 rév. 2), champ jeton `SecureField` mono + « Coller », bouton `glassProminent` « Appairer », note Trousseau (WhenUnlockedThisDeviceOnly, lecture seule).
- Appairé : état, jeton tronqué `hmc_…a9f2`, dernier accès, Tester, « Oublier ce jeton » (rouge, alerte de confirmation ; la révocation serveur reste côté Mac).
- Bandeau d'invitation à la 1re ouverture de Bots si aucun jeton.

## États et pannes
| Cas | Comportement |
|---|---|
| 404 / capacité non déclarée | Écran masqué (ligne Kanban/Skills absente de Plus), aucun message ; réévalué au prochain contrôle des capacités. Bots retombe sur les Bots saisis à la main. |
| Mac injoignable | **Non bloquant** : bandeau fin (⊘ + cause + « Réessayer ») au-dessus du cache ; plein écran seulement sans cache. |
| 401/403 | « Jeton refusé » + « Appairer à nouveau » (ouvre la feuille). |
| 429 | Message neutre, réessai automatique après `Retry-After`. |
| Vide | Symbole `circle`, titre, cause + action. |
| Chargement | Lignes squelette (fixes en réduction d'animations). |

Messages : cause + action, FR avec accents, via `Text`. Texte dynamique : les lignes passent à 2 lignes en AX ; non-lus et état jamais tronqués.
