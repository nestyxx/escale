# Sécurité

## Modèle
Escale ouvre volontairement un accès administrateur à distance sur le poste d'un client. Il est conçu pour que cet accès soit : **consenti** (clic explicite), **limité dans le temps** (2 h par défaut, 8 h max), **limité en portée réseau** (SSH par clé, uniquement via le réseau privé Headscale, politique qui interdit tout le reste), **entièrement retiré** à la fin, et **journalisé** sans secret.

## Garanties et leurs limites
- Un code à 6 chiffres est faible seul : il n'est sûr que combiné à l'expiration (15 min), l'usage unique, la limitation d'essais et l'audit du broker ([docs/broker.md](docs/broker.md)).
- La clé de pré-autorisation Headscale est à usage unique, éphémère, valable 5 minutes ; interceptée, elle ne donne que l'étiquette `tag:support-client`, qui ne peut rien initier (politique). L'adresse du serveur est renvoyée par le broker, elle n'est pas dans le dépôt.
- Avec un client Tailscale < 1.80 (que Headscale refuse de toute façon), Escale s'arrête avec un message clair plutôt que de passer la clé en argument de processus.
- Un exe non signé est une cible de faux positifs et d'usurpation : ne distribuez qu'un exe signé, avec son SHA-256, depuis une source que vous contrôlez.
- Le compte SSH autorisé est administrateur local : toute action du technicien est possible sur le poste pendant la session. Gouvernez-la (voir `claude-side/CLAUDE.md` : lecture seule par défaut, accord explicite avant toute modification).

## Signaler une vulnérabilité
Ouvrez un signalement privé via l'onglet *Security* du dépôt GitHub (« Report a vulnerability »). Ne publiez pas de détail exploitable dans une issue publique.
