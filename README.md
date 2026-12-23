# Vigie

App macOS de barre de menus : quels serveurs de dev tournent, depuis quel worktree, depuis quand, sur quels ports. Lancer, arrêter, redémarrer, basculer d'un worktree à l'autre.

## Installer

```sh
./build.sh dmg        # dist/Vigie-<version>.dmg
```

Ouvrir le DMG, glisser Vigie dans Applications, lancer l'app : l'icône des serveurs apparaît dans la barre de menus. La commande `vigie` s'installe depuis **Réglages → Général**, dans `~/.local/bin`.

L'app n'est pas notarisée par Apple. Sur un Mac qui a téléchargé le DMG, macOS bloque le premier lancement : **Réglages Système → Confidentialité et sécurité → Ouvrir quand même**. Apple Silicon, macOS 14 ou plus.

L'app s'appelait ServerBar : config, logs et préférences sont repris au premier lancement.

## Développer

```sh
./build.sh            # dist/Vigie.app
./build.sh install    # remplace /Applications/Vigie.app, la relance et installe la commande vigie
xcrun swift test --parallel
```

L'icône se modifie avec Icon Composer (Xcode 26) : `Resources/Vigie.icon`.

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

Le fichier derrière cet écran est `~/.config/vigie/config.json`, relu à chaud s'il est modifié à la main.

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
vigie list [--json]
vigie start [projet][:app] [worktree] [--install] [--force]
vigie restart [projet][:app] [worktree] [--force]
vigie stop [projet][:app] [worktree]     # laisse les serveurs d'un agent actif
vigie open [projet][:app] [worktree]
vigie logs [projet][:app] [worktree] [-f] [-n lignes]
vigie discover                           # projets trouvés, ✓ = suivi
vigie follow [dossier]
vigie unfollow [projet]
```

Sans projet, la commande vise celui du dossier courant, et son worktree : `vigie start` suffit depuis un worktree, `vigie start :play` pour une seule app. `start` ne relance pas un serveur déjà lancé, il affiche son adresse. `--force` remplace aussi le serveur d'un agent encore actif.

Logs : `~/Library/Logs/Vigie/`.
