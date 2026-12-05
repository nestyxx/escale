# Escale — support à distance éphémère (version A, MVP de test)

Le client lance **un seul script/exe**, donne son accord, et un accès **SSH temporaire** s'ouvre via **Tailscale** (aucun port à ouvrir chez le client). Un poste technicien (Claude Code) s'y connecte, lance des diagnostics (dont [Fixit](https://github.com/nestyxx/fixit)), puis **tout est nettoyé**.

```
escale/
├─ src-tauri/    appli Rust (Tauri 2) : Escale.exe, fenêtre fixe 380×300
├─ ui/           interface (HTML/CSS/JS sans build)
├─ tailscale-acl.hujson   politique ACL du tailnet
├─ claude-side/  CLAUDE.md, Invoke-Fixit.ps1, diagnostics.md
├─ tests/        Test-FixitSession.ps1, CHECKLIST-TESTS.md
└─ legacy/       prototype PowerShell (référence ; plus maintenu)
```
**Escale.exe** est une petite appli Rust/Tauri, comme Fixit et MailBridge : un seul fichier, droits administrateur demandés au lancement, et une toute petite fenêtre non redimensionnable : le nom *Escale*, le champ « Code de session », puis, une fois la session active, le **nom du poste à donner au technicien** et le compte à rebours.


## Choix d'architecture (vérifiés)
- **OpenSSH classique + clé publique**, pas Tailscale SSH : la doc Tailscale indique que Tailscale SSH ne sert, en serveur, que des machines **Linux et macOS open source** (page [Tailscale SSH](https://tailscale.com/kb/1193/tailscale-ssh), vérifiée le 2026-12-05). Windows reste donc sur OpenSSH Server.
- sshd n'écoute **que sur l'adresse Tailscale** (`ListenAddress`), la règle OpenSSH par défaut (ouverte à tous) est **désactivée** pendant la session, et notre règle n'autorise que `100.64.0.0/10` : trois barrières.
- Le dossier `C:\ProgramData\Escale` est verrouillé (SYSTEM + Administrateurs) : la tâche de secours tourne en SYSTEM, un dossier modifiable par un utilisateur serait une faille d'élévation de privilèges.
- `credentials::get_session_credentials` (src-tauri/src/credentials.rs) isole l'origine des identifiants : `Manual` (A, fait), `Broker` (B, stub documenté dans le code).

## (a) Prérequis Tailscale, pas à pas
1. **Tags & ACL** : console → *Access controls* → coller [`tailscale-acl.hujson`](tailscale-acl.hujson) (il remplace la politique par défaut « tout autorisé ») → les `tests` intégrés doivent passer. Ajustez `tagOwners` si d'autres admins génèrent des clés.
2. **Poste(s) technicien** : installer Tailscale, puis le taguer `tag:arobase-tech` (console → machine → *Edit ACL tags*, ou `tailscale up --advertise-tags=tag:arobase-tech`). Activer **MagicDNS** (sinon utiliser l'adresse 100.x).
3. **Clé d'auth par intervention** : *Settings → Keys → Generate auth key* avec :
   - **Reusable : OFF** (usage unique) ; **Ephemeral : ON** ; **Pre-approved : ON** (utile si l'approbation d'appareils est activée) ;
   - **Tags : `tag:support-client`** ; **Expiration : ~15 min** (le minimum utile, la clé n'est valable que pour l'enregistrement).
   Copier la clé `tskey-auth-…` : elle ne s'affiche qu'une fois.
4. **Clé SSH dédiée Arobase** (poste technicien) : `ssh-keygen -t ed25519 -f ~/.ssh/arobase_support -C "escale"` (mettre une passphrase + agent). Seul le `.pub` va chez le client.
5. Copier `escale.config.json` à côté du script (exemple) :
   ```json
   { "PublicKey": "ssh-ed25519 AAAA… escale", "MaxMinutes": 120 }
   ```
   (ou passer `-PublicKeyFile arobase_support.pub`). Une clé **privée** est refusée par le script.

## (b) Mode d'emploi technicien
1. Au téléphone : le client télécharge/lance l'exe , vous lui **donnez la clé Tailscale** (SMS/message sécurisé, elle expire en 15 min), il la colle et clique **Autoriser**.
2. Il vous lit le **nom du poste** affiché (`support-<pc>-xxxx…ts.net`).
3. `~/.ssh/config` du poste technicien :
   ```
   Host support-*
       User <compte-du-client>          # le compte admin qui a lancé le script (affiché dans session.log)
       IdentityFile ~/.ssh/arobase_support
       IdentitiesOnly yes
       StrictHostKeyChecking accept-new
       UserKnownHostsFile ~/.ssh/known_hosts_support   # clés d'hôte jetables, séparées
       ServerAliveInterval 30
   ```
   puis `ssh support-<pc>-xxxx`. Claude Code utilise simplement `ssh support-… "<commande>"` (Bash/PowerShell) ; copiez `claude-side/CLAUDE.md` comme `CLAUDE.md` du dossier de travail de l'intervention.
4. Lancez `Invoke-Fixit.ps1` / `diagnostics.md` (voir `claude-side/`). Fin : le client clique **Terminer**, ou expiration (2 h par défaut). Vérifiez dans la console Tailscale que le nœud a disparu (éphémère ; sinon supprimez-le).
5. Options : voir « Compiler Escale.exe ». Le compte SSH autorisé est **celui qui lance l'exe** (`--allow-user` pour en imposer un).
   Compte Entra ID/domaine : format `AzureAD\nom` à valider (voir checklist) ou `-AllowUser`.

**Fixit en SSH** : Fixit est une application graphique, la session SSH n'a pas de bureau. `Invoke-Fixit` essaie `Start-Process -Wait -PassThru` (méthode *Direct*) puis, en repli, une **tâche planifiée à la demande en SYSTEM** (méthode *Task*). ⚠️ **Le comportement réel de `--silencieux` sans bureau n'a PAS encore été testé** (aucune VM disponible dans cette session) : lancer `tests/Test-FixitSession.ps1` dans une session SSH sur la VM et consigner le résultat dans la checklist. Fixit étant non signé, il est téléchargé par la session SSH (pas de marque Internet → pas de SmartScreen), hachage SHA-256 vérifié (GitHub publie le `digest` de la release).
**Suggestion pour Fixit** : ajouter `--diagnostic --json` (sortie lisible par machine, sur stdout). En attendant on lit `C:\fixit-log.txt`.

## (c) Mode d'emploi client (3 lignes)
1. Ouvrez **Escale** (double-clic) et acceptez la demande Windows (« Oui »).
2. Collez le **code** donné par le technicien, puis cliquez **Autoriser**.
3. Quand c'est fini (ou à tout moment), cliquez **Terminer maintenant** : votre poste est remis comme avant.

## Compiler Escale.exe
Prérequis (poste de build) : Rust stable (MSVC). Aucun npm.
```powershell
# 1. Mettre votre clé PUBLIQUE SSH dans escale.pub à la racine (ignoré par git), ou pointer vers elle :
$env:ESCALE_PUBKEY_FILE = "$HOME"+"\.ssh\escale.pub"
# 2. Compiler
cd src-tauri; cargo build --release        # -> src-tauri\target\release\escale.exe (≈ 3,5 Mo)
```
La clé publique est **intégrée dans l'exe** (une clé privée est refusée à la compilation) : le client n'a rien d'autre que ce fichier ; Escale installe/désinstalle lui-même Tailscale et OpenSSH (connexion Internet requise). `cargo test` lance les tests unitaires (aucun ne modifie le système).

Options en ligne de commande : `--dry-run` (affiche tout, ne modifie rien ; avec `--auth-key`) · `--cleanup` (nettoyage forcé, utilisé aussi par la tâche de secours) · `--max-minutes N` · `--pubkey-file F` · `--allow-user U`.

### Signature de code
Un exe non signé qui installe des services déclenche SmartScreen/antivirus : **faux positifs probables**. Signer (certificat Authenticode OV/EV ou Azure Trusted Signing) :
```powershell
signtool sign /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /a src-tauri\target\release\escale.exe
```
Puis soumettre l'exe signé à Microsoft Defender (portail de soumission), l'héberger en HTTPS sur un domaine Arobase et publier son SHA-256.

## Sécurité — ce qui est garanti / ce qui ne l'est pas
- Consentement explicite, durée limitée (défaut 2 h), journal sans secret, clé Tailscale passée par fichier temporaire (Tailscale ≥ 1.80, sinon en argument + avertissement), retour arrière si échec, nettoyage par tâche SYSTEM même après plantage/redémarrage.
- Le nom du nœud est lisible par quiconque est dans le tailnet ; l'ACL empêche toute connexion entre clients.
- **Limites** : la clé Tailscale est visible de qui peut lire l'écran/le presse-papiers du client pendant la saisie ; l'élévation UAC avec `-AuthKey` passe la clé en argument de processus (préférez la saisie dans la fenêtre) ; si l'exe est lancé depuis la copie de secours, le dossier `bin` peut rester après nettoyage (sans danger, verrouillé).

## Hypothèses à valider en VM (non testées ici)
`TS_NOLAUNCH` du MSI · `--auth-key=file:` · format `AllowUsers` pour comptes Entra · comportement Fixit sans bureau · suppression du nœud Tailscale au `logout` (clé éphémère) · `administrators_authorized_keys` honoré avec la config par défaut Windows.

## (d) Feuille de route — version B (non implémentée)
- **Broker n8n sur le NAS Synology** : endpoint HTTPS `POST /support/redeem` {code, host} → {authKey (générée via l'API Tailscale, one-off/éphémère/taguée), sshPublicKey, maxMinutes}. Codes à 6–8 caractères, usage unique, expiration courte, limitation d'essais, journal d'audit côté NAS, aucune clé en clair dans les logs n8n. Le script bascule avec `-Provider Broker` (stub déjà en place dans `Get-SessionCredentialsBroker`).
- **Skill Claude Code `/support-code`** : crée la session (code + clé), l'affiche à Alexandre, prépare `~/.ssh/config` et ouvre la session de diagnostic.
- **Page de téléchargement** : exe signé, SHA-256, instructions en 3 lignes, code à saisir.
- **Évolutions** : clé publique SSH **par session** (éphémère), révocation immédiate du nœud via l'API, notification de fin de session, Fixit `--json`.
