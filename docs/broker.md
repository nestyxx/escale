# Broker : échange d'un code à 6 chiffres contre une session

Le broker est un petit service HTTPS qui permet au client de ne saisir **que 6 chiffres**. Il détient les secrets (accès à l'API Tailscale) : le client n'en a aucun. Escale 0.3.0 contient le **client** de ce contrat ; l'implémentation de référence est un workflow n8n (voir « Implémentation » plus bas).

## Acteurs
| Acteur | Rôle |
|---|---|
| Technicien (skill Claude Code `/support-code`, ou script) | demande la création d'un code ; s'authentifie auprès du broker par un jeton secret |
| Broker | crée la clé d'auth Tailscale, génère le code, le stocke 15 min, l'échange une seule fois |
| Client (Escale.exe) | envoie le code, reçoit la clé Tailscale et la clé publique SSH de la session |
| API Tailscale | fournit les clés d'auth (OAuth client avec le droit *Auth Keys : write* et le tag `tag:support-client`) |

## Endpoints
Base : `https://<votre-broker>/escale` (HTTPS obligatoire ; Escale refuse HTTP).

### `POST /create` (technicien, authentifié)
En-tête : `Authorization: Bearer <jeton technicien>` (secret, jamais dans le dépôt).

Corps : `{ "sshPublicKey": "ssh-ed25519 AAAA…", "maxMinutes": 120 }`
La clé publique est celle de la session (paire jetable créée par le skill, la clé privée ne quitte pas le poste technicien).

Réponse `200` : `{ "code": "482913", "expiresInSeconds": 900 }`

Actions du broker : génère un code aléatoire à 6 chiffres (CSPRNG) non déjà actif ; stocke `{code, sshPublicKey, maxMinutes, expiresAt}` pendant 15 min. **Aucune clé Tailscale n'est stockée** : elle est créée à l'échange, au dernier moment.

### `POST /redeem` (client, anonyme)
Corps : `{ "code": "482913", "host": "DESKTOP-ABC123", "user": "AzureAD\Jean" }` (`host` : nom du PC, `[A-Za-z0-9-]`, pour l'audit ; `user` : forme exacte du login SSH du compte Windows qui lance Escale — nom court pour un compte local, `DOMAINE\nom` pour un domaine ou AzureAD ; caractères filtrés ; le technicien l'utilise tel quel avec `ssh -l`).

Réponse `200` : `{ "authKey": "tskey-auth-…", "sshPublicKey": "ssh-ed25519 AAAA…", "maxMinutes": 120 }`
Le code est **supprimé dès l'échange** (usage unique). Au même moment, le broker crée via l'API Tailscale une clé d'auth **à usage unique, éphémère, pré-approuvée, avec le tag `tag:support-client`, valable 5 min**, et la renvoie.

Le poste du client s'appelle sur le tailnet **`escale-<code>`** : le technicien, qui connaît le code, n'a rien d'autre à demander au client.

### `POST /status` (technicien, authentifié)
Corps : `{ "code": "482913" }`. Réponse : `{ "state": "waiting" }` (code créé, pas encore utilisé), `{ "state": "connected", "user": "AzureAD\Jean", "computer": "escale-482913" }` ou `{ "state": "unknown" }`. Sert au skill à attendre la validation du client et à connaître le compte SSH.

### `POST /progress` (client Escale ≥ 1.4, anonyme, facultatif)
Corps : `{ "code": "482913", "etape": "Connexion au réseau sécurisé Arobase…", "erreur": "" }` (texte filtré, 200 caractères). Le broker retient la dernière étape et la dernière erreur du code et les ajoute à la réponse de `/status` (`etape`, `erreur`). Rétrocompatible : un broker sans cette route répond 404, ignoré par le client ; un `/status` sans ces champs reste lisible par le skill. Route en service dans le workflow n8n depuis le 2026-12-06 (webhook anonyme, codes connus seulement ; `/status` renvoie `login`, `etape`, `erreur`).

| Code | Sens | Message affiché au client |
|---|---|---|
| 404 | code inconnu ou expiré | « Code inconnu ou expiré. Redemandez un code au technicien. » |
| 409 | code déjà utilisé | « Ce code a déjà été utilisé… » |
| 429 | trop d'essais | « Trop d'essais. Patientez quelques minutes. » |

## Exigences de sécurité
- Un code à 6 chiffres est faible seul : il est protégé par **expiration courte (15 min)**, **usage unique**, **limitation d'essais** (par IP : 5 échecs puis blocage 15 min ; global : alerte au-delà de N échecs/heure) et **audit** (horodatage, IP, nom du PC, résultat ; jamais la clé ni le code complet dans les journaux).
- La clé d'auth n'est **jamais** journalisée, ni dans le broker ni dans Escale.
- Le jeton technicien et les identifiants OAuth Tailscale sont stockés dans le coffre d'identifiants du broker, jamais dans ce dépôt.
- L'ACL Tailscale (`tailscale-acl.hujson`) reste la barrière principale : même une clé interceptée ne donne que le tag `tag:support-client`, qui ne peut rien initier.

## Implémentation de référence : n8n
Un seul workflow n8n (« Escale - Broker (code à 6 chiffres) ») avec trois webhooks (`create` et `status` : authentification par en-tête ; `redeem` : anonyme) et des nœuds *Code* qui gardent l'état (codes, essais par IP, audit des 200 derniers échanges, sessions) dans les *static data* du workflow (le workflow doit être **publié** pour que l'état persiste). Identifiants à créer dans n8n : « Escale - jeton technicien » (Header Auth : `Authorization: Bearer <jeton>`) et « Escale - Tailscale OAuth » (OAuth2 API, grant *Client Credentials*, URL du jeton `https://api.tailscale.com/api/v2/oauth/token`, envoi des identifiants dans le corps). Création de la clé d'auth, au moment de l'échange : `POST https://api.tailscale.com/api/v2/tailnet/-/keys` avec un jeton OAuth (client credentials), capacités `devices.create` : `reusable:false`, `ephemeral:true`, `preauthorized:true`, `tags:["tag:support-client"]`, `expirySeconds:300`.
Exposer uniquement ces deux chemins (reverse proxy) ; ne pas exposer le reste de l'instance.

## Configurer Escale
À la compilation : `ESCALE_BROKER_URL=https://<votre-broker>/escale`. À l'exécution (test) : `Escale.exe --broker-url https://…/escale`.
Sans broker, Escale accepte aussi directement une clé d'auth Tailscale (`tskey-auth-…`) collée à la place des 6 chiffres, avec la clé publique SSH intégrée à l'exe (`escale.pub`).
