<p align="center"><img src="branding/icone.svg" alt="Escale" width="112" height="112"></p>

<h1 align="center">Escale</h1>

<p align="center"><strong>Support à distance éphémère pour Windows 11 : le client tape un code à 6 chiffres, un technicien se connecte en SSH par Tailscale, voit tout ce qu'il fait, et tout est supprimé à la fin.</strong></p>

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

> **État : version 1.6.0.** Exécutable **signé** (Arobase SAS) dans les [releases](https://github.com/nestyxx/escale/releases), SHA-256 dans les notes. Testé de bout en bout en conditions réelles (Windows 11, code à 6 chiffres → broker n8n → Tailscale → SSH → Fixit en JSON → nettoyage complet, avec Kaspersky actif). Reste à valider : poste vierge sans OpenSSH (installation lente possible, ~20 min observées) ; **comptes Microsoft Entra ID (`AzureAD\…`) : Microsoft indique que Windows OpenSSH ne les prend pas en charge**, Escale tente la connexion, avertit le client et journalise les refus (voir « Limites connues »).

## Transparence pour le client

- **Voyant** : rouge « Non connecté », orange « Connexion… », vert « Connecté ».
- **Panneau « Ce que fait le technicien »** : chaque commande (décodée, lisible), son résultat tronqué et son code de sortie, les transferts de fichiers. Un clic déplie une ligne.
- **Rien ne contourne ce journal** : sshd est configuré avec `ForceCommand` vers `Escale.exe --ssh-wrapper`, donc toute commande SSH passe par lui avant d'être exécutée.
- **Historique conservé** après la session dans `C:\escale-log.txt` (même principe que `C:\fixit-log.txt`) : `date | compte@poste | escale | COMMANDE / RESULTAT / FIN / TRANSFERT | texte`. Fixit y ajoute son propre journal (`origine=support`) dans `C:\fixit-log.txt`.

Pensé pour travailler avec [Fixit](https://github.com/nestyxx/fixit) (diagnostic et réparation Windows 11) piloté par Claude Code, mais Escale ne dépend pas de Fixit : il ouvre un SSH, c'est tout.

## Comment ça marche
```
Technicien (Claude Code)            Broker HTTPS              Client (Escale.exe)
  skill support-arobase ────────────►  crée une clé Tailscale
                                   à usage unique + code
  ◄────── code 482913 ───────────  (valable 15 min)
  (dicte les 6 chiffres) ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─►  tape 482913, clique « Autoriser »
                                   ◄──── échange le code ────  (clé Tailscale + clé publique SSH)
                                                              installe Tailscale + OpenSSH, ouvre 22
  ssh escale-482913  ═════════ réseau privé Tailscale ═════►  « Connecté » (voyant vert)
                                                              fin : tout est retiré
```
Sans broker, le client peut coller directement une clé d'auth Tailscale (`tskey-auth-…`) à la place des 6 chiffres : voir [mode direct](#mode-direct-sans-broker).

## Ce qui est installé / modifié sur le poste du client (et retiré à la fin)
| Élément | Pendant la session | À la fin |
|---|---|---|
| Tailscale | installé si absent (MSI officiel, **signature Authenticode vérifiée**, repli `winget`) | désinstallé **seulement si Escale l'a installé** ; déconnecté (`logout`) dans tous les cas |
| OpenSSH Server | installé si absent : **MSI officiel de Microsoft** (Win32-OpenSSH, empreinte SHA-256 intégrée à Escale **et** signature Microsoft vérifiées, quelques secondes), sinon `winget`, sinon composant Windows (`Add-WindowsCapability`) ; sshd durci | désinstallé seulement si Escale l'a installé ; sinon état d'origine restauré |
| `sshd_config` | bloc balisé **en tête** : clé publique seule, mot de passe interdit, `AllowUsers`, `LogLevel INFO`, écoute **uniquement sur l'IP Tailscale** | bloc retiré (le reste du fichier est intact) |
| Clé publique SSH | ajoutée à `C:\ProgramData\ssh\administrators_authorized_keys` (ACL SYSTEM + Administrateurs) | seule notre ligne est retirée ; fichier supprimé s'il est vide |
| Pare-feu | règle « Escale SSH » : TCP 22 **depuis 100.64.0.0/10 uniquement** ; la règle OpenSSH par défaut (ouverte à tous) est **désactivée** | règle supprimée, règle d'origine réactivée si elle l'était |
| Tâche planifiée `Escale-Cleanup` (SYSTEM) | filet de sécurité : nettoie à l'expiration et **au redémarrage**, même si Escale a été tué | supprimée |
| `C:\ProgramData\Escale` (accès SYSTEM + Administrateurs) | état, copie de secours de l'exe (c'est elle qui sert d'enveloppe SSH), flux d'activité | tout supprimé **sauf `session.log`** |
| `C:\escale-log.txt` | historique lisible des commandes du technicien | **conservé** (c'est la trace pour le client) |

Journal : `C:\ProgramData\Escale\session.log` (horodaté, étapes, erreurs). **Jamais** de clé, de code ou de mot de passe dedans (filtre systématique + tests).

## Ce dont vous avez besoin
- **Un compte Tailscale** (création unique, par vous ; les clients n'en ont pas). Prévoir un **plan payant** pour un usage professionnel (quelques euros par utilisateur et par mois ; vérifier les conditions sur le site de Tailscale) ; le plan gratuit suffit pour essayer.
- **Postes clients** : Windows 11, accès Internet, WebView2 (présent par défaut sous Windows 11). Droits administrateur (l'UAC est demandée).
- **Poste technicien** : Tailscale, un client SSH (`ssh` de Windows 10/11 ou OpenSSH), Claude Code si vous pilotez par IA.
- **Un broker** pour le code à 6 chiffres : voir [docs/broker.md](docs/broker.md) (workflow n8n de référence). Facultatif si vous utilisez le mode direct.
- Pour compiler : Rust stable (MSVC). Pas de Node/npm.

## 1. Configurer Tailscale (une fois)
1. Créez le compte et le tailnet ; activez **MagicDNS**.
2. **ACL** : *Access controls → JSON editor* → collez [`tailscale-acl.example.hujson`](tailscale-acl.example.hujson) (copiez-le en `tailscale-acl.hujson`, ignoré par git, et mettez les adresses de vos techniciens). Elle **remplace la politique par défaut « tout autorisé »** et ne permet que `group:techs` → `tag:support-client:22`. Un client ne peut rien initier et les clients ne se voient pas. Ajoutez dans `group:techs` l'adresse de chaque technicien. Les `tests` intégrés doivent passer.
3. **Poste technicien** : installez Tailscale et connectez-vous avec votre compte (aucun tag à poser : l'ACL repose sur l'identité). Un technicien supplémentaire = une invitation + une adresse dans `group:techs`.
4. **Clés d'auth** : le broker les crée par l'API (OAuth client, droit *Auth Keys : write*, tag `tag:support-client`). À la main (mode direct) : *Settings → Keys → Generate auth key* avec **Reusable : OFF, Ephemeral : ON, Tags : `tag:support-client`** ; la console impose une expiration d'**au moins 1 jour** (le broker, lui, fixe 15 min par l'API) : supprimez la clé après le test. Le tag n'est proposé qu'une fois l'ACL enregistrée.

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
| `--host NOM` | nom du poste sur le tailnet (lettres, chiffres, tirets ; sinon `support-<pc>-xxxx`) |
| `--ssh-wrapper` | usage interne (appelé par sshd) : journalise puis exécute la commande SSH du technicien |
| `--max-minutes N` | durée maximale (5 à 480, défaut 120) |
| `--broker-url U` | adresse du broker (sinon valeur de compilation) |
| `--pubkey-file F` | clé publique SSH (sinon valeur de compilation) |
| `--allow-user U` | compte autorisé en SSH |
| `--headless` | mode sans fenêtre (tests, automatisation) : démarre la session, attend l'expiration ou `--cleanup`, nettoie. Avec `--auth-key-file F` (fichier lu puis supprimé) ou `--auth-key` |

## Sécurité
Consentement explicite (rien ne démarre sans clic), durée limitée, clé publique SSH uniquement, trois barrières réseau (écoute sur l'IP Tailscale, règle de pare-feu 100.64.0.0/10, ACL du tailnet), clé Tailscale à usage unique et éphémère passée par fichier temporaire (Tailscale ≥ 1.80), retour arrière si une étape échoue, nettoyage par tâche SYSTEM même après plantage ou redémarrage, dossier de travail verrouillé. Détails et limites : [SECURITY.md](SECURITY.md).

## Dépannage
| Symptôme | Piste |
|---|---|
| « Code inconnu ou expiré » | les codes durent 15 min et ne servent qu'une fois : en redemander un |
| « Tailscale est déjà connecté à un autre réseau » | Escale refuse pour ne pas déconnecter le client de son propre tailnet |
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
tailscale-acl.example.hujson   modèle de politique ACL
```
La documentation est maintenue à chaque version (README, CHANGELOG, wiki).

## Choix de conception

Pourquoi Tailscale, pourquoi un dépôt public, lien avec Fixit : voir [docs/decisions.md](docs/decisions.md).
