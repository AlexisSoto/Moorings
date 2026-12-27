# Guide de Moorings

[English](guide.md) · [Accueil du projet](../README.fr.md)

- [Menu](#menu)
- [Quotas](#quotas)
- [Activité et nettoyage](#activité-et-nettoyage)
- [Config](#config)
- [Projets reconnus](#projets-reconnus)
- [Monorepos](#monorepos)
- [Plusieurs commandes](#plusieurs-commandes)
- [Un port par worktree](#un-port-par-worktree)
- [Conteneurs](#conteneurs)
- [Réglages communs](#réglages-communs)
- [Skill pour les agents](#skill-pour-les-agents)
- [Garanties pour les agents](#garanties-pour-les-agents)
- [Terminal](#terminal)
- [Fichiers et réseau](#fichiers-et-réseau)

## Menu

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/menu-dark.png">
    <img src="images/menu-light.png" width="420" alt="Le menu : le projet « shop » sert son worktree checkout sur le port 4000, ses autres worktrees en dessous ; « blog » tourne, « api » est arrêté.">
  </picture>
</p>

- Le nombre dans la barre de menus compte tous les serveurs lancés, projets suivis ou non. L'infobulle donne le détail. Le pourcentage est celui du quota d'abonnement (voir [Quotas](#quotas)).
- **⌃⌥S** ouvre le menu depuis n'importe où : taper un nom (projet, app, worktree, branche), ↑ ↓ pour choisir, ↩ pour lancer ou ouvrir. Le raccourci se change dans les réglages.
- Un projet lancé tient sur deux lignes : le worktree servi, depuis quand, et ses ports, à cliquer pour ouvrir le navigateur. Un projet arrêté tient sur une.
- **▶** relance le dernier choix du projet (worktree et app), ou ouvre la liste la première fois ; **■** arrête. Un clic sur le nom du worktree ouvre la liste pour en changer.
- Le nom du projet le déplie : mémoire, **Logs** (ceux du lancement précédent compris), éditeur, autres worktrees. **⇆** bascule sur un autre worktree à la place de celui qui tourne.
- **Nouveau worktree** (projet déplié, ou clic droit) : taper le nom d'une branche. Si elle n'existe pas, elle est créée depuis la branche de travail (`develop`, `main`, `master`…, ou sa copie sur `origin` si elle est en avance) ; sinon le worktree la reprend, distante comprise. Les fichiers partagés sont liés, puis, au choix, le serveur est lancé et l'éditeur ouvert. Le dossier va avec les autres worktrees du projet, ou dans `<dépôt>-worktrees`, à côté du checkout principal.
- Le checkout principal est affiché sous le nom de sa branche. La recherche et la commande `moorings` le connaissent aussi sous le nom `main`.
- Clic droit sur un port : copier l'adresse, ou l'adresse sur le réseau local pour tester depuis un téléphone. Celle-ci n'est proposée que si le serveur écoute au-delà de `localhost`.
- Mémoire et processeur anormalement élevés : affichés en orange, même projet replié.
- Notification quand un serveur est prêt ou plante pendant que le menu est fermé, avec « Voir les logs » et « Relancer ».
- Notification quand un agent, Claude Code ou Codex, a fini après 30 s de travail ou plus, et quand Claude Code attend ta permission ou ta réponse depuis 10 s, avec « Y aller ». Une pastille orange reste sur l'icône jusqu'à l'ouverture du menu, qui liste ces agents, ceux qui sont bloqués en premier : un clic ramène la fenêtre de l'éditeur ou le terminal où tourne la session, sur l'onglet de la conversation dans VS Code et ses dérivés (Cursor, Windsurf…). Un agent quitte la liste quand on y va, quand on lui répond, ou au bout de 12 h ; **✕** la vide. Codex n'écrit nulle part qu'il attend une permission : il apparaît alors comme au travail. Pour lui, « Y aller » ramène la fenêtre, pas la conversation.
- Dépendances : si le lockfile a changé depuis la dernière installation, le lancement propose de réinstaller.
- Serveurs laissés par des agents terminés : un bouton les arrête tous.
- Après un redémarrage du Mac, le menu propose de relancer les serveurs qui tournaient.
- Le **+** d'un serveur hors projet propose de suivre son dossier ou de le rattacher à un projet existant.

## Quotas

En haut du menu, une ligne par abonnement, Claude et ChatGPT : session et semaine, avec le pourcentage consommé, une barre et l'heure de remise à zéro. Le trait sur la barre marque où en serait une consommation régulière.

- **Bleu** : sous ce rythme. **Orange** : au-dessus, la limite serait atteinte avant la remise à zéro. **Rouge** : 90 % ou plus.
- Au survol : estimation à la remise à zéro ou heure à laquelle la limite serait atteinte, temps restant, limites propres à un modèle, âge des chiffres.
- Dans les réglages : les abonnements à montrer dans le menu et, indépendamment, ce que montre la barre de menus : rien, Claude, ChatGPT ou la moyenne des deux.
- La barre de menus donne la session, ou la semaine si elle est plus proche de sa limite. Dans la moyenne, chaque abonnement compte pour moitié, rythme compris : un abonnement qui s'épuise est compensé par l'autre. Si un seul a répondu, c'est son chiffre.

Les chiffres viennent des commandes `claude` (`/usage`) et `codex` (`app-server`), avec le compte auquel elles sont connectées : Moorings ne lit aucun identifiant. Cette lecture ne consomme pas de quota. Elle a lieu toutes les 2 min menu ouvert ; menu fermé, toutes les 10 min si un agent travaille, 30 min sinon. Ces deux sources ne sont pas garanties par leurs éditeurs : si l'une change, la ligne garde les derniers chiffres, grisés au bout d'une heure, et le survol dit pourquoi.

## Activité et nettoyage

Dernière ligne d'un projet déplié, ou clic droit sur un projet ou un worktree. Une ligne par worktree ou branche : agents en cours et passés, coût, temps de travail, état des PR et MR.

- **Coût** : les tokens au tarif public de l'API ([Anthropic](https://platform.claude.com/docs/en/about-claude/pricing), [OpenAI](https://developers.openai.com/api/docs/pricing)), relectures de cache comprises. C'est une mesure, pas une facture : avec un abonnement, rien de tout ça n'est débité. `> 12 $` : le prix d'une partie des modèles n'est pas connu. Les tarifs sont dans [`Prices.swift`](../Sources/MooringsCore/Prices.swift). Le détail des tokens est dans l'infobulle.
- **Temps** : durée pendant laquelle les agents ont travaillé, sans les longues pauses.
- Une session est comptée selon le dossier et la branche où elle travaille. Un agent lancé depuis le checkout principal qui modifie un autre worktree est donc compté sur le checkout principal.
- **PR et MR** : brouillon, ouverte, checks, approbation, conflits, fusionnée, pour le projet et ses dossiers rattachés. Un clic ouvre la page.
- Un agent « t'attend » s'il a rendu la main depuis moins de 12 h.
- Coûts, temps et agents viennent des sessions Claude Code et Codex de ce Mac. L'index reste en local, dans `~/Library/Application Support/Moorings/`, et garde l'historique des sessions que ces outils effacent.

Les PR et MR sont lues avec `gh` (GitHub) et `glab` (GitLab), selon le dépôt distant. Il faut que ces outils soient installés et connectés. Avec plusieurs comptes `gh`, Moorings essaie le compte actif puis les autres, et retient celui qui a accès au dépôt, sans jamais changer le compte actif. Aucun jeton n'est écrit sur le disque par Moorings. Avec la lecture des quotas, ce sont ses seuls appels au réseau, en lecture.

Un worktree est dit **terminé** quand sa branche est fusionnée (squash compris, si sa PR ou MR le dit) ou que sa branche distante a été supprimée. Déplié, il montre ce qui serait perdu ou non. Deux façons de nettoyer :

- **Supprimer** : proposé seulement s'il n'y a rien à perdre, avec confirmation. Seuls les dossiers régénérables (`node_modules`, `dist`…) et les fichiers `.log` ignorés par git partent sans être signalés. La branche et ses commits sont conservés.
- **Copier pour un agent** : un message prêt à coller, avec la liste, l'état de chaque worktree et les règles à respecter.

## Config

Bouton **+** : les dépôts trouvés sous les dossiers de projets (deux niveaux), ceux où un agent travaille en premier, puis les derniers utilisés avec Claude Code. Un clic suit ou ne suit plus. Commande, install, ports et fichiers à lier sont déduits du dépôt (voir [Projets reconnus](#projets-reconnus)) ; ne plus suivre un projet conserve ses réglages.

**Choisir un dossier…** suit n'importe quel dépôt : si rien n'y dit comment le lancer, Moorings demande la commande.

**Réglages** (roue dentée, ou clic droit sur un projet) : tout s'y modifie et s'enregistre au fil de la frappe. Une valeur invalide est signalée et n'est pas enregistrée.

Le fichier derrière cet écran est `~/.config/moorings/config.json`, relu à chaud s'il est modifié à la main.

| Champ | Rôle |
| --- | --- |
| `path` | Checkout principal. Ses worktrees sont trouvés par `git worktree list`. |
| `subfolder` | Dossier du dépôt où lancer et installer, quand ce n'est pas la racine (`web`). |
| `command` | Commande lancée à la racine du worktree, ou dans `subfolder`, via le shell de login (nvm, `.nvmrc`). Toujours en syntaxe `sh`, même avec fish. |
| `port` | Port fixe : un worktree à la fois, en lancer un autre bascule. Sans `port` : worktrees en parallèle. |
| `parallel` | `true` : worktrees en parallèle malgré un `port` fixe, chacun sur le sien (voir [Un port par worktree](#un-port-par-worktree)). |
| `ports` | Ports habituels d'un projet à plusieurs serveurs : lancer un worktree remplace ceux de l'autre qui les tiennent. |
| `url` | Adresse à ouvrir, `{port}` et `{worktree}` sont remplacés. Défaut : `http://localhost:{port}`. Avec un `port` fixe, elle ne vaut que pour lui. |
| `links` | Fichiers ignorés par git, liés depuis le checkout principal s'ils manquent (`.env`, `certs`). |
| `install` | Lancé une fois par worktree (si `node_modules`, `vendor`, `.venv`… manque), puis sur demande si le lockfile a changé. |
| `commands` | Autres commandes du projet, lancées une par une ou avec lui (voir [Plusieurs commandes](#plusieurs-commandes)). |
| `shared` | Version de `.moorings.json` déjà acceptée ou ignorée, écrit par Moorings (voir [Réglages communs](#réglages-communs)). |
| `folders` | Autres dossiers du même produit (back dans un dépôt séparé, par exemple) : leurs serveurs et l'activité des agents apparaissent dans ce projet. |
| `hidden` | Projet qui n'est plus suivi. |
| `scanRoots` | Dossiers où chercher les projets à suivre. Les serveurs trouvés sous ces dossiers apparaissent dans « Autres serveurs ». |

## Projets reconnus

| Fichiers à la racine | Commande |
| --- | --- |
| Rails (`Gemfile`, `bin/rails`) | `bin/dev` ou `bin/rails server`, port 3000 |
| Laravel (`artisan`) | `composer run dev` ou `php artisan serve` |
| Django (`manage.py`) | `runserver` avec uv, Poetry, Pipenv ou un `venv`, port 8000 |
| Phoenix (`mix.exs`) | `mix phx.server`, port 4000 |
| `package.json` | script `dev`, `start` ou `serve`, avec npm, pnpm, yarn ou bun |
| `Procfile.dev`, `deno.json`, `justfile`, `Taskfile.yml`, `Makefile` | tâche `dev`, `start` ou `serve` |
| `Procfile` | `foreman start` |

Le premier de la liste l'emporte. Si la racine ne dit rien, choisir le sous-dossier du dépôt qui contient l'app : elle y est lancée. Pour tout autre projet, ou un autre choix : la commande se tape au moment de le suivre, ou dans les réglages.

Shells reconnus : zsh, bash, ksh et fish. Avec un autre, les commandes passent par zsh.

**Réglages → Général → Éditeur** : VS Code, Cursor, Windsurf, Antigravity, VSCodium, Zed, Sublime Text, Nova, les IDE JetBrains, Android Studio ou Xcode, parmi ceux qui sont installés.

## Monorepos

Les apps du dépôt peuvent être lancées une par une ou toutes ensemble, chacune depuis le worktree voulu. Ce sont les paquets déclarés dans `workspaces` (`package.json`) ou `pnpm-workspace.yaml`, `apps/*` à défaut, qui ont un script `dev`. Ceux dont ce script ne fait que recompiler (`tsc --watch`, `tsup`…) sont laissés de côté : ce sont des bibliothèques. Lancer `play` depuis un autre worktree n'arrête que le serveur qui tient le port de `play`.

Un serveur lancé depuis n'importe quel sous-dossier du dépôt ou d'un de ses worktrees appartient au projet, même si le worktree a été supprimé depuis. Un dépôt séparé se rattache avec `folders`.

## Plusieurs commandes

Un worker, une base de données, un second serveur : **Réglages → Autres commandes**, ou `commands` dans la config.

```json
"commands": [
  { "name": "worker", "command": "npm run worker", "together": true },
  { "name": "db", "command": "docker compose up db", "port": 5432, "together": true },
  { "name": "studio", "command": "npm run studio", "port": 4983 }
]
```

- Chacune se lance seule, dans le menu ou par son nom (`moorings start boutique:worker`), dans le même dossier et avec les mêmes fichiers liés que le projet. Elle a son propre log.
- Sans `port`, c'est un worker : Moorings n'attend pas d'adresse, et il en tourne un par worktree.
- `together` : lancée et arrêtée avec le projet, et déplacée avec lui quand on bascule. Si son port est déjà tenu par un serveur du projet, celui-ci est gardé.
- Une commande qui porte le nom d'une app du monorepo la remplace.

## Un port par worktree

Un projet au port fixe ne sert qu'un worktree à la fois. Pour en comparer plusieurs : **Réglages → Worktrees → En parallèle, un port fixe chacun**, ou `parallel` dans la config.

```json
"command": "npm run dev -- --port {port}",
"port": 5173,
"parallel": true,
"url": "http://{worktree}.localhost:{port}"
```

- Le checkout principal garde `port`. Chaque autre worktree a le sien, entre 20000 et 29999, calculé d'après son chemin : il garde la même adresse d'un lancement à l'autre.
- La commande le reçoit dans la variable `PORT`, que lisent Next.js, Rails, Express et d'autres. Pour ceux qui l'ignorent, comme Vite, mettre `{port}` dans la commande.
- `{worktree}` dans `url`, facultatif, est remplacé par le nom du dossier. Les cookies ne tiennent pas compte du port : sur `localhost`, se connecter dans un worktree déconnecte souvent l'autre, pas avec un nom chacun. Le serveur doit accepter ce nom (`allowedHosts`, `allowedDevOrigins`…).
- Ce qui attend une adresse précise (retour OAuth, CORS) ne marche que depuis le checkout principal, sauf à autoriser les autres.
- Les autres commandes et les `ports` habituels gardent leurs ports : une base est partagée entre les worktrees.

## Conteneurs

Un projet déplié montre aussi les conteneurs lancés par Docker Compose depuis un de ses worktrees ou dossiers rattachés, avec leurs ports : ceux de Docker Desktop, OrbStack ou de tout moteur local derrière la commande `docker`. Un clic les arrête, après confirmation ; leurs données restent. Un conteneur lancé à la main (`docker run`) n'indique pas son projet et n'apparaît pas.

Pour qu'un conteneur suive le projet, en faire une de ses [commandes](#plusieurs-commandes) (`docker compose up db`, sans `-d`) avec son port. L'arrêter laisse à Compose le temps d'arrêter ses conteneurs.

## Réglages communs

Un dépôt peut dire lui-même comment on y travaille, dans un `.moorings.json` commité à sa racine :

```json
{
  "command": "pnpm dev",
  "install": "pnpm install",
  "port": 5173,
  "links": [".env"],
  "commands": [{ "name": "worker", "command": "pnpm worker", "together": true }]
}
```

- Champs possibles, tous facultatifs : `command`, `subfolder`, `install`, `port`, `parallel`, `ports`, `url`, `links` et `commands`, avec le même sens que dans la config. **Réglages → Réglages communs** l'écrit à partir des tiens ; à toi de le relire et de le commiter.
- Ce n'est qu'une proposition. Moorings montre dans le menu tout ce qui changerait, commandes en entier, et n'utilise rien avant **Utiliser**. **Ignorer** garde tes réglages. Si le fichier change, la question est reposée.
- Ce que le fichier ne mentionne pas reste comme tu l'as réglé.
- Un fichier est refusé si un chemin sort du dépôt, ou si un texte contient un retour à la ligne ou un caractère invisible. La raison est affichée dans les réglages du projet.
- Dans un terminal, `moorings follow` affiche la proposition et `moorings follow --shared` l'accepte.

## Skill pour les agents

**Réglages → Général → Agents** liste les agents de code trouvés sur le Mac, tous activés tant que tu n'en désactives pas : Claude Code, Codex, Cursor, Gemini CLI, Antigravity, Qwen Code, Kimi Code, OpenCode, GitHub Copilot CLI, CodeBuddy, Qoder, iFlow, Crush, Goose et Aider. Les notifications, l'activité et les coûts n'existent que pour Claude Code et Codex. Moorings n'arrête jamais le processus d'un agent, activé ou non.

La **Skill pour les agents**, au même endroit, leur apprend à passer par la commande `moorings` : regarder ce qui tourne avant de lancer un serveur, lire ses logs, ne pas prendre le port d'un autre worktree sans demander, ne pas utiliser `--force` de leur propre chef.

Elle s'écrit dans `~/.claude/skills/moorings` pour Claude Code et dans `~/.agents/skills/moorings`, le dossier que les autres partagent, seulement pour ceux qui sont activés, et ne remplace jamais une skill `moorings` que tu aurais écrite. Pour la retirer, supprimer ces dossiers.

**Autorisations** : tu peux autoriser d'avance `moorings list`, `moorings logs` et `moorings activity`, qui ne lancent rien. Pas `moorings *` : `start`, `restart` et `new --start` lancent le script `dev` tel qu'il est écrit dans le worktree, qu'un agent ou une branche distante peut avoir changé. C'est la même confiance que pour `npm run dev`. `follow --command` et `follow --shared`, qui choisissent les commandes, sont refusés hors d'un terminal ; un agent qui dispose d'un vrai terminal peut passer outre.

## Garanties pour les agents

- Aucun `checkout`, `stash` ou suppression de branche. Deux écritures git, sans `--force` et seulement à ta demande : `git worktree add`, avec la nouvelle branche si elle n'existe pas, et `git worktree remove`, après confirmation. Aucun `fetch`. Lectures avec `GIT_OPTIONAL_LOCKS=0` : pas d'`index.lock` posé pendant un commit d'agent.
- Un arrêt vise l'arbre exact du serveur (pid + heure de démarrage), jamais un groupe de processus : les agents partagent celui de VS Code.
- Basculer n'arrête que les serveurs du même projet qui tiennent les ports à reprendre. Les autres serveurs d'agents restent en place.
- Confirmation demandée si le serveur a été lancé par une session Claude encore active.
- Aucune commande d'un `.moorings.json` n'est lancée avant que tu l'aies acceptée.
- Chercher des projets ne lance rien de ce qu'ils contiennent. Leurs fichiers sont lus jusqu'à une taille limite, et une app dont le nom contient une apostrophe, une barre oblique inverse ou un caractère invisible n'est pas proposée : ce nom fait partie de la commande.
- Un lien (`.env`…) n'est jamais créé si git ne l'ignore pas dans ce worktree.

## Terminal

```sh
moorings list [--json]
moorings start [projet][:app] [worktree] [--install] [--force]
moorings restart [projet][:app] [worktree] [--force]
moorings stop [projet][:app] [worktree]     # laisse les serveurs d'un agent actif
moorings open [projet][:app] [worktree]
moorings logs [projet][:app] [worktree] [-f] [-n lignes]
moorings new [projet][:app] <branche> [--from base] [--start]
moorings discover                           # projets trouvés, ✓ = suivi
moorings follow [dossier] [--command commande] [--shared]
moorings unfollow [projet]
moorings activity [projet] [worktree] [--days jours] [--json]
```

Sans projet, la commande vise celui du dossier courant, et son worktree : `moorings start` suffit depuis un worktree, `moorings start :play` pour une seule app. `start` ne relance pas un serveur déjà lancé, il affiche son adresse. `--force` remplace aussi le serveur d'un agent encore actif.

`moorings new` crée un worktree comme le menu et affiche son dossier : `cd "$(moorings new feat/panier)"`. Avec `--start`, il lance aussi le serveur.

`moorings activity` donne tout ce que Moorings sait : agents ouverts, puis coût, tokens, temps, PR et MR de chaque branche. Sans projet : tous, même depuis le dossier de l'un d'eux. `--days 7` se limite aux sept derniers jours. `--json` ajoute les sessions, les modèles, le détail par jour et ce qui empêche de supprimer un worktree, de quoi laisser un agent ou un script faire un bilan.

## Fichiers et réseau

| Où | Quoi |
| --- | --- |
| `~/.config/moorings/config.json` | Projets et réglages. `MOORINGS_CONFIG` désigne un autre fichier. |
| `~/Library/Application Support/Moorings/` | Index de l'activité, dépendances installées par worktree, derniers quotas lus, nom du compte `gh` qui a accès à chaque dépôt. |
| `~/Library/Logs/Moorings/` | Logs des serveurs, celui du lancement précédent compris. |
| `~/.local/bin/moorings` | Lien vers l'app, si la commande est installée. |
| `~/.claude/skills/moorings`, `~/.agents/skills/moorings` | Skill pour les agents, si elle est installée. |

Moorings n'a ni serveur, ni compte, ni télémétrie. Ses seuls appels au réseau passent par des outils déjà connectés sur le Mac, en lecture : `gh` et `glab` pour les PR et MR, `claude` et `codex` pour les quotas.

L'app s'appelait Vigie : config, logs et préférences sont repris au premier lancement.

Pour désinstaller : quitter Moorings, puis supprimer l'app et les fichiers ci-dessus.
