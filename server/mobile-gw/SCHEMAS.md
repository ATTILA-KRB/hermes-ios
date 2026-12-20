# hermes-mobile-gw — schémas JSON (projetés, valeurs fictives)

Structure observée avec Hermes 0.23.5 à travers le proxy `127.0.0.1:9121` (réponses **après** projection A5). Tous les noms, identifiants, montants et horodatages ci-dessous sont fictifs.
Types = union observée sur tous les éléments ; échantillon = 1er élément, textes libres remplacés par `<texte>`.
Tous les champs sont optionnels côté client (décodage tolérant, ADR § Contrat client).

## `GET /api/health`

Schéma :
```json
{
 "ok": "bool",
 "version": "string",
 "displayVersion": "string"
}
```
Échantillon :
```json
{
 "ok": true,
 "version": "0.23.5",
 "displayVersion": "0.23.5"
}
```

## `GET /api/profiles`

Schéma :
```json
{
 "profiles": [
  {
   "name": "string",
   "is_default": "bool",
   "model": "string",
   "provider": "string",
   "skill_count": "int",
   "gateway_running": "bool",
   "description": "string",
   "display_name": "string",
   "bot_title": "string",
   "has_alias": "bool"
  }
 ]
}
```
Échantillon :
```json
{
 "profiles": [
  {
   "name": "main",
   "is_default": true,
   "model": "modele-exemple",
   "provider": "fournisseur-exemple",
   "skill_count": 0,
   "gateway_running": true,
   "description": "<texte>",
   "display_name": "<texte>",
   "bot_title": "<texte>",
   "has_alias": false
  }
 ]
}
```

## `GET /api/profiles/active`

Schéma :
```json
{
 "active": "string",
 "current": "string"
}
```
Échantillon :
```json
{
 "active": "main",
 "current": "main"
}
```

## `GET /api/profiles/sessions/sidebar`

Schéma :
```json
{
 "recents": {
  "sessions": [
   {
    "id": "string",
    "source": "string",
    "display_name": "null",
    "title": "null|string",
    "model": "string",
    "profile_name": "string",
    "parent_session_id": "null",
    "chat_type": "string",
    "started_at": "number",
    "ended_at": "null|number",
    "end_reason": "null|string",
    "last_activity_at": "null|number",
    "last_activity_description": "null|string",
    "message_count": "int",
    "estimated_cost_usd": "null|number"
   }
  ],
  "profiles_usage": {
   "main": {
    "cost_usd": 12.5
   },
   "profil-a": {
    "cost_usd": 1.0
   },
   "profil-b": {
    "cost_usd": 0.0
   }
  },
  "profiles_truncated": {
   "main": true,
   "profil-a": false,
   "profil-b": false
  }
 },
 "cron": {
  "sessions": [
   {
    "id": "string",
    "source": "string",
    "display_name": "null",
    "title": "null|string",
    "model": "string",
    "profile_name": "string",
    "parent_session_id": "null",
    "chat_type": "null",
    "started_at": "number",
    "ended_at": "null|number",
    "end_reason": "null|string",
    "last_activity_at": "null|number",
    "last_activity_description": "null|string",
    "message_count": "int",
    "estimated_cost_usd": "null|number"
   }
  ]
 },
 "messaging": {
  "sessions": [
   {
    "id": "string",
    "source": "string",
    "display_name": "null",
    "title": "null|string",
    "model": "null|string",
    "profile_name": "null|string",
    "parent_session_id": "null",
    "chat_type": "string",
    "started_at": "number",
    "ended_at": "null|number",
    "end_reason": "null|string",
    "last_activity_at": "null|number",
    "last_activity_description": "null|string",
    "message_count": "int",
    "estimated_cost_usd": "null|number"
   }
  ],
  "total": "int"
 }
}
```
Échantillon :
```json
{
 "recents": {
  "sessions": [
   {
    "id": "local-0000000000000001",
    "source": "kanban",
    "display_name": null,
    "title": "<texte>",
    "model": "modele-exemple",
    "profile_name": "main",
    "parent_session_id": null,
    "chat_type": "dm",
    "started_at": 1790000000.5,
    "ended_at": null,
    "end_reason": null,
    "last_activity_at": 1790000000.5,
    "last_activity_description": "<texte>",
    "message_count": 24,
    "estimated_cost_usd": 0.5
   }
  ],
  "profiles_usage": {
   "main": {
    "cost_usd": 12.5
   },
   "profil-a": {
    "cost_usd": 1.0
   },
   "profil-b": {
    "cost_usd": 0.0
   }
  },
  "profiles_truncated": {
   "main": true,
   "profil-a": false,
   "profil-b": false
  }
 },
 "cron": {
  "sessions": [
   {
    "id": "cron_000000000000_20260101_000000",
    "source": "cron",
    "display_name": null,
    "title": "<texte>",
    "model": "modele-exemple",
    "profile_name": "main",
    "parent_session_id": null,
    "chat_type": null,
    "started_at": 1790000000.5,
    "ended_at": 1790000000.5,
    "end_reason": "cron_complete",
    "last_activity_at": null,
    "last_activity_description": null,
    "message_count": 2,
    "estimated_cost_usd": 0.5
   }
  ]
 },
 "messaging": {
  "sessions": [
   {
    "id": "local-0000000000000001",
    "source": "kanban",
    "display_name": null,
    "title": "<texte>",
    "model": "modele-exemple",
    "profile_name": "main",
    "parent_session_id": null,
    "chat_type": "dm",
    "started_at": 1790000000.5,
    "ended_at": null,
    "end_reason": null,
    "last_activity_at": 1790000000.5,
    "last_activity_description": "<texte>",
    "message_count": 24,
    "estimated_cost_usd": 0.5
   }
  ],
  "total": 100
 }
}
```

