<p align="center"><img src="branding/icone.svg" alt="Escale" width="112" height="112"></p>

<h1 align="center">Escale</h1>

<p align="center"><strong>Support à distance éphémère pour Windows 11 : le client tape un code à 6 chiffres, un technicien se connecte en SSH par un réseau privé (Headscale), voit tout ce qu'il fait, et tout est supprimé à la fin.</strong></p>

<p align="center">
  <a href="https://github.com/nestyxx/escale/releases/latest"><img alt="Dernière version" src="https://img.shields.io/github/v/release/nestyxx/escale?label=version&color=E8543F"></a>
  <img alt="Windows 11" src="https://img.shields.io/badge/Windows-11-E8543F">
  <img alt="Exécutable signé" src="https://img.shields.io/badge/ex%C3%A9cutable-sign%C3%A9-E8543F">
  <a href="https://ko-fi.com/nestyx"><img alt="Offrir un café sur Ko-fi" src="https://img.shields.io/badge/Ko--fi-offrir%20un%20caf%C3%A9-ff5e5b?logo=kofi&logoColor=white"></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/captures/session-active-sombre.png">
    <img alt="Fenêtre Escale : voyant Connecté, code de session, et à droite les commandes du technicien avec leurs résultats" src="docs/captures/session-active.png" width="860">
  </picture>
</p>

> La capture montre des données fictives. À droite : **ce que fait le technicien**, en direct.

## Pourquoi Escale ?

Aider un client à distance oblige souvent à installer un outil de prise en main, à ouvrir un port ou à lui faire lire des identifiants. Escale fait l'inverse : **un seul exécutable signé**, aucun port ouvert chez le client, un **code à 6 chiffres à usage unique**, une durée limitée, et **le client voit chaque commande** que le technicien lance. À la fin (bouton, expiration, fermeture de la fenêtre, plantage, redémarrage), tout est désinstallé et nettoyé.

