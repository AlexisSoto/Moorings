# Vigie

[English](README.md)

App macOS de barre de menus : quels serveurs de dev tournent, depuis quel worktree git, depuis quand, sur quels ports. Lancer, arrêter, redémarrer, basculer d'un worktree à l'autre.

Pour qui travaille sur plusieurs branches à la fois, seul ou avec des agents (Claude Code, Codex) qui lancent chacun leur serveur.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-dark.png">
    <img src="docs/images/menu-light.png" width="420" alt="Le menu : le projet « shop » sert son worktree checkout sur le port 4000, ses autres worktrees en dessous ; « blog » tourne, « api » est arrêté.">
  </picture>
</p>

## Fonctions

- **Tous les serveurs d'un coup d'œil**, qui que ce soit qui les ait lancés : toi, Vigie ou un agent. Un clic ouvre le navigateur, les logs ou l'éditeur.
- **Un worktree à la place d'un autre**, sur le même port, ou plusieurs en parallèle avec un port chacun.
- **Nouveau worktree** depuis le menu ou le terminal : branche, dossier, `.env` et dépendances compris.
- **Rien à régler pour les projets courants** : Node, monorepos, Rails, Laravel, Django, Phoenix, `Procfile`, `Makefile`… Pour les autres, une commande suffit.
- **Agents** : une notification quand l'un d'eux a fini ou t'attend, et un clic pour y revenir. Leur coût et leur temps de travail par branche, avec l'état des PR et MR.
- **Nettoyage** des worktrees terminés, seulement s'il n'y a rien à perdre.
- **Workers, bases de données et conteneurs** avec le projet.
- **Quotas Claude et ChatGPT** dans la barre de menus, si tu veux.
- **Une commande `vigie`** qui fait la même chose, pour toi et pour tes agents.

Le [guide](docs/guide.fr.md) détaille tout.

## Installer

macOS 14 ou plus, Apple Silicon ou Intel. En français sur un Mac en français, en anglais ailleurs ; la langue se change dans **Réglages Système → Général → Langue et région → Applications**.

**Depuis une release** : télécharger le DMG sur la [page des releases](https://github.com/AlexisSoto/vigie/releases) et glisser Vigie dans Applications.

**Depuis les sources**, avec Xcode 26 ou plus :

```sh
git clone https://github.com/AlexisSoto/vigie.git
cd vigie
./build.sh install
```

Le script remplace `/Applications/Vigie.app`, l'ouvre, et installe la commande `vigie` dans `~/.local/bin`.

## Premiers pas

1. Cliquer sur l'icône de la barre de menus, puis sur **+** : Vigie liste les dépôts qu'il trouve. Cliquer sur ceux à suivre.
2. **▶** lance le serveur. La première fois, choisir le worktree.
3. **⌃⌥S** ouvre le menu depuis n'importe où : taper un nom, puis ↩.

Ou dans un terminal, depuis n'importe quel worktree :

```sh
vigie follow          # suivre ce dépôt
vigie start           # lancer son serveur depuis ce worktree
vigie logs -f
vigie new feat/panier # nouveau worktree sur une nouvelle branche
```

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/activity-dark.png">
    <img src="docs/images/activity-light.png" width="420" alt="La page d'activité de « shop » : pour chaque branche, les agents qui y ont travaillé, combien de temps et à quel coût.">
  </picture>
</p>

## Ce que Vigie fait sur ton Mac

- Ni serveur, ni compte, ni télémétrie. Les seuls appels au réseau passent par des outils où tu es déjà connecté, en lecture : `gh`, `glab`, `claude` et `codex`.
- Aucun `git checkout`, `stash` ou `fetch`, aucune suppression de branche, jamais de `--force` avec git.
- Rien de ce que contient un dépôt n'est lancé avant que tu le suives, et les réglages qu'il propose ne s'appliquent qu'une fois acceptés.

En détail : [garanties](docs/guide.fr.md#garanties-pour-les-agents), [fichiers et réseau](docs/guide.fr.md#fichiers-et-réseau), [politique de sécurité](SECURITY.md) (en anglais).

## Contribuer

Bugs, idées et pull requests sont bienvenus, en français ou en anglais : voir [CONTRIBUTING.md](CONTRIBUTING.md). Les changements sont dans [CHANGELOG.md](CHANGELOG.md).

## Licence

[MIT](LICENSE). Vigie est un projet indépendant, sans lien avec Anthropic, OpenAI, GitHub, GitLab ou Docker.
