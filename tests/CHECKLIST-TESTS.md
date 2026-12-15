# Checklist de test de bout en bout (sur VM Hyper-V jetable Windows 11, avec point de contrôle)

Prérequis : politique Headscale stricte en place, clé de pré-autorisation (usage unique, éphémère, `tag:support-client`, ~15 min), paire de clés SSH dédiée, poste technicien sur le tailnet (compte présent dans `group:techs`). Prendre un **point de contrôle Hyper-V** avant chaque scénario.

## 0. Avant
- [ ] `cargo test` vert sur le poste de dev ; `escale.exe --dry-run --auth-key tskey-auth-x… --pubkey-file k.pub` (build debug) lu et compris.
- [ ] Sur la VM : noter l'état initial : `Get-Service sshd`, `Get-WindowsCapability -Online -Name OpenSSH.Server*`, `Get-NetFirewallRule -DisplayName 'OpenSSH*'`, présence de `C:\ProgramData\ssh`, de Tailscale, `Get-ScheduledTask Escale*`.

## 1. Lancement (client)
- [ ] Double-clic sur Escale.exe : UAC demandé ; refus UAC → message clair, rien modifié.
- [ ] Fenêtre minuscule fixe (non redimensionnable), en français, texte rassurant, **rien ne démarre** avant « Autoriser » ; « Annuler » ferme sans rien faire.
- [ ] Code mal formé → message d'erreur, aucune modification. Clé déjà utilisée/expirée → échec propre + retour arrière (rien de résiduel).
- [ ] Code valide → progression, puis « Session active », nom Tailscale du poste lisible, compte à rebours, bouton « Terminer maintenant ».
- [ ] `session.log` : horodaté, étapes visibles, **aucune** clé (`Select-String tskey C:\ProgramData\Escale\session.log` → vide).

## 2. Vérifications côté client pendant la session
- [ ] `Get-Service sshd` Running ; `sshd -T` : `passwordauthentication no`, `allowusers`, `listenaddress 100.x`.
- [ ] Règle « Escale SSH » présente (RemoteAddress 100.64.0.0/10) ; règle « OpenSSH-Server-In-TCP » **désactivée**.
- [ ] Depuis le LAN (hors Tailscale) : `Test-NetConnection <ip LAN> -Port 22` → échec.
- [ ] `icacls C:\ProgramData\ssh\administrators_authorized_keys` : SYSTEM + Administrators seulement ; une ligne `… escale-session`.
- [ ] `icacls C:\ProgramData\Escale` : SYSTEM + Administrators seulement.
- [ ] Tâche `Escale-Cleanup` (SYSTEM, déclencheurs : expiration + démarrage).
- [ ] Headscale (`headscale nodes list`) : nœud `escale-<code>`, étiquette `tag:support-client`, éphémère.

## 3. Connexion SSH depuis le poste technicien
- [ ] `ssh support-<pc>-xxxx` avec la clé dédiée → shell PowerShell/cmd, `whoami` = compte autorisé.
- [ ] Connexion avec mot de passe refusée ; avec un autre utilisateur refusée ; avec une autre clé refusée.
- [ ] ACL : depuis le poste client, `ping`/`ssh` vers le technicien ou un autre client → **impossible** ; depuis le technicien : seul le port 22 passe (`Test-NetConnection -Port 3389` échoue).
- [ ] 2e poste client simultané : les deux ne se voient pas.

## 4. Fixit
- [ ] `Install-Fixit` : hachage SHA-256 vérifié (altérer le fichier → refus).
- [x] `--silencieux --json` fonctionne sans bureau (session SSH) : testé en réel le 2026-12-05, méthode Direct, code 0, 14 rubriques en moins de 30 s.
- [ ] `Invoke-Fixit -Mode Diagnostic` : code 0, fin de `C:\fixit-log.txt` renvoyée.
- [ ] Action en `-Simulation` : code 0, rien modifié. `--forcer` refusé par la fonction.

## 5. Fins de session (rejouer 5a → 5e, un point de contrôle chacun)
- [ ] 5a **Bouton** « Terminer maintenant ».
- [ ] 5b **Expiration** (lancer avec `--max-minutes 5`).
- [ ] 5c **Fermeture de la fenêtre** (confirmation demandée).
- [ ] 5d **Plantage** : tuer le processus du script (`Stop-Process`) → la tâche de secours nettoie à l'expiration (`--max-minutes 5`) ; ou lancer `Start-ScheduledTask Escale-Cleanup`.
- [ ] 5e **Redémarrage** en pleine session → au démarrage la tâche nettoie.
- [ ] 5f `--cleanup` lancé à la main deux fois de suite (idempotence, aucune erreur).
- [ ] 5g Échec en cours d'installation (couper le réseau pendant le téléchargement) → retour arrière automatique.

## 6. Vérification « il ne reste RIEN » (après chaque fin)
```powershell
Get-Service sshd -ErrorAction SilentlyContinue            # absent, ou état d'origine
Get-NetFirewallRule -DisplayName 'Escale*' -ErrorAction SilentlyContinue   # vide
Get-NetFirewallRule -Name OpenSSH-Server-In-TCP -ErrorAction SilentlyContinue | % Enabled   # état d'origine
Select-String 'escale-session' C:\ProgramData\ssh\administrators_authorized_keys -ErrorAction SilentlyContinue  # vide
Select-String 'Escale' C:\ProgramData\ssh\sshd_config -ErrorAction SilentlyContinue  # vide
Get-ScheduledTask 'Escale*' -ErrorAction SilentlyContinue   # vide
Get-ChildItem C:\ProgramData\Escale                  # seulement session.log
Test-Path 'C:\Program Files\Tailscale'                        # False si installé par le script
Get-WindowsCapability -Online -Name OpenSSH.Server*          # NotPresent si installé par le script
& 'C:\Program Files\Tailscale\tailscale.exe' status           # (si resté installé) Logged out
```
- [ ] Headscale : le nœud a disparu (éphémère ; sinon le supprimer à la main).
- [ ] Tailscale/OpenSSH **préinstallés** : toujours présents, sshd dans son état d'origine, `sshd_config` identique à l'original (comparer avec une copie prise avant).
- [ ] Poste avec Tailscale déjà connecté à un autre tailnet : le script **refuse** de continuer.
- [ ] `session.log` conservé, sans secret.

## 7. Cas limites
- [ ] Compte local avec majuscules (`Prenom`) : connexion OK (motif `AllowUsers` en minuscules).
- [ ] Compte de domaine (`DOMAINE\nom`) : connexion OK avec le login renvoyé par `/status`.
- [ ] **Poste Entra ID** (`AzureAD\prenom`) : point de restauration d'abord. La fenêtre annonce le compte temporaire `escale-support` ; le skill se connecte avec ce login ; `Get-LocalUser escale-support` existe pendant la session et **n'existe plus après « Terminer »** (ni son dossier `C:\Users\escale-support`) ; `C:\escale-log.txt` contient « COMPTE temporaire … cree » puis « supprime ». Tester aussi la fermeture par la croix et l'expiration (tâche de secours).
- [ ] Proxy d'entreprise / pas d'accès à `pkgs.tailscale.com` → message clair + repli winget.
- [ ] Tailscale ≥ 1.80 : `--auth-key=file:` accepté ; version antérieure : refus clair (Headscale exige 1.80).
- [ ] Antivirus / SmartScreen sur l'exe non signé (voir README, signature).