> **État : version 1.8.0.** Exécutable **signé** (Arobase SAS) dans les [releases](https://github.com/nestyxx/escale/releases), SHA-256 dans les notes. Testé de bout en bout en conditions réelles (Windows 11, code à 6 chiffres → broker n8n → réseau privé → SSH → Fixit en JSON → nettoyage complet, avec Kaspersky actif). Reste à valider : poste vierge sans OpenSSH (installation lente possible, ~20 min observées) ; **comptes Microsoft Entra ID (`AzureAD\…`) : Microsoft indique que Windows OpenSSH ne les prend pas en charge**, Escale tente la connexion, avertit le client et journalise les refus (voir « Limites connues »).

## Transparence pour le client

- **Voyant** : rouge « Non connecté », orange « Connexion… », vert « Connecté ».
- **Panneau « Ce que fait le technicien »** : chaque commande (décodée, lisible), son résultat tronqué et son code de sortie, les transferts de fichiers. Un clic déplie une ligne.
- **Rien ne contourne ce journal** : sshd est configuré avec `ForceCommand` vers `Escale.exe --ssh-wrapper`, donc toute commande SSH passe par lui avant d'être exécutée.
- **Historique conservé** après la session dans `C:\escale-log.txt` (même principe que `C:\fixit-log.txt`) : `date | compte@poste | escale | COMMANDE / RESULTAT / FIN / TRANSFERT | texte`. Fixit y ajoute son propre journal (`origine=support`) dans `C:\fixit-log.txt`.

Pensé pour travailler avec [Fixit](https://github.com/nestyxx/fixit) (diagnostic et réparation Windows 11) piloté par Claude Code, mais Escale ne dépend pas de Fixit : il ouvre un SSH, c'est tout.

## Comment ça marche
```
Technicien (Claude Code)            Broker HTTPS              Client (Escale.exe)
  skill support-arobase ────────────►  crée une clé de pré-autorisation Headscale
                                   à usage unique + code
  ◄────── code 482913 ───────────  (valable 15 min)
  (dicte les 6 chiffres) ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─►  tape 482913, clique « Autoriser »
                                   ◄──── échange le code ────  (clé Headscale + serveur + clé publique SSH)
                                                              installe Tailscale + OpenSSH, ouvre 22
  ssh escale-482913  ═════════ réseau privé Headscale ═════►  « Connecté » (voyant vert)
                                                              fin : tout est retiré
```
Sans broker, le client peut coller directement une clé de pré-autorisation (`hskey-auth-…`, avec `--login-server`) à la place des 6 chiffres : voir [mode direct](#mode-direct-sans-broker).

## Ce qui est installé / modifié sur le poste du client (et retiré à la fin)
| Élément | Pendant la session | À la fin |
|---|---|---|
| Client Tailscale (se connecte à **votre** serveur Headscale, jamais à Tailscale Inc.) | installé si absent (MSI officiel, **signature Authenticode vérifiée**, repli `winget`) | désinstallé **seulement si Escale l'a installé** ; déconnecté (`logout`) dans tous les cas |
| OpenSSH Server | installé si absent : **MSI officiel de Microsoft** (Win32-OpenSSH, empreinte SHA-256 intégrée à Escale **et** signature Microsoft vérifiées, quelques secondes), sinon `winget`, sinon composant Windows (`Add-WindowsCapability`) ; sshd durci | désinstallé seulement si Escale l'a installé ; sinon état d'origine restauré |
| `sshd_config` | bloc balisé **en tête** : clé publique seule, mot de passe interdit, `AllowUsers`, `LogLevel INFO`, écoute **uniquement sur l'IP du réseau privé** | bloc retiré (le reste du fichier est intact) |
| Clé publique SSH | ajoutée à `C:\ProgramData\ssh\administrators_authorized_keys` (ACL SYSTEM + Administrateurs) | seule notre ligne est retirée ; fichier supprimé s'il est vide |
| Pare-feu | règle « Escale SSH » : TCP 22 **depuis 100.64.0.0/10 uniquement** ; la règle OpenSSH par défaut (ouverte à tous) est **désactivée** | règle supprimée, règle d'origine réactivée si elle l'était |
| Services `Dnscache`, `iphlpsvc`, `netprofm`, `WinHttpAutoProxySvc` | **seulement s'ils sont désactivés** : remis en Manuel (Tailscale refuse de s'installer sinon) | remis sur « Désactivé » |
| Tâche planifiée `Escale-Cleanup` (SYSTEM) | filet de sécurité : nettoie à l'expiration et **au redémarrage**, même si Escale a été tué | supprimée |
| `C:\ProgramData\Escale` (accès SYSTEM + Administrateurs) | état, copie de secours de l'exe (c'est elle qui sert d'enveloppe SSH), flux d'activité | tout supprimé **sauf `session.log`** |
| `C:\escale-log.txt` | historique lisible des commandes du technicien | **conservé** (c'est la trace pour le client) |

Journal : `C:\ProgramData\Escale\session.log` (horodaté, étapes, erreurs). **Jamais** de clé, de code ou de mot de passe dedans (filtre systématique + tests).

## Ce dont vous avez besoin
- **Un serveur Headscale** (libre, auto-hébergé, HTTPS public ; version testée : 0.29). Aucun compte Tailscale : seul le client officiel est utilisé, en version **1.80 minimum**. Les clients n'ont aucun compte.
- **Postes clients** : Windows 11, accès Internet, WebView2 (présent par défaut sous Windows 11). Droits administrateur (l'UAC est demandée).
- **Poste technicien** : client Tailscale rattaché à votre Headscale, un client SSH (`ssh` de Windows 10/11 ou OpenSSH), Claude Code si vous pilotez par IA.
- **Un broker** pour le code à 6 chiffres : voir [docs/broker.md](docs/broker.md) (workflow n8n de référence). Facultatif si vous utilisez le mode direct.
- Pour compiler : Rust stable (MSVC). Pas de Node/npm.

## 1. Configurer Headscale (une fois)
1. Installez Headscale derrière un reverse proxy HTTPS (WebSocket, délais longs), gardez les plages `100.64.0.0/10` (la règle de pare-feu d'Escale en dépend). Créez deux utilisateurs : un **technicien** et un compte technique **broker** (il possède les clés des postes clients et ne se connecte jamais).
2. **Politique** : chargez [`headscale-policy.example.hujson`](headscale-policy.example.hujson) (copiez-le en `headscale-policy.hujson`, ignoré par git, et mettez vos utilisateurs). Elle ne permet que `group:techs` → `tag:support-client:22` : un client ne peut rien initier et les clients ne se voient pas. **Ne laissez jamais une politique ouverte sur un vrai poste client.**
3. **Poste technicien** : installez Tailscale et rattachez-le à votre serveur (`tailscale up --login-server=https://<votre-headscale>`), sous l'utilisateur technicien. Un technicien supplémentaire = un utilisateur de plus dans `group:techs`.
4. **Clés de pré-autorisation** : le broker les crée par l'API Headscale (`POST /api/v1/preauthkey`, utilisateur broker, à usage unique, éphémère, 5 minutes, étiquette `tag:support-client`). À la main (mode direct) : `headscale preauthkeys create --user <id du broker> --ephemeral --expiration 5m --tags tag:support-client`.

## 2. Clés SSH
**Les postes clients ne génèrent aucune clé.** Seule la **clé publique** du technicien est posée chez le client, le temps de la session.
- Mode manuel : `ssh-keygen -t ed25519 -f ~/.ssh/escale -C escale` (passphrase recommandée) ; le `.pub` est intégré à l'exe (`escale.pub` à la racine, ignoré par git, ou `ESCALE_PUBKEY_FILE`). La compilation refuse une clé privée.
- Avec le broker : le skill génère une paire **jetable par session** ; la clé privée ne quitte pas le poste technicien et est supprimée après la session.

## 3. Compiler
```powershell
$env:ESCALE_BROKER_URL = "https://votre-broker.example/escale"   # facultatif (code à 6 chiffres)
$env:ESCALE_PUBKEY_FILE = "$HOME\.ssh\escale.pub"                # facultatif (mode direct)
cd src-tauri
cargo build --release          # -> target\release\escale.exe (≈ 3,5 Mo, droits admin demandés)
cargo test                     # tests unitaires : ne modifient pas le système
```
**Signature** : un exe non signé qui installe des services déclenche SmartScreen et les antivirus (faux positifs probables). Signez-le (Authenticode OV/EV ou Azure Trusted Signing) : `signtool sign /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /a escale.exe`, puis soumettez-le à Microsoft Defender, hébergez-le en HTTPS et publiez son SHA-256.

## 4. Utiliser
Avec le broker : le technicien lance le skill [`support-arobase`](claude-side/skill/support-arobase/SKILL.md) (`New-EscaleSession` → code à dicter), puis `Wait-EscaleSession`, `Invoke-EscaleRemote`, `Remove-EscaleSession`. Configuration technicien : `~/.arobase-escale/config.json` (adresse du broker + jeton ; ne jamais le versionner).

### Client (3 lignes)
1. Ouvrez **Escale** et acceptez la demande Windows (« Oui »).
2. Tapez le **code à 6 chiffres** donné par le technicien, puis cliquez **Autoriser**.
3. Le voyant passe au vert (**Connecté**) : le technicien est prévenu automatiquement. Pour arrêter : **Terminer maintenant** (ou fermez la fenêtre).

### Technicien
`~/.ssh/config` :
```
Host escale-*
    User <compte-qui-a-lancé-Escale>
    IdentityFile ~/.ssh/escale
    IdentitiesOnly yes
    StrictHostKeyChecking accept-new
    UserKnownHostsFile ~/.ssh/known_hosts_escale
    ServerAliveInterval 30
```
Avec le broker, le poste s'appelle `escale-<code>` (ex. `ssh escale-482913`) et le skill s'en charge. Le compte autorisé est celui qui lance Escale (`--allow-user` pour en imposer un). Le dossier [`claude-side/`](claude-side/) contient le `CLAUDE.md` des sessions de diagnostic, la bibliothèque de commandes en lecture seule et le skill `support-arobase`, qui embarque `Invoke-Fixit.ps1` (télécharge Fixit avec vérification SHA-256 et le lance en `--json --origine=support`).

### Mode direct (sans broker)
Collez une clé `tskey-auth-…` à la place des 6 chiffres ; la clé publique SSH est celle intégrée à l'exe.

### Options en ligne de commande
| Option | Effet |
|---|---|
| `--dry-run` | affiche tout ce qui serait fait, **ne modifie rien** (avec `--auth-key CODE`) ; un code à 6 chiffres n'est jamais échangé |
| `--cleanup` | nettoyage complet forcé (utilisé aussi par la tâche de secours) |
| `--host NOM` | nom du poste sur le réseau (lettres, chiffres, tirets ; sinon `support-<pc>-xxxx`) |
| `--ssh-wrapper` | usage interne (appelé par sshd) : journalise puis exécute la commande SSH du technicien |
| `--max-minutes N` | durée maximale (5 à 480, défaut 120) |
| `--broker-url U` | adresse du broker (sinon valeur de compilation) |
| `--pubkey-file F` | clé publique SSH (sinon valeur de compilation) |
| `--allow-user U` | compte autorisé en SSH |
| `--headless` | mode sans fenêtre (tests, automatisation) : démarre la session, attend l'expiration ou `--cleanup`, nettoie. Avec `--auth-key-file F` (fichier lu puis supprimé) ou `--auth-key` |

## Sécurité
Consentement explicite (rien ne démarre sans clic), durée limitée, clé publique SSH uniquement, trois barrières réseau (écoute sur l'IP du réseau privé, règle de pare-feu 100.64.0.0/10, politique Headscale), clé de pré-autorisation à usage unique et éphémère passée par fichier temporaire (client ≥ 1.80), retour arrière si une étape échoue, nettoyage par tâche SYSTEM même après plantage ou redémarrage, dossier de travail verrouillé. Détails et limites : [SECURITY.md](SECURITY.md).

## Dépannage
| Symptôme | Piste |
|---|---|
| « Code inconnu ou expiré » | les codes durent 15 min et ne servent qu'une fois : en redemander un |
| « Tailscale est déjà connecté à un autre réseau » | Escale refuse pour ne pas déconnecter le client de son propre réseau Tailscale |
| SmartScreen / antivirus bloque l'exe | exe non signé : le signer (voir §3). Un antivirus à détection comportementale (testé avec Kaspersky) a supprimé une première version de l'enveloppe quand c'était un script PowerShell : c'est pourquoi elle est intégrée à l'exe signé |
| `ssh` refuse la clé | vérifier le compte (`User`), la clé, et `C:\ProgramData\Escale\session.log` côté client |
| Il reste quelque chose après la session | `Escale.exe --cleanup` (idempotent) puis lire `session.log` |

## Limites connues
- **Comptes Microsoft Entra ID (ex-Azure AD)** : sshd Windows ne sait pas retrouver ces comptes (« Invalid user » dans le journal OpenSSH ; Microsoft indique que ce type de compte n'est pas pris en charge). Depuis la 1.3.0, Escale crée alors un **compte local temporaire `escale-support`** (membre des Administrateurs, mot de passe aléatoire que personne ne connaît, accepté uniquement par clé SSH, masqué de l'écran de connexion), l'indique au client dans la fenêtre et le supprime avec son profil à la fin de la session (ou par la tâche de secours). Un compte `escale-support` déjà présent et non créé par Escale n'est jamais touché. **Pas encore validé sur un poste réel** : une politique de gestion d'appareils (Intune…) pourrait bloquer la création du compte.
- Hypothèses encore à valider : poste vierge **sans OpenSSH** (installation par MSI Microsoft ou winget, avec le composant Windows en dernier recours ; testée sur un PC de développement via `Escale.exe --test-openssh`), comptes de domaine Active Directory, effet de `TS_NOLAUNCH`. Le nœud éphémère reste visible quelques minutes comme « offline » dans la console après `logout` avant de disparaître.
- Sur les postes clients, la politique d'exécution PowerShell est souvent « Restricted » : lancez toujours les scripts avec `powershell -ExecutionPolicy Bypass`.
- Fixit, lancé en session SSH (session 0, sans bureau), fonctionne avec `--silencieux --json` (testé sur la 2.3.0).
- Si Escale est lancé depuis sa copie de secours, un dossier peut subsister (sans danger, verrouillé).
- Windows 11 uniquement.

## Feuille de route
- **1.0.0** : release publique signée (broker n8n, skill `support-arobase`, fenêtre avec voyant d'état).
- **1.1.0** : panneau des commandes du technicien en direct, historique `C:\escale-log.txt`, nouvelle icône.
- **1.1.1** : correctif « no hostkeys available » sur un poste où OpenSSH Server n'avait jamais démarré.
- **1.1.2** : correctif des droits des clés d'hôte SSH (sshd refusait de démarrer) et messages d'erreur PowerShell lisibles.
- **1.2.0** : nom de compte SSH écrit en minuscules (comme le calcule sshd : un compte avec majuscules était refusé), login exact renvoyé au technicien, journal des refus SSH et avertissement dans la fenêtre (comptes Entra ID).
- **1.3.0** : compte local temporaire `escale-support` pour les postes Entra ID (sshd ne retrouve pas ces comptes), journal complet des évènements sshd de la session.
- **1.3.1** : correctif de la création du compte temporaire `escale-support` (description trop longue pour Windows).
- **1.3.2** : correctif de l'ajout du compte temporaire au groupe Administrateurs.
- **1.8.0** : les services Windows désactivés que Tailscale exige (`iphlpsvc`…) sont remis en Manuel le temps de la session, puis restaurés.
- **1.7.1** : l'échec d'installation de Tailscale affiche enfin sa cause (téléchargement direct et `winget`).
- **1.7.0** : réseau privé **Headscale** auto-hébergé à la place du compte Tailscale (le client Tailscale officiel reste, ≥ 1.80) ; l'adresse du serveur est renvoyée par le broker avec la clé.
- **1.6.0** : OpenSSH Server installé par le MSI officiel de Microsoft (empreinte et signature vérifiées), repli winget puis composant Windows ; `sshd.exe` retrouvé d'après le service ; `Escale.exe --test-openssh`.
- **1.5.1** : démarrage corrigé quand le dossier de données d'Edge (WebView2) n'est pas inscriptible (repli automatique).
- **1.5.0** : téléchargement des journaux par le technicien (liste blanche), durée de chaque commande au journal, rapport PDF de fin d'intervention dans le skill (charte Arobase, annexes avec les journaux complets), `Test-EscaleSkill`.
- **1.4.2** : le profil temporaire `escale-support` protégé (droits refusés) est supprimé en prenant la propriété ; un dossier de profil résiduel sans compte ne bloque plus le démarrage.
- **1.4.1** : fenêtre qui n'éclate plus avec un avertissement long, panneau sans défilement imbriqué, suppression fiable du profil temporaire `escale-support`, correctif de `Invoke-EscaleFixit` (skill).
- **1.4.0** : panneau d'activité lisible, restes d'une session précédente nettoyés au démarrage, nouveaux essais sur les erreurs de partage de fichier, étape/erreur publiées au broker (`/progress`), détection d'antivirus, vérifications de fin de session dans `C:\escale-log.txt`.
- Ensuite : révocation immédiate du nœud via l'API, notification de fin de session, validation poste vierge / Entra ID.

## Soutenir mes projets

Escale est **gratuit** : pas de publicité, pas de compte à créer côté client. C'est l'un des petits outils que je développe sur mon temps libre. Si l'application vous est utile et que vous avez envie de m'encourager, vous pouvez [m'offrir un café sur Ko-fi](https://ko-fi.com/nestyx) : c'est libre, sans contrepartie. Un ticket, une idée ou une étoile sur le dépôt aident tout autant. Merci !

## Organisation du dépôt
```
src-tauri/   application Rust (Tauri 2)        ui/       interface HTML/CSS/JS sans build
branding/    icône (icone.svg, make_icon.py)    docs/captures/  captures du README
docs/        broker.md …                        claude-side/  CLAUDE.md, diagnostics.md, skill/support-arobase/
tests/       CHECKLIST-TESTS.md (test réel)     scripts/  signer.ps1 (signature)
headscale-policy.example.hujson   modèle de politique Headscale
```
La documentation est maintenue à chaque version (README, CHANGELOG, wiki).

## Choix de conception

Pourquoi Tailscale puis Headscale, pourquoi un dépôt public, lien avec Fixit : voir [docs/decisions.md](docs/decisions.md).
