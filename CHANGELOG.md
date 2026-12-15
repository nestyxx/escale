# Journal des versions

Format : [Semantic Versioning](https://semver.org/lang/fr/). 

## [1.8.0] — 2026-12-15
### Ajouté
- **Services Windows requis par Tailscale** : le MSI de Tailscale refuse de s'installer (erreur 1603, « Please re-enable the following services: iphlpsvc ») quand `Dnscache`, `iphlpsvc`, `netprofm` ou `WinHttpAutoProxySvc` sont désactivés, ce qui arrive sur des postes durcis. Escale remet en « Manuel » (et démarre) ceux qui sont désactivés avant d'installer Tailscale, le note dans l'état de session et au journal (`SERVICES desactives par l'administrateur du poste…`), puis les **remet sur « Désactivé »** au nettoyage, après la désinstallation de Tailscale.

## [Skill 1.7.2] — 2026-12-15
### Corrigé
- **Clé SSH jetable avec une phrase secrète involontaire sous PowerShell 7** : `ssh-keygen -N '""'` donne une chaîne vide sous Windows PowerShell 5.1 mais la phrase secrète littérale `""` sous PowerShell 7.3 et plus. La clé était alors refusée en `BatchMode` (« Permission denied (publickey) »), des codes à 6 chiffres étaient brûlés pour rien et le message orientait à tort vers un compte Entra ID. `New-EscaleSession` lance maintenant `ssh-keygen` par `Start-Process` avec une ligne de commande explicite (même résultat sous 5.1 et 7.x) puis **vérifie que la clé se charge sans phrase secrète** ; sinon il s'arrête avant d'afficher un code.
- **Diagnostic de `Wait-EscaleSession`** : après trois refus, une sonde `ssh -vv` distingue « le serveur accepte la clé mais le poste ne la signe pas » (clé locale inutilisable : nouvelle session) de « le serveur n'accepte pas la clé » (piste Entra ID, journal `SSH REFUS`). La piste Entra ID n'est plus donnée quand le serveur accepte la clé.
- Contrôle des autres appels natifs (`ssh`, `scp`, `ssh-keygen -R`) : aucun autre argument vide ou contenant des guillemets ; seule la commande distante de `Invoke-EscaleSsh` peut en contenir (les scripts passent par `-EncodedCommand`, sans guillemets).
### Ajouté
- `claude-side/tests/Verifier-Cle-Jetable.ps1` (broker simulé, profil temporaire) et deux tests Pester qui le lancent sous Windows PowerShell 5.1 et sous PowerShell 7 si présent.

## [1.7.1] — 2026-12-15
### Corrigé
- **Échec d'installation de Tailscale sans message** : quand le téléchargement direct du MSI échouait puis que `winget` échouait aussi, l'erreur était vide (« ECHEC au demarrage : »). Le message indique maintenant la cause du téléchargement direct **et** le code et la sortie de `winget`, ou « winget absent ». La cause de l'échec observé sur un poste client reste à établir avec ce message.

## [1.7.0] — 2026-12-10
### Modifié
- **Plus aucune dépendance au compte Tailscale** : Escale se connecte à un serveur **Headscale** auto-hébergé. Le client Tailscale officiel est toujours utilisé (version 1.80 minimum, sinon message clair), seul le serveur de contrôle change : `tailscale up … --login-server=<adresse>`.
- **L'adresse du serveur n'est pas dans le dépôt** : le broker la renvoie avec la clé (`login_server`), Escale la valide (HTTPS, caractères sûrs) avant usage. Un broker qui ne la renvoie pas est refusé, sauf clé Tailscale classique (`tskey-…`, tests).
- La clé est une **clé de pré-autorisation Headscale** (`hskey-…`) à usage unique, éphémère, valable 5 minutes et déjà étiquetée `tag:support-client` : Escale n'ajoute pas `--advertise-tags`. Fin de session : `tailscale logout`, le nœud disparaît aussitôt.
- Les clés `hskey-…` sont masquées comme les `tskey-…` (journaux d'Escale, rapports du skill).
- Mode direct : `--login-server https://…` avec une clé `hskey-…`.
- Documentation : `docs/broker.md` (réponse `/redeem`, API Headscale), README, SECURITY ; modèle de politique `headscale-policy.example.hujson` (remplace `tailscale-acl.example.hujson`).
### Skill (version 1.7.0)
- Prérequis et textes : le poste du technicien est rattaché au serveur Headscale ; masquage des clés `hskey-` dans les rapports.

## [1.6.0] — 2026-12-07
### Ajouté
- **OpenSSH Server installé par un MSI officiel de Microsoft** (projet Win32-OpenSSH, version 10.4.0.0) téléchargé directement : l'empreinte SHA-256 intégrée à Escale **et** la signature Authenticode « Microsoft Corporation » sont vérifiées avant toute installation (8 secondes mesurées sur un PC de développement). Repli : `winget` (`Microsoft.OpenSSH.Preview`), puis le composant facultatif de Windows, qui reste le dernier recours. Même schéma que Tailscale. Corrige l'échec « Les fichiers sources sont introuvables » (`0x800f081f`) observé sur un poste en Windows 11 build 26300.
- **`sshd.exe` retrouvé d'après le service `sshd`** (composant Windows ou MSI) au lieu de l'emplacement fixe de `System32` ; l'enveloppe journalisée ajoute ce dossier au `PATH` de la commande du technicien (`scp.exe`, `sftp-server.exe`).
- **Après un MSI** : `sshd` et `ssh-agent` sont aussitôt arrêtés et désactivés, la règle de pare-feu du MSI (port 22, toutes adresses) désactivée ; une configuration minimale posée avant le MSI (écoute locale, mot de passe refusé) évite que sshd, démarré par le MSI, écoute avec sa configuration par défaut ; elle est remplacée à l'étape de durcissement.
- **Retrait** adapté au mode d'installation (désinstallation du MSI par son code produit, ou du composant Windows), noté dans l'état de session (`openssh_how`) et au journal (`OPENSSH installe par : …`).
- **`Escale.exe --test-openssh`** : essaie la chaîne d'installation sans session ni Tailscale, contrôle l'état obtenu (service arrêté et désactivé, pare-feu, port 22), désinstalle et contrôle le retrait ; compte rendu dans `C:\ProgramData\Escale	est-openssh.txt`. Sans effet si OpenSSH Server est déjà présent.
- Tests unitaires : scripts générés (ordre MSI, winget, Windows ; syntaxe PowerShell valide), chemin de `sshd.exe`, empreinte et code produit.
### Skill (version 1.6.0)
- **Méthode de dépannage** : Fixit pour le courant (diagnostics standard, réparations du catalogue), puis le jugement de l'agent pour le reste : scripts de diagnostic en lecture seule, journaux, registre, pilotes, réseau, documentation du constructeur et recherche sur le web, au lieu de se limiter au catalogue Fixit. Garde-fous : recherche depuis le poste du technicien seulement, sans donnée identifiante dans les requêtes, contenu web traité comme donnée ; aucun téléchargement exécuté chez le client sans accord ; lecture seule tant que le technicien n'a pas dit oui ; commande exacte et effet montrés avant exécution, valeur d'origine notée, vérification après chaque modification.
- **Compte rendu et rapport PDF** : chaque action indique son origine (`Origine` : Fixit ou Commande libre) et chaque constat son statut (`Statut` : Vérifié ou Hypothèse non vérifiée), avec une étiquette dans le PDF.
- **Titre de la conversation** : renommage unique, sur un modèle fixe `AAAA-MM-JJ · Support · <Client> · <Ticket ou —> · <problème>`, par l'outil de renommage de session s'il est disponible, sinon `/rename`.
- Rapport : les étiquettes ne se coupent plus en fin de ligne (« IMPORTANT »).

## [1.5.1] — 2026-12-07
### Corrigé
- **Démarrage impossible sur certains postes** : « Création du répertoire de données impossible : Microsoft Edge ne peut pas lire ni écrire dans son répertoire de données » (`%LOCALAPPDATA%\io.github.nestyxx.escale\EBWebView`). Escale vérifie maintenant que ce dossier est inscriptible et, sinon, bascule sur `%ProgramData%\Escale\webview` (ou, à défaut, un dossier temporaire) ; le repli est noté dans `C:\escale-log.txt`. Test unitaire ajouté.
- **Message clair quand Windows ne peut pas installer OpenSSH Server** (« Les fichiers sources sont introuvables », observé sur une version de Windows de préversion) : causes probables et marche à suivre (installation manuelle puis nouvel essai) au lieu du seul message de Windows.
- **Journaux avec accents lisibles** : `C:\escale-log.txt` et les journaux de session sont écrits avec la marque UTF-8 (BOM) à la création ; PowerShell 5.1 n'affiche plus `Ã©`. Un journal déjà commencé sans marque reste inchangé : `Get-Content -Encoding UTF8` le lit correctement.

## [1.5.0] — 2026-12-06
### Ajouté
- **Téléchargement des journaux** par le technicien (`scp` du poste vers le technicien) : l'enveloppe `--ssh-wrapper` n'accepte que `C:\escale-log.txt`, `C:\fixit-log.txt` et les journaux de session d'Escale ; tout autre fichier, joker ou `..` est refusé et journalisé « téléchargement REFUSÉ ». Les envois sont journalisés « transfert (envoi) », les téléchargements « transfert (téléchargement) ».
- **Journal complet** : chaque commande a maintenant son heure, sa durée et son code de retour (`FIN | code N | duree S s`), le démarrage note la version, chaque étape (`ETAPE : …`) et l'antivirus. Écrit uniquement en ajout : chronologique, jamais écrasé. Seule la sortie d'une commande est tronquée dans le journal (8 000 octets, signalé).
- Fenêtre : la durée de chaque commande s'affiche (`Terminé (code 0) · 12 s`).
- **Distribution** : le skill est livré comme plug-in Claude `arobase-support` (`arobase-support-1.5.0.zip`, construit par `scripts/construire-plugin.ps1`, joint à la release) ; mise à jour = retirer l'ancien plug-in, importer le nouveau zip, lancer `Test-EscaleSkill`.
- **Skill** (version 1.5.0) : `Receive-EscaleFile`, `Get-EscaleLogs`, `New-EscaleReport` (rapport PDF HTML + CSS, converti par Edge ou Chrome en mode headless : couverture, résumé, poste, constats, actions, conseils, annexes avec journaux complets Escale et Fixit, pied de page avec référence, client, page et version), `Test-EscaleSkill`, masquage automatique des secrets, charte Arobase (logo, polices OFL, couleurs relevées sur arobase.alsace), `README.md` (guide du technicien), exemple fictif.
### Corrigé (skill)
- `Wait-EscaleSession` : s'arrête avec « Session annulée » quand la clé jetable a disparu (au lieu d'accuser Tailscale).
- Le message « Permanently added … known hosts » et les avertissements post-quantiques ne polluent plus les résultats (`LogLevel=ERROR` et filtre).
- `Remove-EscaleSession` purge l'entrée `known_hosts` de la session.
- `Invoke-EscaleFixit` : `-TimeoutSec` (600 s), progression « en cours depuis X s », affichage de `ExitCode` et `ExitMeaning`, raison consignée dans `LogTail` quand Fixit n'écrit rien.
- Les scripts `.ps1` du skill sont enregistrés en UTF-8 avec BOM (accents corrects sous Windows PowerShell 5.1).

