# Carte des concepts — tornado-ruby-sdk

Une ligne par concept du SDK Ruby de l'API publique TornadoAPI. Tous les SDK partagent ces concepts ; seuls les fichiers changent. Petit dépôt : la carte tient en deux fichiers, sans dossier de
fiches. Le code reste la référence ; chaque ligne cite `chemin:ligne`. L'entrée du
dépôt reste [README.md](../README.md).

## Selon la question

| Question | Aller à |
|---|---|
| Qu'est-ce que X ? | la ligne ci-dessous, puis la source citée |
| Ce nom désigne deux choses ? Quel chemin est encore actif ? | [CONTEXT.md](CONTEXT.md) |
| Que touche un changement de X ? | la source citée et ses appelants ; si la question revient, écrire une fiche (voir Règles) |

## Concepts

Relevés sur `main` le 2026-12-05. Univers : `live` actif, `leftover` résiduel, `ghost` non branché.

| Concept | Ce que c'est | Univers | Source |
|---|---|---|---|
| client | Point d'entrée : clé API, URL de base, délais | live | `lib/tornadoapi/client.rb:21`, `:113` |
| create-job | Création d'un job et ses options (format, résolution, découpe, live, destination) | live | `lib/tornadoapi/client.rb:161`, `lib/tornadoapi/models.rb:208` |
| job | Job renvoyé par l'API, avec son statut et ses fichiers | live | `lib/tornadoapi/models.rb:64`, `lib/tornadoapi/client.rb:170` |
| job-status | Statuts d'un job et statuts terminaux | live | `lib/tornadoapi/models.rb:5`, `:20` |
| wait | Attente d'un job ou d'un lot jusqu'à un statut terminal | live | `lib/tornadoapi/client.rb:259`, `:317`, `:557` |
| bulk | Création de plusieurs jobs en une requête | live | `lib/tornadoapi/client.rb:277`, `lib/tornadoapi/models.rb:235` |
| batch | Lot : lecture, renommage, démarrage | live | `lib/tornadoapi/client.rb:288`, `:297`, `:305`, `lib/tornadoapi/models.rb:280` |
| metadata | Métadonnées d'une URL, Short YouTube, vidéo d'émission Spotify | live | `lib/tornadoapi/client.rb:329`, `:336`, `:345`, `lib/tornadoapi/models.rb:345` |
| usage | Consommation du compte | live | `lib/tornadoapi/client.rb:352`, `lib/tornadoapi/models.rb:403` |
| storage | Destination de stockage portée par le job ou par le compte | live | `lib/tornadoapi/storage.rb:17` |
| errors | Hiérarchie des erreurs par statut HTTP | live | `lib/tornadoapi/errors.rb:5`, `:53`, `:127` |
| retry | Nouvelles tentatives sur 429 et 5xx | live | `lib/tornadoapi/client.rb:513`, `:525` |
| webhook | Vérification et lecture des webhooks | live | `lib/tornadoapi/webhook.rb:112`, `:123`, `:154`, `:184` |

## Règles

- Quand un concept demande plus qu'une ligne, créer `objects/<slug>.md` à partir du
  modèle de TornadoAPI (`internal-docs/map/_templates/object.md`) et lier la ligne.
- Ce fichier est la source ; `AGENTS.md` en est la copie générée par
  `python3 ../TornadoAPI/scripts/sync_map_entry.py --map-dir map`
  (depuis la racine du dépôt). Ne jamais éditer `AGENTS.md` à la main.
