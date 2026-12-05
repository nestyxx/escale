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
