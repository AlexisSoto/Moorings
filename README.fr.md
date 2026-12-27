# Moorings

[![Release](https://img.shields.io/github/v/release/AlexisSoto/moorings)](https://github.com/AlexisSoto/moorings/releases/latest)
[![CI](https://github.com/AlexisSoto/moorings/actions/workflows/ci.yml/badge.svg)](https://github.com/AlexisSoto/moorings/actions/workflows/ci.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-lightgrey)](#installer)
[![Licence : MIT](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)

[English](README.md)

**Voir et piloter tous les serveurs de dev du Mac depuis la barre de menus : lequel tourne, depuis quel worktree git, sur quel port.**

<p align="center">
  <img src="docs/images/switch-worktree.gif" width="460" alt="Dans le menu, un clic fait passer le projet « shop » du worktree checkout au worktree search, sur le même port 4000. Un autre clic lance « api ».">
</p>

## Pourquoi

Avec les worktrees git, plusieurs branches d'un projet sont ouvertes à la fois, chacune dans son dossier. Ajoute des agents (Claude Code, Codex) qui lancent chacun leur serveur, et des questions simples deviennent compliquées :

- Qu'est-ce qui tourne sur le port 3000, et depuis quelle branche ?
- Ce serveur est-il à moi, ou oublié par un agent qui a fini il y a une heure ?
- Comment voir une autre branche sans chercher le bon terminal ?

Moorings y répond à un seul endroit, et fait la bascule à ta place.

## Ce que tu peux faire avec

### Voir ce qui tourne, et changer de branche en un clic

Chaque projet montre le worktree qu'il sert, depuis quand, et son port : un clic dessus ouvre le navigateur. **⇆** arrête le serveur et lance celui d'un autre worktree sur le même port : favoris, cookies et callbacks continuent de marcher. Un projet peut aussi servir plusieurs worktrees en parallèle, avec un port chacun.

### Commencer une branche sans les corvées

Tape un nom. Moorings crée la branche et son worktree, relie les fichiers ignorés par git (`.env`, certificats), installe les dépendances et lance le serveur.

<p align="center">
  <img src="docs/images/new-worktree.gif" width="460" alt="Un clic sur « New worktree », « feat/gift-cards » est tapé, et le projet tourne depuis ce nouveau worktree.">
</p>

### Savoir quand un agent a besoin de toi

Une notification prévient quand Claude Code ou Codex a fini, ou quand Claude Code attend ton autorisation. Un clic ramène à sa fenêtre. Les serveurs laissés par des agents qui ont fini s'arrêtent d'un coup.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/agents-dark.png">
    <img src="docs/images/agents-light.png" width="420" alt="Le menu liste deux agents qui attendent : « Checkout in one page » demande une autorisation, « Typo-tolerant search » a fini.">
  </picture>
</p>

### Suivre chaque branche jusqu'à la fusion

Pour chaque branche : les agents qui y ont travaillé, combien de temps, ce qu'ils coûteraient au prix de l'API, et l'état de sa PR ou MR. Une fois fusionnée, Moorings propose de supprimer le worktree, seulement s'il n'y a rien à perdre.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/activity-dark.png">
    <img src="docs/images/activity-light.png" width="420" alt="La page d'activité de « shop » : pour chaque branche, les agents qui y ont travaillé, combien de temps et à quel coût.">
  </picture>
</p>

### Et aussi

- **Workers, bases de données et conteneurs** lancés avec le projet.
- **Quotas Claude et ChatGPT** dans la barre de menus, si tu veux.
- **Une commande `moorings`** qui fait la même chose dans un terminal, pour toi et pour tes agents.

## Comment ça marche

1. **Tu suis un projet.** Moorings trouve sa commande de lancement dans le dépôt : Node, monorepos, Rails, Laravel, Django, Phoenix, `Procfile`, `Makefile`… Pour les autres, il suffit de taper une commande.
2. **Elle regarde ce qui tourne.** Moorings demande à macOS quels processus écoutent sur un port et depuis quel dossier, puis relie ce dossier à un worktree git. Elle montre donc aussi les serveurs lancés dans un terminal ou par un agent : rien à envelopper, rien à ajouter au projet.
3. **Elle lance et arrête à ta place**, avec ton shell et tes versions (nvm, `.nvmrc`…). Les serveurs vivent leur vie : quitter Moorings ne les arrête pas.

Le [guide](docs/guide.fr.md) détaille tout.

## Installer

macOS 14 ou plus, Apple Silicon ou Intel. En français, anglais, espagnol ou chinois : la langue de ton Mac, ou celle choisie dans les réglages.

**Avec Homebrew** : `brew install --cask AlexisSoto/tap/moorings`

**Depuis une release** : télécharger le DMG sur la [page des releases](https://github.com/AlexisSoto/moorings/releases) et glisser Moorings dans Applications.

**Depuis les sources**, avec Xcode 26 ou plus :

```sh
git clone https://github.com/AlexisSoto/moorings.git
cd moorings
./build.sh install
```

Le script remplace `/Applications/Moorings.app`, l'ouvre, et installe la commande `moorings` dans `~/.local/bin`.

## Premiers pas

1. Cliquer sur l'icône de la barre de menus, puis sur **+** : Moorings liste les dépôts qu'il trouve. Cliquer sur ceux à suivre.
2. **▶** lance le serveur. La première fois, choisir le worktree.
3. **⌃⌥S** ouvre le menu depuis n'importe où : taper un nom, puis ↩.

Ou dans un terminal, depuis n'importe quel worktree :

```sh
moorings follow          # suivre ce dépôt
moorings start           # lancer son serveur depuis ce worktree
moorings logs -f
moorings new feat/panier # nouveau worktree sur une nouvelle branche
```

## Ce que Moorings fait sur ton Mac

- Ni serveur, ni compte, ni télémétrie. Les seuls appels au réseau passent par des outils où tu es déjà connecté, en lecture : `gh`, `glab`, `claude` et `codex`.
- Aucun `git checkout`, `stash` ou `fetch`, aucune suppression de branche, jamais de `--force` avec git.
- Rien de ce que contient un dépôt n'est lancé avant que tu le suives, et les réglages qu'il propose ne s'appliquent qu'une fois acceptés.

En détail : [garanties](docs/guide.fr.md#garanties-pour-les-agents), [fichiers et réseau](docs/guide.fr.md#fichiers-et-réseau), [politique de sécurité](SECURITY.md) (en anglais).

## Contribuer

Bugs, idées et pull requests sont bienvenus, en français ou en anglais : voir [CONTRIBUTING.md](CONTRIBUTING.md). Les changements sont dans [CHANGELOG.md](CHANGELOG.md).

## Licence

[MIT](LICENSE). Moorings est un projet indépendant, sans lien avec Anthropic, OpenAI, GitHub, GitLab ou Docker.
