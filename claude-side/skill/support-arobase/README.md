# Skill « support-arobase » : guide du technicien

Dépannage à distance d'un PC Windows client avec **Escale** (accès SSH temporaire par code à 6 chiffres) et **Fixit** (diagnostics et réparations), puis **rapport PDF** de fin d'intervention. Version du skill : voir le fichier `VERSION` (reprise en pied de chaque rapport).

## Prérequis (poste du technicien)

- Windows 11, avec un accès **shell local** pour Claude (Claude Code, ou l'application Claude de bureau avec exécution locale). Une discussion sans accès à la machine ne peut pas atteindre le réseau privé Headscale.
- Client **Tailscale** (≥ 1.80) installé et rattaché au serveur **Headscale** Arobase (`tailscale up --login-server=…`).
- Le client OpenSSH de Windows (`ssh.exe`, `scp.exe`).
- **Microsoft Edge** (présent par défaut sous Windows 11) ou Google Chrome, pour le PDF.
- Le fichier `~/.arobase-escale/config.json`, remis par Alexandre (jamais dans un dépôt ni dans le skill) :
  `{"brokerUrl": "https://…/webhook/escale", "token": "<jeton technicien>"}`.

Contrôle automatique : `. .\Escale-Session.ps1; Test-EscaleSkill` vérifie tout cela (sans afficher le jeton) et produit un PDF fictif de contrôle.

## Installation et mise à jour (plug-in Claude)

Le skill est distribué comme **plug-in Claude** `arobase-support` : un fichier `arobase-support-<version>.zip` joint à chaque release GitHub du dépôt Escale.

1. **Installer** : dans l'application Claude, ouvrir la page des plug-ins, importer le fichier `arobase-support-<version>.zip` (il contient `.claude-plugin/plugin.json` et `skills/support-arobase/`). Le skill apparaît sous `/support-arobase`.
2. **Mettre à jour** : retirer l'ancienne version du plug-in, importer le nouveau zip, relancer `Test-EscaleSkill`. La version installée est dans le fichier `VERSION` et en pied de chaque rapport PDF.
3. Tout ce dont le skill a besoin est dans son dossier (`assets/` : logo, polices, CSS ; `exemples/` : données fictives). La génération du rapport ne demande pas de réseau. Le zip ne contient ni jeton, ni configuration, ni clé SSH : `~/.arobase-escale/config.json` reste à part.
4. Alternative sans plug-in : copier le dossier `skills/support-arobase` du zip dans `~/.claude/skills/`.
5. Construction du zip (mainteneur) : `scripts/construire-plugin.ps1` (source unique : `claude-side/skill/support-arobase`).

## Déroulé d'une intervention

1. Dans Claude, taper `/support-arobase` et décrire le problème du client.
2. `$s = New-EscaleSession` : un **code à 6 chiffres** s'affiche (valable 15 minutes). Le dicter au client : il lance `Escale.exe`, tape le code et clique « Autoriser ».
3. `Wait-EscaleSession $s` attend la validation (l'étape du client s'affiche : « Client : … »), puis ouvre le SSH.
4. Diagnostic en lecture seule : `Invoke-EscaleFixit $s -Mode Lister`, puis `-Mode Diagnostic` (1 à 3 minutes). **Toujours contrôler `ExitCode` et `ExitMeaning`.**
5. Réparations : uniquement avec l'accord d'Alexandre / du technicien, **simulation d'abord** (`-Mode Action -ActionId … -Simulation`).
6. Scripts longs : `Invoke-EscaleScript $s -Path .\mon-script.ps1`.
7. **Avant de clôturer**, si un rapport est voulu : `$logs = Get-EscaleLogs $s` (journaux complets d'Escale et de Fixit), puis `New-EscaleReport -Session $s -Donnees $donnees` (voir ci-dessous), vérifier le PDF, **puis seulement** demander au client de cliquer sur « Terminer maintenant ».
8. `Remove-EscaleSession $s` supprime la clé jetable locale et l'entrée `known_hosts` de la session.

## Données du rapport

`New-EscaleReport -Donnees` accepte un objet PowerShell ou du JSON. Exemple complet et **fictif** : `exemples/donnees-fictives.json`.

| Champ | Contenu |
|---|---|
| `Meta` | `Client`, `Poste`, `Technicien`, `Date`, `Reference` (facultatif : générée sinon) |
| `Resume` | `Probleme`, `Conclusion`, `Urgence` (`OK`, `A_SURVEILLER`, `A_CORRIGER`) |
| `InfosPoste` | liste de `{Titre, Lignes:[{Libelle, Valeur}]}` : système, matériel, disques, réseau, sécurité, mises à jour, logiciels |
| `Constats` | liste de `{Gravite (critique/important/moyen/info), Titre, Detail, Source, Statut (Vérifié / Hypothèse non vérifiée, facultatif)}` |
| `Actions` | liste de `{Origine (Fixit / Commande libre, facultatif), Commande, Code, Resultat, Verification}` |
| `NonFait` | liste de textes : ce qui n'a pas été fait ou reste à décider |
| `Conseils` | liste de `{Priorite (haute/moyenne/basse), Texte}` |
| `Audit` | le JSON de Fixit (`Invoke-EscaleFixit` → `.Json`) |
| `Journaux` | `{Escale, Fixit}` : texte complet (issu de `Get-EscaleLogs`) |

Une section sans donnée affiche « non renseigné ». Les secrets (clés de pré-autorisation (`hskey-`/`tskey-`), clés privées, Bearer, mots de passe en argument) sont **masqués automatiquement** dans les journaux et l'audit ; le rapport et le résultat de `New-EscaleReport` indiquent ce qui a été masqué.

Sortie : `~/Documents/Arobase/Rapports/Rapport-Arobase-<client>-<AAAA-MM-JJ>.pdf`, plus deux aperçus PNG (page de garde, début d'annexe) à regarder avant de présenter le PDF. **Le rapport contient des données du client** : ne jamais le commiter, ne l'envoyer au client qu'avec l'accord d'Alexandre.

## Charte du rapport

Relevée sur arobase.alsace le 2026-12-06 : encre `#16233f`, marque `#0b6e8f`, teintes `#e7f7fc` et `#c9eef8`, vert `#059669` (OK), ambre `#d97706` (à surveiller), rouge sobre `#b42318` (à corriger : le site n'a pas de rouge, choix noté ici). Polices Space Grotesk, Inter et JetBrains Mono (licence OFL, fichiers et licences dans `assets/fonts/`). Angles droits, fonds clairs, lisible à l'impression.

## Dépannage

| Symptôme | Piste |
|---|---|
| Kaspersky supprime ou bloque `Escale.exe` | Détection comportementale : prévenir Alexandre ; l'administrateur ajoute une exclusion dans Kaspersky Endpoint Security Cloud (par éditeur ou empreinte SHA-256, donnée dans la release GitHub). Ne pas désactiver l'antivirus d'un client. |
| `Wait-EscaleSession` : « Tailscale pas encore connecté ? » | Vérifier que le client Tailscale est connecté à Headscale **sur le poste du technicien** (`Test-EscaleSkill`) et que le client a bien cliqué « Autoriser ». |
| « Session annulée (clé jetable supprimée) » | Une nouvelle session a remplacé l'ancienne : normal, relancer l'attente sur la nouvelle. |
| « Authentification SSH refusée » | Compte Microsoft Entra ID : Escale crée un compte local temporaire `escale-support` ; demander au client les lignes « SSH REFUS » de `C:\escale-log.txt`. Ne pas essayer d'autres formes de login. |
| « Script trop long » | Utiliser `Invoke-EscaleScript -Path`. |
| `ExitCode 2 « Option invalide »` après une action Fixit | Identifiant d'action inexistant : relire `catalogue.json` (`-Mode Lister`). |
| Pas de PDF | `Test-EscaleSkill` : Edge ou Chrome introuvable. |
| Caractères accentués illisibles | Les fichiers `.ps1` doivent rester enregistrés en UTF-8 **avec BOM**. |
