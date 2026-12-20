# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Users

Un utilisateur technique qui pilote son agent Hermes depuis l'iPhone. Il pilote depuis son iPhone l'agent Hermes qui tourne sur son Mac : il lance une tâche, pose le téléphone, puis revient voir le résultat. Souvent en déplacement, sur un réseau différent de celui du Mac.

Publication à d'autres utilisateurs d'Hermes : possible plus tard, non décidée.

## Product Purpose

Client iPhone natif d'un agent Hermes personnel. L'app envoie une demande à l'agent, montre en direct ce qu'il fait (outils appelés, étapes) et restitue sa réponse. Réussite : lancer une tâche en quelques secondes et savoir, d'un coup d'œil au retour, si elle est finie et ce qu'elle a produit.

## Positioning

L'interlocuteur n'est pas un modèle de discussion hébergé : c'est l'agent de l'utilisateur, sur sa propre machine, avec ses fichiers et ses outils. L'app montre un travail en cours sur le Mac, pas seulement un texte qui s'écrit.

## Operating Context

- Serveur : API d'Hermes (`/v1/runs` et son flux d'événements, `/api/sessions`, `/api/jobs`, `/v1/models`), sur le Mac de l'utilisateur.
- Accès : URL HTTPS privée fournie par Tailscale ; le Mac doit être allumé.
- Les réponses durent de quelques secondes à plusieurs minutes quand l'agent enchaîne des outils.
- Une réponse contient du texte, des listes, des titres et des blocs de code.
- Le serveur expose plusieurs « modèles » (13 aujourd'hui), dont des profils d'agent et des préréglages à plusieurs modèles.

## Capabilities and Constraints

Fonctions en place :
- conversation en flux, arrêt d'une réponse, nouvelle conversation ;
- progression des outils sous chaque réponse (événements `hermes.tool.progress`) ;
- rendu des titres, listes et blocs de code, copie d'un bloc ou d'une réponse ;
- historique chiffré sur l'appareil, réouverture et suppression ;
- choix du modèle parmi ceux du serveur ;
- réglages : adresse du serveur, clé API (Keychain), test de connexion.

Contraintes :
- iOS 27 minimum, iPhone et iPad, SwiftUI, aucune dépendance externe ;
- textes en français aujourd'hui, à garder traduisibles en anglais ;
- iOS suspend l'app en arrière-plan : la tâche continue sur le Mac ; l'app reprend le flux par `runID` au retour et une notification signale la fin ou une approbation en attente.

Non décidé :
- suivi d'une tâche hors de l'app : notification locale à la fin ou quand une approbation attend (actualisation de fond iOS, sans push serveur) ;
- pièces jointes : images et fichiers texte ; PDF et Office non pris en charge ; dictée : clavier système ;
- iPad.

## Brand Commitments

Nom de l'app : « Hermes » (nom de l'agent). L'identité visuelle est celle de l'app desktop Hermes (marine, bleu de marque, Oswald et Mona Sans), décrite dans `DESIGN.md`. Aucune icône d'app propre n'existe encore.

Un futur nom public devra fonctionner en français et en anglais.

## Evidence on Hand

- Conversations réelles de test avec outils, listes et blocs de code .
- Liste réelle des modèles du serveur.
- Aucun utilisateur tiers, aucun témoignage, aucune mesure d'usage : ne rien inventer.

## Product Principles

1. L'état de l'agent se lit d'un coup d'œil : en attente, au travail, fini, en échec.
2. Le résultat prime sur la conversation : on revient pour lire une réponse, pas pour relire un fil.
3. Ce que fait l'agent sur la machine reste visible et vérifiable, sans encombrer la lecture.
4. Une panne de connexion dit sa cause et ce qu'il faut faire.
5. Les comportements d'iOS que l'utilisateur connaît déjà ne sont pas réinventés.

## Accessibility & Inclusion

Tailles de texte dynamiques, VoiceOver et réduction des animations respectés. Aucun besoin particulier établi au-delà.
