# ServerBar

App macOS de barre de menus : quels serveurs de dev tournent, depuis quel worktree, depuis quand, sur quels ports. Lancer, arrêter, redémarrer, basculer d'un worktree à l'autre.

```sh
./build.sh            # dist/ServerBar.app
./build.sh install    # copie dans ~/Applications, (re)lance, et installe la commande serverbar dans ~/.local/bin
xcrun swift test --parallel
```

## Menu

- **⌃⌥S** ouvre le menu depuis n'importe où : taper un nom (projet, app, worktree, branche), ↑ ↓ pour choisir, ↩ pour lancer ou ouvrir. Le raccourci se change dans les réglages.
- **Lancer** relance le dernier choix du projet (worktree et app). La flèche à côté ouvre la liste complète.
- Clic droit sur un port : copier l'adresse, ou l'adresse sur le réseau local pour tester depuis un téléphone. Celle-ci n'est proposée que si le serveur écoute au-delà de `localhost`.
- Mémoire de chaque serveur, processeur compris quand il travaille ; en orange quand c'est anormalement élevé.
- **Logs** dans le menu, avec ceux du lancement précédent.
- Notification quand un serveur est prêt ou plante pendant que le menu est fermé, avec « Voir les logs » et « Relancer ».
- Dépendances : si le lockfile a changé depuis la dernière installation, le lancement propose de réinstaller.
- Serveurs laissés par des agents terminés : un bouton les arrête tous.
- Après un redémarrage du Mac, le menu propose de relancer les serveurs qui tournaient.

## Config

Bouton **+** : les dépôts trouvés sous les dossiers de projets (deux niveaux), ceux où un agent travaille en premier, puis les derniers utilisés avec Claude Code. Un clic suit ou ne suit plus. Commande, install, ports et fichiers à lier sont déduits du dépôt ; ne plus suivre un projet conserve ses réglages.

**Réglages** (roue dentée, ou clic droit sur un projet) : tout s'y modifie et s'enregistre au fil de la frappe. Une valeur invalide est signalée et n'est pas enregistrée.

Le fichier derrière cet écran est `~/.config/server-bar/config.json`, relu à chaud s'il est modifié à la main.

| Champ | Rôle |
| --- | --- |
| `path` | Checkout principal. Ses worktrees sont trouvés par `git worktree list`. |
| `command` | Commande lancée dans le worktree, via le shell de login (nvm, `.nvmrc`). |
| `port` | Port fixe : un worktree à la fois, en lancer un autre bascule. Sans `port` : worktrees en parallèle. |
| `ports` | Ports habituels d'un projet à plusieurs serveurs : lancer un worktree remplace ceux de l'autre qui les tiennent. |
| `url` | Adresse à ouvrir, `{port}` est remplacé. Défaut : `http://localhost:{port}`. |
| `links` | Fichiers ignorés par git, liés depuis le checkout principal s'ils manquent (`.env`, `certs`). |
| `install` | Lancé si `node_modules` manque, ou sur demande si le lockfile a changé. |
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
serverbar list [--json]
serverbar start [projet][:app] [worktree] [--install] [--force]
serverbar restart [projet][:app] [worktree] [--force]
serverbar stop [projet][:app] [worktree]     # laisse les serveurs d'un agent actif
serverbar open [projet][:app] [worktree]
serverbar logs [projet][:app] [worktree] [-f] [-n lignes]
serverbar discover                           # projets trouvés, ✓ = suivi
serverbar follow [dossier]
serverbar unfollow [projet]
```

Sans projet, la commande vise celui du dossier courant, et son worktree : `serverbar start` suffit depuis un worktree, `serverbar start :play` pour une seule app. `start` ne relance pas un serveur déjà lancé, il affiche son adresse. `--force` remplace aussi le serveur d'un agent encore actif.

Logs : `~/Library/Logs/ServerBar/`.
