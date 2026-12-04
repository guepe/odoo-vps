# Interface terminal de la plateforme (OpenTUI)

🇫🇷 Français · [🇬🇧 English](README.md)

Un seul écran, pilotable au clavier, avec sept actions qui ne restaurent ni ne
démarrent rien : **Vérifier la configuration**, **Lister les sauvegardes S3**,
**Lister les images sauvegardées**, **Afficher un plan de restauration** (par
composant), **Vérifier les services démarrés** (`verify`), **Journal des tests de
restauration** et **Journal de reprise** (`apply`, `start`, `stop`, `verify`). Le journal
affiche la sortie et le code de retour.

`verify` contrôle la plateforme déjà démarrée (racine du profil) : ses conteneurs
sont en marche et répondent en HTTP, sans Caddy ni DNS (le contrôle de Caddy,
`verify --only caddy`, reste à la ligne de commande). Il n'écrit qu'une ligne,
dans `backups/restore-runs.log`. Il prend le même ensemble que le plan (l'identifiant
ne sert qu'au journal) ; `s` et `o` choisissent le site et le composant (`tous` et
`socle` contrôlent Odoo, CouchDB et le site). `apply`, `start` et `stop` restent à la
ligne de commande : voir [platform/REPRISE.fr.md](../platform/REPRISE.fr.md).

Deux modes, toujours annoncés par un bandeau :

| Mode | Lancement | Ce qui se passe |
|---|---|---|
| **DÉMO** (défaut) | `bun run demo` | Sorties synthétiques. Aucun script lancé, ni Docker, ni S3, ni serveur. |
| **RÉEL** | `bun run start --profile <nom>` | Lance les scripts du dépôt, en lecture seule, sur la machine où tourne l'interface. |

## Installer et lancer

Prérequis : [Bun](https://bun.sh) ≥ 1.3, uniquement sur la machine qui exécute
l'interface. Rien à installer dans les conteneurs ni sur un serveur de production
qui n'utilise pas l'interface.

```bash
cd tui
bun install
bun run demo            # mode DÉMO
```

### Langue

La langue se choisit avec la variable d'environnement `ODOO_VPS_LANG` (`fr` ou `en`,
insensible à la casse), lue une fois au démarrage. Absente ou avec une valeur
inconnue, l'interface est en français : l'existant ne change pas. Elle couvre
l'interface, les libellés, les verdicts et les erreurs, y compris la sous-commande
`init`.

```bash
ODOO_VPS_LANG=en bun run demo
ODOO_VPS_LANG=en bun run start --profile staging
ODOO_VPS_LANG=en ./odoo-vps-tui-linux-x64 --profile staging
```

