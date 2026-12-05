# Journal des versions

Format : [Semantic Versioning](https://semver.org/lang/fr/). La 1.0.0 sera publiée après validation en conditions réelles.

## [Non publié]
### À faire avant la 1.0.0
- Test réel de bout en bout (installation, connexion SSH, nettoyage complet) sur un poste Windows 11 vierge, puis avec Tailscale/OpenSSH préinstallés.
- Broker n8n et skill `/support-code`.
- Release publique de `Escale.exe` signé.

## [0.3.0] — en cours
### Ajouté
- Saisie d'un **code à 6 chiffres** : Escale l'échange auprès d'un broker HTTPS (contrat dans `docs/broker.md`) contre une clé d'auth Tailscale à usage unique et la clé publique SSH de la session. Réponses d'erreur claires (code inconnu/expiré, déjà utilisé, trop d'essais).
- `--broker-url` et `ESCALE_BROKER_URL` (compilation). La clé publique SSH n'a plus besoin d'être intégrée à l'exe quand le broker la fournit.
- Mode direct conservé : une clé Tailscale `tskey-auth-…` collée à la place du code.
- `claude-side` : utilise le contrat JSON de Fixit 2.3.0 (`--json`, `--origine`, `catalogue.json`).
### Modifié
- ACL : le dépôt public ne contient plus qu'un modèle (`tailscale-acl.example.hujson`, adresses fictives) ; votre `tailscale-acl.hujson` reste local (ignoré par git).
- ACL Tailscale : les techniciens sont identifiés par leur compte (`group:techs`) au lieu du tag `tag:arobase-tech` : meilleur audit, aucun tag à poser sur les postes techniciens.
- En simulation (`--dry-run`), un code à 6 chiffres n'est jamais échangé.

## [0.2.0] — 2026-12-05
- Réécriture en Rust (Tauri 2) : `Escale.exe` unique, fenêtre fixe 380×300, droits administrateur, tâche de secours en SYSTEM, journal sans secret, `--dry-run`, `--cleanup`. 11 tests unitaires.
- Prototype PowerShell déplacé dans `legacy/`.

## [0.1.0] — 2026-12-05
- Prototype PowerShell : durcissement sshd, règle de pare-feu Tailscale seule, clé publique SSH, nettoyage idempotent, ACL Tailscale, fichiers côté Claude, checklist de tests.