## `GET /api/skills`

Schéma :
```json
[
 {
  "name": "string",
  "description": "string",
  "category": "null|string",
  "enabled": "bool",
  "locked": "bool",
  "usage": "int",
  "provenance": "string"
 }
]
```
Échantillon :
```json
[
 {
  "name": "exemple-skill",
  "description": "<texte>",
  "category": "exemple",
  "enabled": true,
  "locked": false,
  "usage": 7,
  "provenance": "bundled"
 }
]
```

## `GET /api/plugins/kanban/boards`

Schéma :
```json
{
 "boards": [
  {
   "slug": "string",
   "name": "string",
   "description": "string",
   "icon": "string",
   "color": "string",
   "archived": "bool",
   "is_current": "bool",
   "counts": {
    "done": "int",
    "running": "int",
    "todo": "int"
   },
   "total": "int"
  }
 ],
 "current": "string"
}
```
Échantillon :
```json
{
 "boards": [
  {
   "slug": "default",
   "name": "Default",
   "description": "<texte>",
   "icon": "",
   "color": "",
   "archived": false,
   "is_current": true,
   "counts": {
    "done": 2,
    "running": 1,
    "todo": 4
   },
   "total": 7
  }
 ],
 "current": "default"
}
```

## `GET /api/plugins/kanban/board?board=equipe`

Schéma :
```json
{
 "columns": [
  {
   "name": "string",
   "tasks": []
  }
 ],
 "assignees": [
  "string"
 ],
 "tenants": [],
 "latest_event_id": "int",
 "now": "int"
}
```
Échantillon :
```json
{
 "columns": [
  {
   "name": "triage",
   "tasks": []
  }
 ],
 "assignees": [
  "profil-a"
 ],
 "tenants": [],
 "latest_event_id": 484,
 "now": 1790000438
}
```

## `GET /api/plugins/kanban/tasks/t_00000001`

Schéma :
```json
{
 "task": {
  "id": "string",
  "title": "string",
  "assignee": "string",
  "status": "string",
  "priority": "int",
  "created_by": "string",
  "created_at": "int",
  "started_at": "int",
  "completed_at": "null",
  "tenant": "null",
  "latest_summary": "null",
  "block_kind": "null",
  "age": {
   "created_age_seconds": "int",
   "started_age_seconds": "int",
   "time_to_complete_seconds": "null"
  },
  "body": "string",
  "result": "null",
  "current_run_id": "int",
  "goal_mode": "bool",
  "completion_contract": "string"
 },
 "comments": [
  {
   "id": "int",
   "author": "string",
   "body": "string",
   "created_at": "int"
  }
 ]
}
```
Échantillon :
```json
{
 "task": {
  "id": "t_00000001",
  "title": "<texte>",
  "assignee": "main",
  "status": "running",
  "priority": 0,
  "created_by": "profil-a",
  "created_at": 1790000588,
  "started_at": 1790000626,
  "completed_at": null,
  "tenant": null,
  "latest_summary": null,
  "block_kind": null,
  "age": {
   "created_age_seconds": 850,
   "started_age_seconds": 812,
   "time_to_complete_seconds": null
  },
  "body": "<texte>",
  "result": null,
  "current_run_id": 3,
  "goal_mode": false,
  "completion_contract": "local-only"
 },
 "comments": [
  {
   "id": 4,
   "author": "profil-a",
   "body": "<texte>",
   "created_at": 1790000877
  }
 ]
}
```

## `GET /api/plugins/kanban/assignees`

Schéma :
```json
{
 "assignees": [
  {
   "name": "string",
   "on_disk": "bool",
   "counts": {
    "done": "int"
   }
  }
 ]
}
```
Échantillon :
```json
{
 "assignees": [
  {
   "name": "profil-a",
   "on_disk": true,
   "counts": {
    "done": 1
   }
  }
 ]
}
```

## `GET /api/plugins/kanban/stats`

Schéma :
```json
{
 "by_status": {
  "done": "int",
  "running": "int",
  "todo": "int"
 },
 "by_assignee": {
  "main": {
   "done": "int"
  },
  "profil-a": {
   "done": "int",
   "todo": "int"
  },
  "profil-b": {
   "running": "int"
  }
 },
 "oldest_ready_age_seconds": "null",
 "now": "int"
}
```
Échantillon :
```json
{
 "by_status": {
  "done": 2,
  "running": 1,
  "todo": 4
 },
 "by_assignee": {
  "main": {
   "done": 1
  },
  "profil-a": {
   "done": 1,
   "todo": 4
  },
  "profil-b": {
   "running": 1
  }
 },
 "oldest_ready_age_seconds": null,
 "now": 1790000438
}
```

## Erreurs (toutes routes)

Corps unique `{"error": "<code>"}` : `unauthorized` (401), `forbidden` (403), `not_found` (404),
`method_not_allowed` (405), `payload_too_large` (413), `misdirected_request` (421), `rate_limited` (429, `Retry-After`),
`upstream_error` (502), `unavailable` (503). Aucune autre information.
