# Décisions de conception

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
