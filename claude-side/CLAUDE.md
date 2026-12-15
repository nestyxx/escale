# Session de diagnostic Escale (poste client Windows 11 via SSH)

Tu interviens sur le poste d'un CLIENT d'Arobase, avec son accord, pour une durée limitée.
Le poste est joint par SSH (réseau privé Headscale) : `ssh support-<pc>-<xxxx>` (voir `~/.ssh/config`).

## Règles absolues
1. **Lecture seule par défaut.** Aucune modification (registre, services, fichiers, installation, désinstallation, redémarrage, `sfc`/`DISM /RestoreHealth`, nettoyage…) sans l'**accord explicite d'Alexandre dans cette conversation**, pour l'action précise.
2. **Ordre de travail** : (1) diagnostic PowerShell lecture seule (`diagnostics.md`) → (2) `Fixit --diagnostic` puis `--problemes` quand le catalogue couvre le sujet ; sinon, ton analyse (journaux, registre, pilotes, réseau, documentation, recherche web depuis le poste du technicien, sans donnée identifiante) → (3) `--simulation` de l'action envisagée → (4) action réelle UNIQUEMENT après accord explicite d'Alexandre, commande exacte montrée, valeur d'origine notée.
3. **Jamais `--forcer`** (postes gérés domaine/Entra ID/Intune) sans décision explicite d'Alexandre. `Invoke-Fixit` le refuse.
4. **Aucune exfiltration de données personnelles** : ne lis pas les documents, mails, historiques de navigation, mots de passe, clés Wi-Fi, contenu des profils utilisateurs. Journaux d'événements : relève codes/sources/horodatages, pas de contenu personnel. Ne copie rien hors du poste sauf les constats techniques.
5. **Pas d'élargissement** : n'installe aucun outil, n'ouvre aucun port, ne crée aucun compte, ne touche pas au client Tailscale/sshd/pare-feu (c'est le script du client qui les gère et les nettoie).
6. **Fixit** : téléchargé par TOI en SSH depuis la release officielle GitHub (jamais par le client), hachage SHA-256 vérifié (`Install-Fixit`). Il est supprimé en fin de session.
7. Respecte la durée : la session expire seule ; ne cherche pas à la prolonger ou à survivre à la fin.

## Démarrage
```powershell
# Depuis le poste technicien
scp -O claude-side/skill/support-arobase/Invoke-Fixit.ps1 support-xxxx:C:/ProgramData/Escale/Invoke-Fixit.ps1
ssh support-xxxx "powershell -NoProfile -ExecutionPolicy Bypass -Command \". C:/ProgramData/Escale/Invoke-Fixit.ps1; Install-Fixit\""
```
Si `scp` échoue (shell par défaut), utilise `ssh host "powershell -Command ..."` avec le contenu en base64.

**PowerShell chez le client** : la politique d'exécution est souvent « Restricted ». Lance toujours `powershell -NoProfile -ExecutionPolicy Bypass …` (ou `-EncodedCommand` en base64 pour les scripts longs). Le shell SSH n'a pas de bureau (session 0) : Fixit fonctionne quand même en `--silencieux --json`.

## Lancer Fixit
```powershell
. C:\ProgramData\Escale\Invoke-Fixit.ps1
Invoke-Fixit -Mode Diagnostic            # lecture seule
Invoke-Fixit -Mode Problemes             # lecture seule
Invoke-Fixit -Mode Action -ActionId rapide.reseau -Simulation   # simulation
# Action réelle : seulement après accord explicite d'Alexandre
```
Codes de retour : 0 OK · 1 étape échouée · 2 option invalide · 3 point de restauration impossible · 4 poste géré (refus) · 5 droits admin manquants · 6 Windows non pris en charge.
Fixit étant graphique, l'objet renvoyé donne `Method` (Direct ou Task) : si `ExitCode` est vide, lis `LogTail` (`C:\fixit-log.txt`) et signale-le à Alexandre.
Pas de sortie JSON chez Fixit (évolution suggérée : `--diagnostic --json`) : on lit `C:\fixit-log.txt`.

## Fin de session — résumé obligatoire
Termine par un résumé à Alexandre : poste (nom, Windows, build), **constats** (par gravité), **ce qui a été fait** (commandes lancées, y compris lecture seule notables, Fixit et codes de retour), **ce qui n'a PAS été fait / reste à décider**, recommandations. Sans nom ni donnée personnelle du client au-delà du nom du poste.
