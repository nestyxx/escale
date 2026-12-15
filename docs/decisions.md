# Décisions de conception

## Transport réseau : Headscale (décision du 2026-12-10)

Tailscale étant payant pour un usage professionnel, le serveur de contrôle est remplacé par **Headscale**, auto-hébergé (client Tailscale officiel conservé, 1.80 minimum). Escale ne contient aucune adresse d'infrastructure : le broker renvoie l'adresse du serveur avec la clé de pré-autorisation. La décision de 2026-12-05 ci-dessous (pourquoi un réseau de type Tailscale plutôt qu'un VPN ou un tunnel inverse) reste valable.

Limite connue : si un client Tailscale préexistant (arrêté, non connecté) est utilisé, son adresse de serveur reste celle d'Escale après `logout` ; Escale refuse de toute façon de démarrer si Tailscale est déjà connecté.

## Transport réseau : Tailscale (décision du 2026-12-05)

Alternatives étudiées : VPN OpenVPN/WireGuard du NAS ou d'un routeur Omada, tunnel SSH inverse vers un relais.
Retenu : **Tailscale**.

- Le client n'installe rien : Escale pose et retire Tailscale, sans port ouvert ni côté client ni côté technicien.
- Les VPN de NAS ou de routeur sont faits pour une flotte fixe ; créer puis révoquer un profil par intervention n'est pas automatisable proprement.
- Le tunnel inverse SSH reste une piste de repli (gratuit, mais demande un relais à héberger).
- Coût : Tailscale est payant pour un usage professionnel (quelques euros par utilisateur et par mois ; l'offre gratuite Personal est réservée à un usage non commercial). Si vous utilisez Escale dans une société, prévoyez un plan payant.

## Dépôt public (décision du 2026-12-05)

Le dépôt reste **public**, comme Fixit, MailBridge et les autres outils : un client ou un tiers doit pouvoir lire ce que le programme fait sur son PC, télécharger l'exe et vérifier son SHA-256.

- Aucun secret dans le dépôt, même s'il devenait privé : la clé publique SSH embarquée n'est pas secrète ; le secret OAuth Tailscale et les jetons techniciens vivent dans le broker (n8n).
- Fichiers propres à une organisation : modèles `*.example` versionnés, fichiers réels ignorés par Git (`escale.config.json`, `escale.pub`, `tailscale-acl.hujson`).
- La documentation est écrite pour être utilisable par n'importe qui (voir README), pas seulement par Arobase.

## Ce qui survit à la fin de session (décision du 2026-12-06, version 1.5.0)

- **Conservés sur le poste** : `C:\escale-log.txt` (transparence pour le client) et `C:\fixit-log.txt` (journal de Fixit, qui lui appartient). Le nettoyage d'Escale ne les supprime jamais ; il supprime l'exe de secours, les outils (dont `Fixit.exe`), l'état, le flux d'activité, le compte et le profil temporaires, Tailscale et OpenSSH s'ils ont été installés par Escale.
- **Récupérés avant la fin par le technicien** : `Get-EscaleLogs` télécharge les deux journaux tant que la session est ouverte (le rapport PDF en a besoin). Le technicien doit donc les récupérer **avant** que le client clique sur « Terminer maintenant ».
- **Téléchargement restreint** : seuls les journaux d'Escale et de Fixit peuvent être lus depuis le poste (liste blanche dans l'enveloppe signée) ; aucun autre fichier.
- **Journal de Fixit** : emplacement fixe `C:\fixit-log.txt`. Une option `--journal <chemin>` côté Fixit est possible mais non retenue : l'emplacement connu est ce qui permet la liste blanche et la transparence. À reprendre avec le dépôt `nestyxx/fixit` si le besoin apparaît.

## Distribution du skill (décision du 2026-12-06, version 1.5.0)

Choix d'Alexandre : **plug-in Claude** (`arobase-support`, manifeste `.claude-plugin/plugin.json`, skill dans `skills/support-arobase/`). Le zip est joint à chaque release ; la version du plug-in suit le fichier `VERSION` du skill. Aucune donnée de technicien (jeton, config, clé) n'y entre : le script de construction le vérifie.

## Lien avec Fixit

Escale ouvre l'accès ; Fixit effectue les diagnostics et réparations via `--json --origine=support` et `catalogue.json`. Les deux projets évoluent ensemble : le contrat (options, format JSON, règles de télécommande de `docs/telecommande.md` côté Fixit) est suivi des deux côtés, et toute évolution de l'un est répercutée dans l'autre (README, CHANGELOG, wiki).

## Postes Microsoft Entra ID : compte local temporaire (décision du 2026-12-06, version 1.3.0)

Constat sur un portable Entra ID réel : le journal « OpenSSH/Operational » affiche « Invalid user » pour toutes les formes du nom (nom court, adresse de connexion, `AzureAD\nom`) et coupe la connexion avant l'authentification. sshd tourne en SYSTEM et ne sait pas retrouver ces comptes ; la documentation Microsoft de Windows OpenSSH précise que l'authentification par un compte Entra ID n'est pas prise en charge. Ni le motif `AllowUsers` ni la clé ne sont en cause.

Décision : pour ces postes uniquement, Escale crée un compte local `escale-support` le temps de la session.
- Administrateurs (par SID `S-1-5-32-544`), mot de passe aléatoire jamais affiché ni enregistré, connexion par la seule clé jetable (`PasswordAuthentication no`), pare-feu limité à Tailscale, commandes encadrées par l'enveloppe signée.
- Masqué de l'écran de connexion ; supprimé avec son profil au nettoyage (bouton, croix, expiration, tâche de secours au démarrage).
- Garde-fou : seul un compte dont la description porte le repère « Compte temporaire Escale » est supprimé ; un compte `escale-support` préexistant fait échouer la session sans rien modifier.
- La fenêtre informe le client ; `C:\escale-log.txt` note la création et la suppression.

Alternatives écartées : insister avec d'autres formes de login (sshd ne résout pas le compte) ; utiliser un autre compte administrateur du poste (identité d'un tiers, inconnue d'Escale). Limite connue : une politique de gestion d'appareils (Intune…) pourrait empêcher la création du compte ; non testé sur un poste réel.

## Construction de l'exe (décision du 2026-12-07)

L'adresse du broker est intégrée à la compilation (`ESCALE_BROKER_URL`) : une compilation sans elle donne un exe qui refuse les codes à 6 chiffres (incident de la 1.5.1, corrigé le jour même). Toujours construire avec `scripts/construire-escale.ps1`, qui lit l'adresse hors dépôt, signe, puis vérifie que l'adresse est dans l'exe et que la signature est valide.

## Installation d'OpenSSH Server (décision du 2026-12-07, version 1.6.0)

Même schéma que Tailscale : téléchargement direct chez l'éditeur avec vérification, puis winget, puis (dernier recours) le composant facultatif de Windows. Pour le MSI de Microsoft (Win32-OpenSSH), l'empreinte SHA-256 est figée dans Escale, en plus de la signature : une nouvelle version d'OpenSSH demande donc une nouvelle version d'Escale (constantes de `src/openssh.rs`). Raison : le composant Windows est lent (3 à 20 minutes) et indisponible sur certaines versions (`0x800f081f` sur Windows 11 build 26300), alors que le MSI s'installe en quelques secondes. Le MSI démarre sshd dès son installation et crée une règle de pare-feu entrante : Escale les neutralise aussitôt (voir CHANGELOG 1.6.0).
