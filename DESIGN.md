---
name: Hermes iOS
description: Client iPhone d'un agent Hermes personnel. Le langage de l'app desktop, à l'échelle du toucher.
colors:
  canvas-dark: "#0A0A1A"
  canvas-light: "#EDEDF0"
  stage-dark: "#07071A"
  stage-light: "#FAFAFC"
  elevated-dark: "#101024"
  elevated-light: "#FFFFFF"
  floating-dark: "#202033"
  floating-light: "#FFFFFF"
  bubble-dark: "#1C1C38"
  bubble-light: "#E4E4EF"
  ink-dark: "#F2F2F2"
  ink-light: "#0B0B24"
  brand: "#0000F2"
  on-brand: "#FFFFFF"
  brand-ink-dark: "#8585FF"
  brand-ink-light: "#0000F2"
  ok-dark: "#3FD68A"
  ok-light: "#086B36"
  caution-dark: "#F2C230"
  caution-light: "#8A4B00"
  danger-dark: "#FF8080"
  danger-light: "#B00C0C"
typography:
  wordmark:
    fontFamily: "Oswald"
    fontSize: "30px"
    fontWeight: 400
    letterSpacing: "-0.6px"
  page-title:
    fontFamily: "Oswald"
    fontSize: "28px"
    fontWeight: 400
    letterSpacing: "-0.6px"
  section-title:
    fontFamily: "Oswald"
    fontSize: "21px"
    fontWeight: 400
  body:
    fontFamily: "Mona Sans"
    fontSize: "16px"
    fontWeight: 480
  body-strong:
    fontFamily: "Mona Sans"
    fontSize: "16px"
    fontWeight: 640
  ui:
    fontFamily: "Mona Sans"
    fontSize: "15px"
    fontWeight: 500
  ui-strong:
    fontFamily: "Mona Sans"
    fontSize: "15px"
    fontWeight: 640
  meta:
    fontFamily: "Mona Sans"
    fontSize: "13px"
    fontWeight: 500
  caption:
    fontFamily: "Mona Sans"
    fontSize: "12px"
    fontWeight: 520
  label:
    fontFamily: "SF Mono"
    fontSize: "11px"
    fontWeight: 500
    letterSpacing: "0.8px"
  code:
    fontFamily: "SF Mono"
    fontSize: "callout"
    fontWeight: 400
rounded:
  chip: "5px"
  control: "9px"
  card: "13px"
  bubble: "16px"
  composer: "20px"
spacing:
  margin: "20px"
  target: "44px"
  rail: "64px"
components:
  user-bubble:
    backgroundColor: "{colors.bubble-dark}"
    textColor: "{colors.ink-dark}"
    rounded: "{rounded.bubble}"
    padding: "10px 14px"
  row-card:
    rounded: "{rounded.card}"
    padding: "10px 14px"
  primary-button:
    backgroundColor: "{colors.brand}"
    textColor: "{colors.on-brand}"
    rounded: "{rounded.control}"
    height: "{spacing.target}"
  composer:
    backgroundColor: "{colors.elevated-dark}"
    rounded: "{rounded.composer}"
    padding: "12px 16px"
---

# Hermes iOS : le desktop dans la poche

## Overview

L'app iPhone parle le langage visuel de l'app desktop Hermes : marine profond, surfaces à plat distinguées par des couches d'encre, un seul bleu de marque, Oswald pour les noms et Mona Sans pour le reste. Elle en reprend aussi la mécanique : un rail des lieux, un panneau des conversations, une scène.

Ce qui change est l'échelle. Les cibles font 44 pt, le côté gauche devient un tiroir, les pages s'empilent avec le retour par glissement d'iOS. Les composants système (listes, formulaires, feuilles, menus, verre des barres) sont habillés, pas réécrits.

Les valeurs de ce fichier sont celles du code : `HermesClient/Views/Theme.swift` (jetons), `DesignSystem.swift` (primitives), `Assets.xcassets/AccentColor`. L'app cible iOS 27 minimum, iPhone et iPad, sans dépendance externe ; les deux polices sont embarquées sous licence OFL (`HermesClient/Fonts`).

## Colors

- **Surfaces**, du plus profond au plus proche : `canvas` (rail et panneau), `stage` (fil et pages), `elevated` (zone de saisie, feuilles), `floating` (menus). `bubble` porte la demande de l'utilisateur.
- **Encre** : une seule couleur, déclinée en opacité. 100 % texte, 72 % secondaire, 62 % tertiaire (seuil AA tenu sur toutes les surfaces). En dessous, ce sont des couches : 4,5 % carte, 8 % sélection, 10 % filet, 14 % contour.
- **Bleu de marque** (`brand`) : remplit l'action principale d'un écran, les interrupteurs et le bouton d'envoi. Une seule action principale par écran. `brand-ink` (bleu éclairci en sombre) sert aux liens, à l'onglet actif et aux repères « en cours ».
- **États** : `ok`, `caution`, `danger`. Jamais décoratifs, toujours doublés d'une forme ou d'un texte.