## [1.4.2] — 2026-12-06
### Corrigé
- Démarrage refusé avec « Des restes d'une session précédente n'ont pas pu être supprimés (profil temporaire escale-support) » : le dossier `C:\Users\escale-support` laissé par une session antérieure a des droits qui refusent la suppression, même à un administrateur. Le nettoyage prend maintenant la propriété du dossier (`takeown`), ouvre les droits aux Administrateurs puis le supprime, et l'erreur finale indique la cause.
- Un dossier de profil résiduel **sans compte associé** n'ouvre aucun accès : il est signalé dans le journal mais ne bloque plus le démarrage. Un compte, une règle de pare-feu, une tâche ou un bloc `sshd_config` résiduels bloquent toujours.

## [1.4.1] — 2026-12-06
### Corrigé
- Fenêtre : un avertissement long (compte Entra ID + antivirus) faisait « éclater » la mise en page. La colonne de gauche défile si besoin, l'avertissement retourne à la ligne, la fenêtre est plus haute avec le panneau, et l'empreinte SHA-256 n'est plus affichée dans la fenêtre (elle reste dans `C:\escale-log.txt`).
- Panneau d'activité : plus de défilement dans le défilement. Un texte long est réduit à 8 lignes avec « … (+N lignes) cliquer pour tout voir ».
- Compte temporaire : les vérifications de fin de session ont révélé que le profil `C:\Users\escale-support` restait en place (processus encore actifs sous le compte) et que l'échec était muet. La suppression ferme d'abord les processus du compte, décharge sa ruche, supprime profil puis compte, réessaie le dossier (5 × 2 s), échoue avec un message clair si besoin, et se reprend même si le compte a déjà disparu. Un profil résiduel est aussi détecté au démarrage suivant.
- Skill : `Invoke-EscaleFixit` échouait (« Impossible de valider l'argument sur le paramètre Mode ») car `Get-FixitReport` splattait un tableau. Les fonctions prennent maintenant des paramètres nommés ; `Invoke-EscaleFixit` décode le JSON et lève une erreur explicite (texte brut tronqué, code SSH) si la sortie est illisible ou vide. Tests Pester ajoutés (`claude-side/tests`).

## [1.4.0] — 2026-12-06
### Ajouté
- **Restes d'une session précédente** (dossier `bin`, tâche de secours, règle de pare-feu, compte temporaire marqué, bloc `sshd_config`) : détectés au démarrage, nettoyés, ou refus avec un message clair s'ils persistent.
- **Étape et erreur publiées au broker** : `POST {broker}/progress` avec `{code, etape, erreur}` (au mieux : un broker sans cette route, 404, est ignoré). `/status` pourra les renvoyer (voir `docs/broker.md`). Le skill les affiche.
- **Antivirus** tiers détecté via SecurityCenter2 : avertissement dans la fenêtre, ligne `ANTIVIRUS` dans le journal avec l'empreinte SHA-256 de `Escale.exe`.
- **Vérifications de fin de session** (`VERIFICATION : …` dans `C:\escale-log.txt`) : compte `escale-support`, profil, outils Fixit, règle de pare-feu, copie de l'exe, nœud Tailscale.
- Skill : `Invoke-EscaleScript` (envoi d'un fichier puis exécution, sans limite de ligne de commande), `Invoke-EscaleFixit` renvoie un objet décodé, `Wait-EscaleSession` (`-PollSec`, étape/erreur du client), modèle de compte rendu et règle « ne jamais effacer les journaux » dans `SKILL.md`.
### Corrigé
- Panneau d'activité : les blocs ne sont plus rognés (défilement interne, jusqu'à 14 lignes), un code de sortie non nul s'affiche en rouge avec son explication.
- Nettoyage : nouveaux essais (5 × 2 s) sur les erreurs de partage (os error 32/33), erreurs avec le chemin concerné, échecs écrits dans `C:\escale-log.txt`.
- `Invoke-Fixit.ps1` : sortie JSON de 7 Mo ramenée à l'essentiel (lecture `.NET` des fichiers, lignes en chaînes simples).

## [1.3.2] — 2026-12-06
### Corrigé
- Compte temporaire `escale-support` : l'ajout au groupe Administrateurs échouait (« Add-LocalGroupMember : Le jeu de paramètres ne peut pas être résolu ») à cause du passage du groupe par le pipeline. Le groupe est maintenant désigné directement par son SID (`S-1-5-32-544`). Le retour arrière avait bien supprimé le compte créé à l'étape précédente.

## [1.3.1] — 2026-12-06
### Corrigé
- Création du compte temporaire `escale-support` : Windows refusait la description du compte (76 caractères, 48 au maximum) et la session s'arrêtait avec « Impossible de valider l'argument sur le paramètre Description ». La description fait maintenant 42 caractères ; un test vérifie la limite. Le retour arrière avait bien nettoyé le poste.

## [1.3.0] — 2026-12-06
### Ajouté
- **Postes Microsoft Entra ID** : le journal OpenSSH d'un portable Entra ID montrait « Invalid user » pour toutes les formes du compte (sshd, qui tourne en SYSTEM, ne sait pas retrouver ces comptes ; Microsoft les déclare non pris en charge). Escale crée désormais, pour ces postes uniquement, un compte local temporaire `escale-support` : membre des Administrateurs (par SID), mot de passe aléatoire inconnu de tous, connexion par la seule clé jetable, masqué de l'écran de connexion. Il est supprimé avec son profil au nettoyage, y compris par la tâche de secours ; un compte du même nom non créé par Escale n'est jamais touché. La fenêtre le dit au client ; le broker renvoie `escale-support` comme login au technicien.
- `C:\escale-log.txt` reçoit tous les évènements sshd de la session (« SSHD EVENEMENT », 80 au plus), en plus du type de compte et des refus.
### À valider
- Pas encore testé sur un poste Entra ID réel (une politique Intune pourrait bloquer la création du compte local).

## [1.2.0] — 2026-12-06
### Corrigé
- **Compte avec majuscules refusé par sshd** : sshd Windows calcule le nom du compte en minuscules et compare `AllowUsers` à la lettre près (vérifié dans le code de Windows OpenSSH). Escale écrivait le nom tel quel (`AzureAD\Prenom`), qui ne correspondait donc jamais. Le motif est désormais en minuscules ; les noms avec espace sont mis entre guillemets et `@` devient `?` (conseil Microsoft).
### Ajouté
- Le broker (`/status`) renvoie au technicien la forme exacte du login SSH : nom court pour un compte local, `DOMAINE\nom` pour un domaine ou `AzureAD\nom`. Le skill `support-arobase` l'utilise tel quel et, en cas de refus d'authentification, s'arrête avec un message clair au lieu d'insister pendant 10 minutes.
- Diagnostic : `C:\escale-log.txt` note le type de compte détecté, le motif `AllowUsers` écrit et l'état de sshd. Pendant la session, Escale lit le journal « OpenSSH/Operational » ; chaque refus d'authentification (« SSH REFUS ») est noté et affiché dans la fenêtre du client.
- Avertissement dans la fenêtre pour un compte Microsoft Entra ID (Microsoft indique que Windows OpenSSH ne le prend pas en charge) : le cas reste non validé sur un poste réel.

## [1.1.2] — 2026-12-06
### Corrigé
- Les clés d'hôte SSH générées par Escale (1.1.1) recevaient un droit pour l'utilisateur courant et sshd refusait alors de démarrer (« Impossible de démarrer le service OpenSSH SSH Server »). Leurs droits sont désormais ramenés à SYSTEM et Administrateurs, y compris pour des clés déjà créées par la 1.1.1.
- Les erreurs PowerShell (format CLIXML) s'affichent désormais en clair dans la fenêtre et dans `session.log`.

## [1.1.1] — 2026-12-06
### Corrigé
- Sur un poste où OpenSSH Server était installé mais n'avait jamais démarré, l'autorisation échouait avec « sshd_config invalide : sshd: no hostkeys available ». Escale génère désormais les clés d'hôte (`ssh-keygen -A`) avant de valider la configuration.

## [Non publié] — rangement du dépôt (sans nouvelle version de l'exécutable)
- Suppression du prototype PowerShell `legacy/` et de `tests/Test-FixitSession.ps1` (question tranchée : Fixit fonctionne en session SSH) ; ils restent dans l'historique git.
- Une seule copie de `Invoke-Fixit.ps1`, celle du skill `support-arobase`.
- README : badge et section Ko-fi (comme MailBridge).
- Dépôt entièrement en français (`scripts/signer.ps1`, README) ; description et sujets GitHub renseignés.

## [1.1.0] — 2026-12-05

### Ajouté
- **Panneau « Ce que fait le technicien »** dans la fenêtre (à droite, avec défilement) : commandes lisibles, résultats, codes de sortie, transferts de fichiers, en direct.
- **Enveloppe SSH** : `Escale.exe --ssh-wrapper` (`ForceCommand` de sshd) journalise chaque commande avant de l'exécuter ; aucune commande SSH ne la contourne.
- **Historique à la racine** `C:\escale-log.txt` (comme `C:\fixit-log.txt`), conservé après la session, avec l'ouverture et la fin de session.
- **Nouvelle icône** dans le style des icônes Arobase et MailBridge (corail `#E8543F`, bouclier et tracé de diagnostic) ; README refondu sur le modèle de MailBridge, avec captures.

### Corrigé
- Le nettoyage supprime la tâche de secours **en dernier** (lancé depuis la tâche, sa suppression l'interrompait et laissait `state.json` et `bin`) ; suppression tolérante si la tâche n'existe plus.
- Skill et `Invoke-Fixit.ps1` coupent les barres de progression PowerShell (leur flux XML tronquait la sortie d'erreur).
- La fenêtre se recentre à l'agrandissement et ne dépasse plus de l'écran.

### Notes de test réel
- Une première enveloppe en script PowerShell a été **supprimée par Kaspersky** (détection comportementale `PDM:Trojan.Win32.Generic`) ; remplacée par le mode `--ssh-wrapper` de l'exécutable signé, qui passe sans détection (session complète, `scp`, Fixit 2.3.0 en JSON).

## [1.0.0] — 2026-12-05

### Validé en conditions réelles (2026-12-05)
Cycle complet sur un poste Windows 11 : code → broker → Tailscale → SSH → Fixit `--json` (28 s) → fin de session, poste restauré (sshd, pare-feu, Tailscale déconnecté, aucune tâche ni processus résiduel).

### Ajouté
- **Fenêtre 1.0** (400×430, non redimensionnable) : voyant d'état (rouge « Non connecté », orange « Connexion… », vert « Connecté »), version affichée, lien vers le projet GitHub, rappel des garanties (connexion chiffrée, rien de copié, tout supprimé à la fin).
- **Nouvelle icône** (écran + bouclier : diagnostic à distance sécurisé) ; `branding/make_icon.py`.
- **Nom de poste simple** : avec un code à 6 chiffres, le poste s'appelle `escale-<code>` sur le tailnet ; la fenêtre n'affiche plus que le code. Le technicien n'a rien à demander au client.
- **Broker n8n** (create / redeem / status) : la clé Tailscale est créée à l'échange (rien n'est stocké), clé SSH jetable par session fournie par le skill. Le client envoie aussi son compte Windows pour que le technicien sache comment se connecter.
- **Skill `support-arobase`** (`claude-side/skill/support-arobase/`) : ouvre la session, diagnostique avec Fixit à partir du problème décrit par le client, propose puis agit avec accord, clôture.
- **Échange du code** : 3 tentatives sur erreur réseau, échec journalisé ; le broker tolère un nouvel essai depuis la même IP.
- **Signature** de l'exécutable (Azure Artifact Signing, même chaîne que Fixit) : `scripts/signer.ps1`.

## [0.3.0]
### Ajouté
- Saisie d'un **code à 6 chiffres** : Escale l'échange auprès d'un broker HTTPS (contrat dans `docs/broker.md`) contre une clé d'auth Tailscale à usage unique et la clé publique SSH de la session. Réponses d'erreur claires (code inconnu/expiré, déjà utilisé, trop d'essais).
- `--broker-url` et `ESCALE_BROKER_URL` (compilation). La clé publique SSH n'a plus besoin d'être intégrée à l'exe quand le broker la fournit.
- Mode direct conservé : une clé Tailscale `tskey-auth-…` collée à la place du code.
- `claude-side` : utilise le contrat JSON de Fixit 2.3.0 (`--json`, `--origine`, `catalogue.json`).
### Ajouté (suite)
- `--headless` (+ `--auth-key-file`) : mode sans fenêtre pour les tests et l'automatisation.
### Corrigé
- **`tailscale up --unattended`** : lancé depuis la fenêtre (compte utilisateur), `tailscale up` sans ce drapeau déconnectait le nœud et échouait sans message (NoState). Le nœud appartient désormais à la machine.
- La connexion Tailscale se fait avant l'installation d'OpenSSH (une clé invalide échoue en secondes, pas après ~20 min).
- Un sshd préexistant n'est plus arrêté/désactivé si la session échoue avant son étape.
- Suppression de la règle de pare-feu fiable même si elle n'existe pas ; message d'erreur Tailscale avec l'état.
- sshd déjà en cours d'exécution est maintenant **redémarré** pour prendre la configuration (sinon l'écoute sur l'IP Tailscale et le durcissement n'étaient pas appliqués).
- La tâche de secours supprime elle-même le dossier `bin` (un exe ne peut pas supprimer son propre fichier) : plus de reliquat après nettoyage.
- `claude-side/Invoke-Fixit.ps1` : le code de retour de Fixit n'était pas récupéré (`Start-Process -PassThru` sans handle).
### Test réel n°1 (2026-12-05) — poste Windows 11 26H2, OpenSSH préinstallé, Tailscale absent
- Session démarrée en quelques secondes ; Tailscale installé (signature vérifiée) ; nœud éphémère taggé visible ; connexion SSH par Tailscale avec la clé de session ; accès par le LAN refusé pendant la session ; sshd n'écoute que sur l'IP Tailscale ; règle OpenSSH d'origine désactivée puis réactivée.
- Fixit 2.3.0 (signé, SHA-256 vérifié) : `--lister`, `--diagnostic`, `--problemes`, simulation en `--json` : code 0, JSON valide, `--origine=support` journalisé, en session SSH sans bureau (méthode directe ; la méthode « tâche planifiée » marche aussi mais ne renvoie pas la sortie).
- Fin de session par la **tâche de secours** : sshd, config, clé, pare-feu, Tailscale (désinstallé car installé par Escale) rétablis ; il ne restait que `session.log` (conservé par conception) et le dossier `bin`, corrigé ci-dessus.
### Modifié
- ACL : le dépôt public ne contient plus qu'un modèle (`tailscale-acl.example.hujson`, adresses fictives) ; votre `tailscale-acl.hujson` reste local (ignoré par git).
- ACL Tailscale : les techniciens sont identifiés par leur compte (`group:techs`) au lieu du tag `tag:arobase-tech` : meilleur audit, aucun tag à poser sur les postes techniciens.
- En simulation (`--dry-run`), un code à 6 chiffres n'est jamais échangé.

## [0.2.0] — 2026-12-05
- Réécriture en Rust (Tauri 2) : `Escale.exe` unique, fenêtre fixe 380×300, droits administrateur, tâche de secours en SYSTEM, journal sans secret, `--dry-run`, `--cleanup`. 11 tests unitaires.
- Prototype PowerShell déplacé dans `legacy/`.

## [0.1.0] — 2026-12-05
- Prototype PowerShell : durcissement sshd, règle de pare-feu Tailscale seule, clé publique SSH, nettoyage idempotent, ACL Tailscale, fichiers côté Claude, checklist de tests.
