# Escale

**Support à distance éphémère pour Windows 11.** Le client lance un seul exécutable, tape un code à 6 chiffres, et un technicien peut se connecter en **SSH** pendant une durée limitée, via **Tailscale**, **sans ouvrir aucun port** chez le client. À la fin (bouton, expiration, fermeture, plantage, redémarrage), **tout est désinstallé et nettoyé**.

> **État : version 0.3.0, pré-version.** Le client est écrit et testé unitairement (`cargo test`, simulation `--dry-run`). **Un premier test réel de bout en bout est concluant** sur un poste Windows 11 26H2 (OpenSSH préinstallé, Tailscale absent) : installation, connexion SSH par Tailscale, Fixit 2.3.0 en JSON, nettoyage complet par la tâche de secours (voir le [journal des versions](CHANGELOG.md)). Restent à tester : poste vierge sans OpenSSH, comptes Entra ID, le broker (code à 6 chiffres) et le skill. Aucun exécutable n'est publié : la 1.0.0 viendra après validation.

Pensé pour travailler avec [Fixit](https://github.com/nestyxx/fixit) (diagnostic et réparation Windows 11) piloté par Claude Code, mais Escale ne dépend pas de Fixit : il ouvre un SSH, c'est tout.

## Comment ça marche
```
Technicien (Claude Code)            Broker HTTPS              Client (Escale.exe)
  /support-code ───────────────►  crée une clé Tailscale
                                   à usage unique + code
  ◄────── code 482913 ───────────  (valable 15 min)
  (dicte les 6 chiffres) ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─►  tape 482913, clique « Autoriser »
                                   ◄──── échange le code ────  (clé Tailscale + clé publique SSH)
                                                              installe Tailscale + OpenSSH, ouvre 22
  ssh support-pc-xxxx  ═════════ réseau privé Tailscale ═════►  « Session active » + nom du poste
                                                              fin : tout est retiré
```
Sans broker, le client peut coller directement une clé d'auth Tailscale (`tskey-auth-…`) à la place des 6 chiffres : voir [mode direct](#mode-direct-sans-broker).

## Ce qui est installé / modifié sur le poste du client (et retiré à la fin)
| Élément | Pendant la session | À la fin |
|---|---|---|
| Tailscale | installé si absent (MSI officiel, **signature Authenticode vérifiée**, repli `winget`) | désinstallé **seulement si Escale l'a installé** ; déconnecté (`logout`) dans tous les cas |
| OpenSSH Server | installé si absent (`Add-WindowsCapability`) ; sshd durci | désinstallé seulement si Escale l'a installé ; sinon état d'origine restauré |
| `sshd_config` | bloc balisé **en tête** : clé publique seule, mot de passe interdit, `AllowUsers`, `LogLevel INFO`, écoute **uniquement sur l'IP Tailscale** | bloc retiré (le reste du fichier est intact) |
| Clé publique SSH | ajoutée à `C:\ProgramData\ssh\administrators_authorized_keys` (ACL SYSTEM + Administrateurs) | seule notre ligne est retirée ; fichier supprimé s'il est vide |
| Pare-feu | règle « Escale SSH » : TCP 22 **depuis 100.64.0.0/10 uniquement** ; la règle OpenSSH par défaut (ouverte à tous) est **désactivée** | règle supprimée, règle d'origine réactivée si elle l'était |
| Tâche planifiée `Escale-Cleanup` (SYSTEM) | filet de sécurité : nettoie à l'expiration et **au redémarrage**, même si Escale a été tué | supprimée |
| `C:\ProgramData\Escale` (accès SYSTEM + Administrateurs) | état, copie de secours de l'exe, fichiers temporaires | tout supprimé **sauf `session.log`** |

Journal : `C:\ProgramData\Escale\session.log` (horodaté, étapes, erreurs). **Jamais** de clé, de code ou de mot de passe dedans (filtre systématique + tests).

## Ce dont vous avez besoin
- **Un compte Tailscale** (création unique, par vous ; les clients n'en ont pas). Le plan gratuit permet de démarrer (limites à vérifier sur le site de Tailscale).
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
### Client (3 lignes)
1. Ouvrez **Escale** et acceptez la demande Windows (« Oui »).
2. Tapez le **code à 6 chiffres** donné par le technicien, puis cliquez **Autoriser**.
3. Donnez au technicien le **nom du poste** affiché. Pour arrêter : **Terminer maintenant** (ou fermez la fenêtre).

### Technicien
`~/.ssh/config` :
```
Host support-*
    User <compte-qui-a-lancé-Escale>
    IdentityFile ~/.ssh/escale
    IdentitiesOnly yes
    StrictHostKeyChecking accept-new
    UserKnownHostsFile ~/.ssh/known_hosts_escale
    ServerAliveInterval 30
```
Puis `ssh support-<pc>-xxxx`. Le compte autorisé est celui qui lance Escale (`--allow-user` pour en imposer un). Le dossier [`claude-side/`](claude-side/) contient le `CLAUDE.md` des sessions de diagnostic, la bibliothèque de commandes en lecture seule et `Invoke-Fixit.ps1` (télécharge Fixit avec vérification SHA-256 et le lance en `--json --origine=support`).

### Mode direct (sans broker)
Collez une clé `tskey-auth-…` à la place des 6 chiffres ; la clé publique SSH est celle intégrée à l'exe.

### Options en ligne de commande
| Option | Effet |
|---|---|
| `--dry-run` | affiche tout ce qui serait fait, **ne modifie rien** (avec `--auth-key CODE`) ; un code à 6 chiffres n'est jamais échangé |
| `--cleanup` | nettoyage complet forcé (utilisé aussi par la tâche de secours) |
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
| SmartScreen / antivirus bloque l'exe | exe non signé : le signer (voir §3) |
| `ssh` refuse la clé | vérifier le compte (`User`), la clé, et `C:\ProgramData\Escale\session.log` côté client |
| Il reste quelque chose après la session | `Escale.exe --cleanup` (idempotent) puis lire `session.log` |

## Limites connues (pré-version)
- Hypothèses encore à valider : poste vierge **sans OpenSSH** (installation par `Add-WindowsCapability`, lente ou bloquée derrière WSUS), format `AllowUsers` des comptes Entra ID/domaine, effet de `TS_NOLAUNCH`. Le nœud éphémère reste visible quelques minutes comme « offline » dans la console après `logout` avant de disparaître.
- Sur les postes clients, la politique d'exécution PowerShell est souvent « Restricted » : lancez toujours les scripts avec `powershell -ExecutionPolicy Bypass`.
- Fixit, lancé en session SSH (session 0, sans bureau), fonctionne avec `--silencieux --json` (testé sur la 2.3.0).
- Si Escale est lancé depuis sa copie de secours, un dossier peut subsister (sans danger, verrouillé).
- Windows 11 uniquement.

## Feuille de route
- **0.3.0** : code à 6 chiffres + broker (en cours).
- **0.4.0** : skill Claude Code `/support-code` (paire SSH jetable par session, ouverture de la session de diagnostic).
- **1.0.0** : validation en conditions réelles, release publique signée avec SHA-256.
- Ensuite : révocation immédiate du nœud via l'API, notification de fin de session.

## Organisation du dépôt
```
src-tauri/   application Rust (Tauri 2)        ui/       interface HTML/CSS/JS sans build
docs/        broker.md …                        claude-side/  CLAUDE.md, diagnostics.md, Invoke-Fixit.ps1
tests/       CHECKLIST-TESTS.md (test réel)     legacy/   prototype PowerShell 0.1.0 (référence)
tailscale-acl.example.hujson   modèle de politique ACL
```
La documentation est maintenue à chaque version (README, CHANGELOG, wiki).

## Choix de conception

Pourquoi Tailscale, pourquoi un dépôt public, lien avec Fixit : voir [docs/decisions.md](docs/decisions.md).