La sélection est une couche d'encre, pas une couleur. Aucun dégradé, aucune ombre portée sur le contenu.

## Typography

- **Oswald** : le mot-symbole et les titres de page. Jamais dans le corps d'une réponse.
- **Mona Sans** (variable) : tout le texte d'interface et de conversation. Le rang passe par la graisse (480 à 640) et la taille, sur une échelle courte.
- **SF Mono** : ce qui se recopie ou se compare (code, noms d'outils, commandes, hôte d'un lien) et les étiquettes de section en capitales espacées.

Chaque rôle (`TextRole`) est rattaché à un style de texte dynamique et suit la taille choisie par l'utilisateur. Les mesures (durées, compteurs, heures) sont en chiffres tabulaires.

## Layout

- **Coquille** (`RootView`) : rail de 64 pt (Chat, Agents, Salles, Routines, Capacités, Kanban, Mac ; Réglages en bas) + panneau des conversations, puis la scène.
  - iPhone : le côté gauche est un tiroir. Il s'ouvre par le bouton de la bande ou en glissant depuis le bord gauche de la conversation, et se ferme en touchant la scène ou en glissant.
  - iPad large : le côté gauche est ancré, sans bouton de menu.
- La conversation reste montée quand on visite une page : y revenir ne perd ni le brouillon ni la position.
- Les réglages sont une tâche courte : une feuille, pas un lieu.
- Marge de page : 20 pt. Une réponse occupe toute la largeur ; la demande de l'utilisateur est une bulle à droite.
- Les pages regroupent leurs lignes en une carte par section, sous une étiquette. Jamais de carte dans une carte.

## Elevation & Depth

Le contenu est à plat. La profondeur vient de l'ordre des surfaces et des couches d'encre. Le verre liquide du système reste réservé aux barres de navigation. Le tiroir assombrit la scène à 50 %.

## Shapes

- **Repère d'état** : la forme porte l'état, la couleur le confirme.

| État | Symbole | Couleur |
|---|---|---|
| Terminée | `circle.fill` | ok |
| En cours | `circle.dotted`, en rotation | brand-ink |
| Échec | `circle.slash` | danger |
| Interrompue | `circle.lefthalf.filled` | caution |
| Rien d'envoyé | `circle` | encre tertiaire |

- **Filet** : un pixel physique, encre à 10 %.
- Rayons : 5 (pastille), 9 (contrôle), 13 (carte), 16 (bulle), 20 (saisie).

## Components

Une primitive par besoin, dans `DesignSystem.swift` ; le style vit dans la primitive, pas au site d'appel.

- Page : `PageHeader`, `SectionLabel`, `PageTabs`, `.stagePage()`, `.flatRow()`, `.cardRow()`.
- Lignes : `RowCard`, `CardRow`, `AgentTile`, `StatusChip`, `CountBadge`.
- Actions : styles `.primaryAction`, `.secondaryAction`, `.chrome`.
- Saisie et retours : `SearchField`, `EmptyState`, `NoticeStrip`.
- Repères : `StateMark`, `Rule`, `TaskFormat` (`Theme.swift`).
- Coquille : `ShellDestination`, `ShellMenuButton`, `.shellBand()`, `@Environment(\.shell)`.

## Do's and Don'ts

- Aucune couleur ni police littérale hors de `Theme.swift`. Exception : le widget, qui recopie les quelques couleurs dont il a besoin avec un renvoi.
- Une seule action remplie de bleu par écran.
- Jamais d'état porté par la couleur seule.
- Un numéro de tâche est attribué une fois et n'est jamais réutilisé, même après suppression.
- Une durée affichée est une durée mesurée. Si elle n'a pas été mesurée (tâche fermée par iOS), on n'affiche rien.
- Respecter la réduction des animations : le tiroir s'ouvre sans transition, le repère « en cours » ne tourne plus.
- Un message d'erreur ou un état vide dit la cause et ce qu'il faut faire.
- Les libellés sont en français avec accents, et passent par `Text` pour rester traduisibles.
- Le glissement depuis le bord gauche n'ouvre le tiroir que sur la conversation : dans une page empilée, il reste le retour d'iOS.
