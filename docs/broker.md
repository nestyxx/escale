# Broker : échange d'un code à 6 chiffres contre une session

Le broker est un petit service HTTPS qui permet au client de ne saisir **que 6 chiffres**. Il détient les secrets (accès à l'API Headscale) : le client n'en a aucun. Escale 0.3.0 contient le **client** de ce contrat ; l'implémentation de référence est un workflow n8n (voir « Implémentation » plus bas).

## Acteurs
| Acteur | Rôle |
|---|---|
| Technicien (skill Claude Code `/support-code`, ou script) | demande la création d'un code ; s'authentifie auprès du broker par un jeton secret |
| Broker | crée la clé de pré-autorisation Headscale, génère le code, le stocke 15 min, l'échange une seule fois |
| Client (Escale.exe) | envoie le code, reçoit la clé de pré-autorisation, l'adresse du serveur Headscale et la clé publique SSH de la session |
| API Headscale | fournit les clés de pré-autorisation (clé d'API d'administration, utilisateur « broker », étiquette `tag:support-client`) |

## Endpoints
Base : `https://<votre-broker>/escale` (HTTPS obligatoire ; Escale refuse HTTP).

### `POST /create` (technicien, authentifié)
En-tête : `Authorization: Bearer <jeton technicien>` (secret, jamais dans le dépôt).

Corps : `{ "sshPublicKey": "ssh-ed25519 AAAA…", "maxMinutes": 120 }`
La clé publique est celle de la session (paire jetable créée par le skill, la clé privée ne quitte pas le poste technicien).

Réponse `200` : `{ "code": "482913", "expiresInSeconds": 900 }`

Actions du broker : génère un code aléatoire à 6 chiffres (CSPRNG) non déjà actif ; stocke `{code, sshPublicKey, maxMinutes, expiresAt}` pendant 15 min. **Aucune clé Headscale n'est stockée** : elle est créée à l'échange, au dernier moment.

### `POST /redeem` (client, anonyme)
Corps : `{ "code": "482913", "host": "DESKTOP-ABC123", "user": "AzureAD\Jean" }` (`host` : nom du PC, `[A-Za-z0-9-]`, pour l'audit ; `user` : forme exacte du login SSH du compte Windows qui lance Escale — nom court pour un compte local, `DOMAINE\nom` pour un domaine ou AzureAD ; caractères filtrés ; le technicien l'utilise tel quel avec `ssh -l`).

Réponse `200` : `{ "authKey": "hskey-auth-…", "login_server": "https://<votre-headscale>", "sshPublicKey": "ssh-ed25519 AAAA…", "maxMinutes": 120 }` (`login_server` est obligatoire : le client le passe à `tailscale up --login-server`, il n'est jamais écrit dans le dépôt)
Le code est **supprimé dès l'échange** (usage unique). Au même moment, le broker crée via l'API Headscale une clé de pré-autorisation **à usage unique, éphémère, avec l'étiquette `tag:support-client`, valable 5 min**, et la renvoie. À la fin de session, le client fait `tailscale logout` : le nœud éphémère disparaît tout de suite (sinon après 30 minutes d'inactivité).

Le poste du client s'appelle sur le réseau **`escale-<code>`** (Headscale ajoute un suffixe en cas de doublon : préférer l'adresse 100.64.x.x) : le technicien, qui connaît le code, n'a rien d'autre à demander au client.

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
- La clé de pré-autorisation n'est **jamais** journalisée, ni dans le broker ni dans Escale.
- Le jeton technicien et la clé d'API Headscale (clé d'administration complète : expiration 90 jours, rotation notée) sont stockés dans le coffre d'identifiants du broker, jamais dans ce dépôt.
- La politique Headscale (`headscale-policy.hujson`) reste la barrière principale : même une clé interceptée ne donne que l'étiquette `tag:support-client`, qui ne peut rien initier.

## Implémentation de référence : n8n
Un seul workflow n8n (« Escale - Broker (code à 6 chiffres) ») avec trois webhooks (`create` et `status` : authentification par en-tête ; `redeem` : anonyme) et des nœuds *Code* qui gardent l'état (codes, essais par IP, audit des 200 derniers échanges, sessions) dans les *static data* du workflow (le workflow doit être **publié** pour que l'état persiste). Identifiants à créer dans n8n : « Escale - jeton technicien » (Header Auth : `Authorization: Bearer <jeton>`) et « Escale - Headscale API » (Header Auth : `Authorization: Bearer <clé d'API Headscale>`). Création de la clé, au moment de l'échange : `POST https://<votre-headscale>/api/v1/preauthkey` avec le corps `{ user, reusable:false, ephemeral:true, expiration:<maintenant + 5 min>, aclTags:["tag:support-client"] }` ; la clé est dans `preAuthKey.key` de la réponse.
Exposer uniquement ces deux chemins (reverse proxy) ; ne pas exposer le reste de l'instance.

## Configurer Escale
À la compilation : `ESCALE_BROKER_URL=https://<votre-broker>/escale`. À l'exécution (test) : `Escale.exe --broker-url https://…/escale`.
Sans broker, Escale accepte aussi directement une clé de pré-autorisation (`hskey-auth-…`) collée à la place des 6 chiffres, avec `--login-server https://<votre-headscale>` et la clé publique SSH intégrée à l'exe (`escale.pub`).
