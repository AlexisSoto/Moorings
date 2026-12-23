# ServerBar

App macOS de barre de menus : quels serveurs de dev tournent, depuis quel worktree, depuis quand, sur quels ports. Lancer, arrêter, redémarrer, basculer d'un worktree à l'autre.

```sh
./build.sh            # dist/ServerBar.app
./build.sh install    # copie dans ~/Applications et (re)lance
xcrun swift test --parallel
```

## Config

Bouton **+** : les dépôts trouvés sous `scanRoots` (deux niveaux), ceux où un agent travaille en premier, puis les derniers utilisés avec Claude Code. Un clic suit ou ne suit plus. Commande, install, ports et fichiers à lier sont déduits du dépôt ; ne plus suivre un projet conserve ses réglages.

Pour ajuster : `~/.config/server-bar/config.json`, relue à chaud.

| Champ | Rôle |
| --- | --- |
| `path` | Checkout principal. Ses worktrees sont trouvés par `git worktree list`. |
| `command` | Commande lancée dans le worktree, via le shell de login (nvm, `.nvmrc`). |
| `port` | Port fixe : un worktree à la fois, en lancer un autre bascule. Sans `port` : worktrees en parallèle. |
| `ports` | Ports habituels d'un projet à plusieurs serveurs : lancer un worktree remplace ceux de l'autre qui les tiennent. |
| `url` | Adresse à ouvrir, `{port}` est remplacé. Défaut : `http://localhost:{port}`. |
| `links` | Fichiers ignorés par git, liés depuis le checkout principal s'ils manquent (`.env`, `certs`). |
| `install` | Lancé seulement si `node_modules` manque. |
| `hidden` | Projet qui n'est plus suivi. |
| `scanRoots` | Dossiers où chercher les projets à suivre. Les serveurs trouvés sous ces dossiers apparaissent dans « Autres serveurs ». |

## Monorepos

Les dossiers `apps/*` qui ont un script `dev` peuvent être lancés un par un ou tous ensemble, chacun depuis le worktree voulu. Lancer `play` depuis un autre worktree n'arrête que le serveur qui tient le port de `play`.

## Garanties pour les agents

- Aucun `checkout`, `stash` ou autre écriture git. Lectures avec `GIT_OPTIONAL_LOCKS=0` : pas d'`index.lock` posé pendant un commit d'agent.
- Un arrêt vise l'arbre exact du serveur (pid + heure de démarrage), jamais un groupe de processus : les agents partagent celui de VS Code.
- Basculer n'arrête que les serveurs du même projet qui tiennent les ports à reprendre. Les autres serveurs d'agents restent en place.
- Confirmation demandée si le serveur a été lancé par une session Claude encore active.
- Un lien (`.env`…) n'est jamais créé si git ne l'ignore pas dans ce worktree.

## Terminal

```sh
ServerBar list
ServerBar discover                    # projets trouvés, ✓ = suivi
ServerBar follow <dossier>
ServerBar unfollow <projet>
ServerBar start <projet>[:app] [worktree]
ServerBar stop <projet>[:app] [worktree]    # laisse les serveurs d'un agent actif
```

Le binaire est dans `ServerBar.app/Contents/MacOS/`. Logs : `~/Library/Logs/ServerBar/`.