L'interface transmet sa langue aux scripts qu'elle lance. Les actions « check »,
« list » et « images » la suivent (`scripts/check-platform.sh` et
`scripts/platform-fetch.sh` ; l'interface reconnaît la ligne de site `wp-<site>`
dans les deux langues). « plan » et « verify » non : `platform-restore.sh` et
`platform-restore-test.sh` affichent encore leurs propres messages en français
(seuls les messages communs de `scripts/lib/platform.sh` sont en anglais), et leur
sortie, affichée telle quelle dans le journal, le reste même avec `ODOO_VPS_LANG=en`. Le mode démo imite cette sortie : ses lignes restent
donc aussi en français. Les scripts sont traduits progressivement, avec la même
variable, voir [SCRIPTS.fr.md](../SCRIPTS.fr.md#langue).

### Mode réel (VM de test ou staging)

```bash
cd tui
bun run start init --profile staging --racine /srv/odoo-vps --site blog   # crée profiles.json
bun run start --profile staging
```

La sous-commande `init` écrit seulement le fichier de profils (ignoré par git), sans
ouvrir l'interface ni lancer de script. Avec le binaire compilé :
`./odoo-vps-tui-linux-x64 init --profile prod`.

| Option | Rôle |
|---|---|
| `--profile <nom>` | Obligatoire : profil à créer ou mettre à jour. |
| `--racine <chemin>` | Racine de la plateforme. Sans option : `/srv/docker` ou `/srv/odoo-vps`, si un seul contient un `.env` ; sinon la commande le demande. |
| `--site <nom>` | Site WordPress. Sans option : l'unique `<racine>/wordpress/*/site.env` ; s'il y en a zéro ou plusieurs, la commande les liste et le demande. |
| `--racine-plan <chemin>` | Racine vierge pour le plan (facultatif). |
| `--profiles <fichier>` | Autre fichier de profils (défaut : `profiles.json` à côté de `build/` ou dans `tui/`). |
| `--force` | Remplacer un profil existant dont les valeurs diffèrent. |

La commande est idempotente : même profil = « déjà à jour », profil différent refusé sans
`--force`, les autres profils du fichier ne sont jamais touchés. À la main, c'est toujours
possible : `cp profiles.example.json profiles.json`, puis adapter.

Un profil décrit la cible :

| Champ | Rôle |
|---|---|
| `racine` | Racine préparée de la plateforme : vérification, sauvegardes, journal des tests. |
| `racinePlan` | Racine **vierge** pour le plan (défaut : `racine`). Sur une racine où le site existe déjà, le plan répond « NON PRÊT » : c'est voulu. |
| `site` | Site WordPress par défaut. Les sites de la racine (`<racine>/wordpress/*/site.env`) sont détectés au lancement ; `s` permet d'en changer. |
| `ensemble` | `latest`, un identifiant sous `<racinePlan>/backups/`, ou un chemin absolu d'ensemble déjà récupéré. Défaut : `latest`. |

Le plan lit un ensemble **local** : il ne va pas chercher S3. Récupérer d'abord
l'ensemble à la main (`scripts/platform-fetch.sh <racinePlan> <identifiant>`), ou
viser un ensemble déjà présent.

### Binaire autonome (sans installer Bun sur la machine cible)

Un binaire embarque Bun et l'interface (100 à 135 Mo). Le plus simple : le
télécharger dans la [release GitHub](https://github.com/guepe/odoo-vps/releases)
(archive Linux x86_64 avec les scripts, `odoo-vps-v<version>-linux-x64.tar.gz`, et sa somme
de contrôle). Pour le compiler soi-même, sur une autre machine que la cible, puis le
copier là où seuls les scripts du dépôt sont requis :

```bash
cd tui
bun install --no-save --os='*' --cpu='*'   # ajoute les parties natives de toutes les plateformes (ne modifie pas bun.lock)
bun run build bun-linux-x64           # produit build/odoo-vps-tui-linux-x64
bun run build                         # binaire de la machine courante
```

Sur la machine cible (`uname -m` donne `x86_64` pour la cible `bun-linux-x64` ;
pour `aarch64`, compiler `bun-linux-arm64`) :

```bash
chmod +x odoo-vps-tui-linux-x64
./odoo-vps-tui-linux-x64 --repo /chemin/du/depot --profiles /chemin/profiles.json --profile staging
```

Sans `--repo`, le dépôt est déduit de l'emplacement du binaire (`<dépôt>/tui/build/`).
Le dossier `build/` est ignoré par git. Le binaire Linux a été exécuté et validé
sur la VM de test (Ubuntu 24.04).

## Clavier

| Touche | Effet |
|---|---|
| `↑` / `↓` (ou `k` / `j`) | choisir une action |
| `Entrée` | lancer l'action ; sur la synthèse : tout actualiser |
| `x` | interrompre l'action en cours (mode réel) |
| `s` | site suivant (vérification : état du site ; plan : `wordpress:<site>`) |
| `o` | composant du plan : tous, socle, couchdb, odoo, wordpress |
| `c` | cas réussi / cas bloqué (mode démo) |
| `t` | thème sombre (défaut) / clair ; un clic sur l'icône du bandeau (☾ sombre, ☀ clair) fait la même chose |
| `b` | replier / déplier le menu (un clic sur ☰ aussi) |
| `q` ou `Ctrl+C` | quitter (interrompt l'action en cours) |

## L'écran

> L'interface existe en français (défaut) et en anglais, voir [Langue](#langue).
> Les libellés cités ici sont les français ; en anglais, ils se lisent autrement.

- **Synthèse** : écran d'ouverture (première entrée du menu, icône ◈). Une ligne par
  action avec son dernier résultat de la session (ok, avertissements, échec,
  interrompu, pas lancé) et l'heure, puis un **verdict global** : `✘ À CORRIGER` si un
  contrôle échoue, `○ INCOMPLET` si l'un des cinq n'a pas été lancé ou a été
  interrompu (jamais de vert tant qu'il en manque un), `✔ BON, AVEC AVERTISSEMENTS`,
  `✔ TOUT EST BON`. Seuls comptent les cinq contrôles (configuration, sauvegardes,
  images, plan, services) ; les deux journaux sont affichés mais n'y comptent pas.
  `Entrée` sur la synthèse lance ces cinq contrôles à la suite (`x` interrompt la
  série) : des lectures seules, jamais `apply` ni `start` (`verify` ajoute sa ligne au
  journal de reprise, comme d'habitude). Les résultats ne sont pas conservés d'un
  lancement à l'autre ; choisir une action affiche le journal de sa dernière exécution.
- **Menu** à gauche, actions rangées sous des titres (Configuration, Sauvegardes S3,
  Reprise, Journaux), chacune avec une icône. Replié (`b` ou clic sur ☰), il ne garde
  que les icônes et le journal prend la place ; le site et le composant passent alors
  dans la barre du bas.
- **Pastille de dernier état** : un point ● à côté de chaque action lancée (vert
  succès, jaune succès avec avertissements, rouge échec), ou la couleur de l'icône
  quand le menu est replié.
- **Grand verdict** en bas du journal : `✔ SUCCÈS`, `✔ SUCCÈS AVEC AVERTISSEMENTS`,
  `✘ ÉCHEC`, `■ INTERROMPU` ou `○ AUCUNE DONNÉE`, avec le libellé de l'action. Pour les
  deux journaux (tests de restauration, reprise), il suit la **dernière opération** : un
  journal lu sans erreur dont la dernière ligne est un échec s'affiche en ÉCHEC.
- **Thèmes** sombre et clair, tous deux vérifiés par un test de contraste (4,5 pour
  tout texte, 3 pour les bordures). Les icônes sont des caractères Unicode courants :
  leur rendu dépend de la police du terminal.

## Ce que fait chaque action en mode réel

| Action | Commande lancée | Effets de bord |
|---|---|---|
| Vérifier la configuration | `scripts/check-platform.sh <racine>` | Aucun : `docker compose config`, sans démon. S'arrête à la première erreur. |
| Lister les sauvegardes S3 | `scripts/platform-fetch.sh <racine> list` | Conteneur restic éphémère, **accès S3 en lecture**, verrou restic. |
| Lister les images sauvegardées | `scripts/platform-fetch.sh <racine> list-images` | Comme la liste : conteneur restic éphémère, **accès S3 en lecture**. |
| Afficher un plan de restauration | `scripts/platform-restore.sh <racinePlan> plan <ensemble> [--only <composant>]` | Aucune écriture dans la racine. `docker ps -a`, `image inspect`, et parfois un `restic snapshots` (accès S3). Composant « tous » : pas de `--only`. |
| Vérifier les services démarrés | `scripts/platform-restore.sh <racine> verify <ensemble> [--only <composant>]` | Une requête HTTP par composant via un conteneur éphémère sur le réseau Docker de la plateforme, et **une ligne ajoutée** à `<racine>/backups/restore-runs.log`. Ne démarre ni n'arrête rien. |
| Journal des tests de restauration | lecture de `<racine>/backups/restore-tests.log` | Aucun script, aucun Docker, aucun S3 : lecture d'un fichier (50 dernières lignes). Le verdict est celui de la dernière ligne (`resultat=SUCCÈS` ou non). |
| Journal de reprise | lecture de `<racine>/backups/restore-runs.log` | Aucun script, aucun Docker, aucun S3 : lecture d'un fichier. Le verdict est celui de la dernière ligne. |

Lecture des résultats :

- Le code de retour est la seule donnée fiable ; le journal est affiché tel quel.
- « Plan sans blocage signalé » (code 0) **n'est pas une garantie de reprise** : le
  plan peut réussir avec Docker injoignable (avertissement seulement) et ne
  contrôle que l'image WordPress commune, pas celle d'un `site.env`. Même un
  `verify` entièrement vert ne prouve ni la reprise complète chronométrée, ni les
  certificats publics, ni la bascule DNS (voir [platform/REPRISE.fr.md](../platform/REPRISE.fr.md)).
- Pour la vérification, « Site <site> : configuration valide (statique) » demande
  la ligne `wp-<site>` du script **et** le code 0. Cela veut dire configuration
  Compose valide et images par digest, pas site démarré ni joignable. Si le script
  échoue après avoir validé le site, l'écran le dit.

## Garde-fous

- **Registre fermé** (`actions.ts`) : sept actions, rien d'autre ; les seules lectures
  de fichier sont celles du journal des tests et du journal de reprise.
- **Arguments refusés** : `apply`, `start`, `stop`, `load-image`, `--confirm`, `--pull-images`,
  vérifiés avant tout lancement (testé).
- **Pas de shell** : chemin absolu du script et tableau d'arguments ; aucune
  chaîne n'est interprétée (testé avec des métacaractères).
- **Profil validé** : chemins absolus, nom de site restreint, pas d'option
  déguisée ni de retour à la ligne.
- **Délai de 120 s** et arrêt du groupe de processus à l'interruption.
- Les droits sont ceux de l'utilisateur qui lance l'interface : sur une VM, un
  membre du groupe `docker` est équivalent à root.

## Vérifier

```bash
bun run test        # logique, lanceur (faux scripts), parcours clavier
bun run typecheck
```

## Dépannage

| Message ou symptôme | Cause | Remède |
|---|---|---|
| Bandeau « MODE DÉMO » alors que `--profile` est donné | `profiles.json` absent ou profil inconnu | Créer `tui/profiles.json` depuis l'exemple, vérifier le nom du profil. |
| `PLATFORM_ROOT de …/.env ne correspond pas à la racine donnée` | Le `.env` de la racine contient un chemin différent du chemin réel (barre finale `/srv/x/`, lien symbolique, `.env` copié d'une autre racine) | Écrire la racine sans barre finale, corriger `PLATFORM_ROOT` dans son `.env`, ou la préparer avec `scripts/prepare-platform.sh`. |
| `aucun ensemble complet dans <racine>/backups` (plan bloqué) | Aucun ensemble local : le plan ne lit pas S3 | Récupérer l'ensemble : `scripts/platform-fetch.sh <racinePlan> list`, puis `… <racinePlan> <id>`. Dans le profil, mettre `s3-<id>` : `latest` ne reconnaît que les dossiers `AAAAMMJJTHHMMSSZ`. |
| `ensemble invalide ou incomplet` | `SHA256SUMS` ou `manifest.txt` manquant | Récupérer l'ensemble de nouveau. |
| `S3 non configuré` | `<racine>/secrets/backup/restic_repository` absent | Ajouter les secrets de sauvegarde à cette racine (à la main, ce sont des secrets). |
| `NON PRÊT` sur un site déjà présent | `racinePlan` n'est pas vierge | Utiliser une racine vierge : c'est voulu. |
| Lignes du journal sur fond clair, ou dernière ligne coupée | Terminal à couleurs limitées ou trop court | Vérifier `echo $TERM` (256 couleurs ou plus attendu) et agrandir la fenêtre. |

Les messages de scripts cités ci-dessus ne suivent `ODOO_VPS_LANG` que si le script
est traduit : `S3 non configuré` (en anglais `S3 not configured: … missing`) vient de
`platform-fetch.sh`, et `PLATFORM_ROOT de …/.env…` (en anglais `PLATFORM_ROOT in …/.env
does not match the given root`) du `platform.sh` commun. Les autres (`aucun ensemble…`,
`ensemble invalide ou incomplet`, `NON PRÊT`…) viennent de `platform-restore.sh` et
restent en français.

## Fichiers

- `actions.ts` : registre des actions, profil, garde-fou, commande affichée ;
- `runner.ts` : lancement d'un script (sans shell, flux en parallèle, délai) et lecture du journal ;
- `sites.ts` : détection des sites WordPress d'une racine ;
- `profile.ts` : lecture et validation des profils et des options ;
- `verdict.ts` : couleurs, libellés et niveau de verdict (pastille, grand verdict), état du site ;
- `synthese.ts` : verdict global de la synthèse (le pire niveau gagne) et heure ;
- `demo.ts` : sorties synthétiques du mode démo ;
- `app.tsx`, `index.tsx`, `theme.ts` : écran, point d'entrée, palettes et calcul du contraste ;
- `*.test.ts(x)` : tests.
