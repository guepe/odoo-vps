# Mise à niveau des journaux à tabulations (v1 vers v2)

🇫🇷 Français · [🇬🇧 English](UPGRADE-journals.md)

Trois journaux à tabulations de `backups/` changent de **codes lus** (le
format à tabulations est conservé) : `backup-status.log`, `restore-tests.log`
et `restore-runs.log`. Le monitor et la TUI lisent des champs à position
exacte et **ne lisent pas l'ancien format**. Scripts et TUI doivent donc être
mis à jour ensemble, avec archivage des anciens journaux. Cette page donne la
procédure de bascule et la procédure de retour arrière.

Inchangés : `images-status.log`, `image-changes.log`, le manifest,
`.restored`, les profils et les options. Les messages du monitor restent en
français pour l'instant.

Les commandes ci-dessous sont lancées par l'opérateur `odoo`, avec
`R=/srv/docker` et le dépôt dans `/srv/docker/odoo-vps`.

```bash
R=/srv/docker
```

## Nouveaux formats

```text
backup-status.log   TS<TAB>set=ID<TAB>result=R<TAB>step=S<TAB>s3=X
restore-tests.log   TS<TAB>set=ID<TAB>source=PATH<TAB>result=R<TAB>duree=Ns<TAB>DETAIL
restore-runs.log    TS<TAB>set=ID<TAB>component=C<TAB>result=R[<TAB>duree=Ns]
```

| Champ | Valeurs | Lu par |
|---|---|---|
| `set=` | identifiant de l'ensemble (ex-`ensemble=`) | monitor, TUI |
| `result=` | `ok` ou `failed` (ex-`resultat=SUCCÈS` ou `ÉCHEC`) | monitor, TUI |
| `component=` | nom du composant, inchangé (ex. `socle`, `start:odoo`) ; ex-`composant=` | TUI |
| `step=` (backup-status seulement) | `preflight`, `lock`, `odoo`, `wordpress`, `couchdb`, `base_files`, `s3_copy`, `local_purge` (ex-« vérifications de départ », « verrou », « Odoo », « WordPress », « CouchDB », « Caddy, secrets, empreintes », « copie S3 », « purge locale ») | monitor (message d'échec) |
| `s3=` (backup-status seulement) | `sent`, `failed`, `not_attempted`, `not_configured` (ex-`envoyé`, `échec`, `non tenté`, `non configuré`) | monitor |

Les champs non lus (`source=`, `duree=`, le détail libre) ne servent à rien
pour le verdict. Les champs sont lus à leur position exacte : un détail
ordinaire ne peut pas produire un succès. Limite exacte : un nom de fichier
contenant des retours à la ligne forgés, dans un ensemble de sauvegarde non
fiable, pourrait injecter une fausse ligne (limite connue, hors lot : les
champs écrits par les scripts ne sont pas modifiés).

Deux notions restent distinctes dans le monitor :

- **dernière exécution de la sauvegarde** : la dernière ligne de
  `backup-status.log` ;
- **dernière copie S3 réussie** : la dernière ligne avec `s3=sent`, même si
  son `result` est `failed` (l'échec est survenu après l'envoi).

## Comment exécuter les blocs

Chaque étape qui modifie des fichiers est un bloc exécuté sous
`bash -euo pipefail` : une commande en échec **arrête réellement** le bloc,
avec un code de sortie non nul. Les variables ne survivent pas d'un bloc à
l'autre : les chemins utiles sont donc écrits dans des fichiers
(`~/odoo-vps.archive-path`, `~/odoo-vps.commit-before-journals`) et relus
ensuite.

**Règle : si un bloc se termine en erreur, ne pas passer au suivant.** Lire
le message, corriger la cause (la note « En cas d'échec » de chaque étape dit
quoi faire), puis relancer le bloc ou faire le retour arrière. Coller chaque
bloc tel quel, sur le serveur, en tant qu'opérateur `odoo`.

**Pourquoi certaines commandes se terminent par `< /dev/null`.**
`bash -euo pipefail <<'EOF'` lit le bloc sur son entrée standard. Une
commande qui lit aussi l'entrée standard (les scripts de la plateforme lancent
`docker compose run`) avalerait la suite du bloc : les commandes restantes ne
s'exécutent alors jamais, et le code de sortie reste 0. La redirection
`< /dev/null` l'évite. La garder sur chaque commande qui lance un script de la
plateforme.

## Bascule

À faire en période calme, dans cet ordre.

**0. Prérequis.** Rien ne doit écrire dans les journaux pendant la bascule.

```bash
bash -euo pipefail <<'EOF'
if pgrep -fa 'platform-(backup|restore|restore-test|monitor)\.sh'; then
  echo "un travail de la plateforme tourne : attendre" >&2; exit 1
fi
echo "ok : rien ne tourne"
EOF
```

- aucune TUI ouverte (son action « Vérifier les services démarrés » lance
  `verify`, qui écrit dans `restore-runs.log`) ;
- aucune commande manuelle `platform-backup.sh`, `platform-restore-test.sh`
  ou `platform-restore.sh apply|start|stop|verify` en cours, ni lancée
  pendant la bascule.

**1. Suspendre les tâches planifiées, à la main.** À partir d'ici et
jusqu'à leur reprise (étape 5), **le monitor est suspendu : il est aveugle et
n'envoie aucune alerte**. Garder la fenêtre courte. La procédure ne touche
que les trois lignes d'Odoo VPS ; toute autre ligne (tâches étrangères,
wrappers nommés autrement) reste telle quelle.

D'abord, sauvegarder la crontab actuelle dans un seul fichier (le bloc refuse
d'écraser une copie existante et ne laisse jamais de fichier vide) :

```bash
bash -euo pipefail <<'EOF'
[ ! -e ~/crontab.before-journals ] || { echo "STOP : ~/crontab.before-journals existe déjà (essai précédent) : l'examiner, le renommer en .stale-<date>, ne jamais le supprimer" >&2; exit 1; }
( umask 077; crontab -l > ~/crontab.before-journals ) \
  || { rm -f ~/crontab.before-journals; echo "STOP : crontab -l a échoué ou n'a rien renvoyé (pas de crontab à suspendre ?)" >&2; exit 1; }
[ -s ~/crontab.before-journals ] || { rm -f ~/crontab.before-journals; echo "STOP : crontab -l a échoué ou n'a rien renvoyé (pas de crontab à suspendre ?)" >&2; exit 1; }
cat ~/crontab.before-journals
EOF
```

Si le fichier existe déjà, ne pas supprimer une copie périmée : la renommer
avec
`mv ~/crontab.before-journals ~/crontab.before-journals.stale-$(date -u +%Y%m%dT%H%M%SZ)`
puis relancer.

Ensuite, lancer `crontab -e` et mettre un `#` au début des lignes contenant
`platform-backup.sh`, `platform-monitor.sh` et `platform-restore-test.sh`.
Ne rien changer d'autre. Vérifier :

```bash
crontab -l | grep -n 'platform-'                  # aucune ligne active attendue : toutes commencent par #
diff ~/crontab.before-journals <(crontab -l)      # seulement vos trois # ajoutés
```

Si un wrapper nommé autrement appelle ces scripts, le commenter aussi.
Puis attendre une minute (un travail lancé par cron juste avant peut ne pas
être encore visible) et vérifier que rien ne tourne :

```bash
sleep 60; pgrep -fa 'platform-(backup|restore|restore-test|monitor)\.sh'   # ne doit rien afficher
```

**Ne pas aller plus loin tant que le `grep` ci-dessus montre une ligne
active.** Avec les tâches actives, le monitor continue de tourner pendant la
bascule : sur la VM de répétition, une étape 4 en échec et les journaux
archivés ont déclenché les alertes rouges `dernière sauvegarde en échec` et
`copie S3 : aucune réussite enregistrée`, puis « en cours » toutes les
5 minutes.

**2. Archiver les anciens journaux dans un dossier neuf.**

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
[ ! -e ~/odoo-vps.archive-path ]                  # échoue si un essai précédent l'a laissé
A="$R/backups/archive-v1-$(date -u +%Y%m%dT%H%M%SZ)"
( umask 077; mkdir "$A" )                                        # sans -p : échoue s'il existe déjà
( umask 077; printf '%s\n' "$A" > ~/odoo-vps.archive-path )
for f in backup-status restore-tests restore-runs; do
  if [ -e "$R/backups/$f.log" ]; then
    [ ! -e "$A/$f.log" ]                          # la destination doit être absente
    mv "$R/backups/$f.log" "$A/$f.log"            # sans -n : un échec doit se voir
  fi
done
ls -l "$A"
EOF
```

Le nom du dossier ne correspond pas au motif `[0-9]*T[0-9]*Z` de la purge
locale : l'archive n'est jamais purgée.

En cas d'échec après un `mkdir` réussi : état partiel. Le chemin est dans
`~/odoo-vps.archive-path`. Vérifier `ls -l "$(cat ~/odoo-vps.archive-path)"`
et `ls -l /srv/docker/backups/*.log` ; remettre un à un dans
`/srv/docker/backups/` les fichiers déjà déplacés (`mv` sans `-n`, après avoir
vérifié que la destination n'existe pas), supprimer le dossier d'archive vide
et `~/odoo-vps.archive-path`, puis relancer le bloc. Si le `mkdir` lui-même a
échoué, rien n'a été modifié.

**3. Mettre à jour scripts et TUI ensemble**, sur chaque machine qui utilise
la TUI. Enregistrer le commit actuel et garder l'ancien binaire de la TUI
**avant** tout changement.

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
G=/srv/docker/odoo-vps
git -C "$G" diff --quiet || { echo "STOP : l'arbre de travail de $G a des modifications locales" >&2; exit 1; }
git -C "$G" diff --cached --quiet || { echo "STOP : l'arbre de travail de $G a des modifications locales (index)" >&2; exit 1; }
[ ! -e ~/odoo-vps.commit-before-journals ]
( umask 077; git -C "$G" rev-parse HEAD > ~/odoo-vps.commit-before-journals )
[ -s ~/odoo-vps.commit-before-journals ]
cat ~/odoo-vps.commit-before-journals
if [ -e "$G/tui/build/odoo-vps-tui-linux-x64" ]; then          # si la TUI est utilisée ici
  [ ! -e "$G/tui/build/odoo-vps-tui-linux-x64.v1" ]
  cp -p "$G/tui/build/odoo-vps-tui-linux-x64" "$G/tui/build/odoo-vps-tui-linux-x64.v1"
fi
git -C "$G" pull --ff-only
git -C "$G" log -1
"$G/scripts/check-platform.sh" "$R" < /dev/null
EOF
```

En cas d'échec : le code a pu être mis à jour ou non (`git -C
/srv/docker/odoo-vps log -1` le dit). Ne pas reprendre les tâches. Corriger et
relancer (en supprimant d'abord les deux fichiers créés par le bloc, seulement
si le commit qu'ils contiennent est toujours le `HEAD` actuel), ou faire le
retour arrière.

Remplacer le binaire (ou les sources) de la TUI sur chaque machine qui
l'utilise, avec la version du même commit (voir
[tui/README.fr.md](../tui/README.fr.md)). Si l'ancien binaire n'a pas été
conservé, l'archive de la release GitHub `odoo-vps-v1.0.0-linux-x64.tar.gz`
contient le binaire v1.

**4. Facultatif mais conseillé, cron encore suspendu.** Cela écrit les
premières lignes v2.

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
cd /srv/docker/odoo-vps
scripts/platform-restore-test.sh "$R" latest < /dev/null
scripts/platform-backup.sh "$R" < /dev/null
scripts/platform-monitor.sh "$R" --details < /dev/null        # consultation seule : ni alerte ni état modifié
EOF
```

`--details` sort avec un code non nul s'il trouve un problème ; lire aussi sa
sortie et vérifier qu'aucun problème n'est listé. **Si la sauvegarde, le test
manuel ou le monitor échoue, NE PAS reprendre les tâches** : une ligne
`failed` déclencherait une alerte. Corriger la cause, ou faire le retour
arrière.

**5. Reprendre les tâches planifiées, à la main.** Afficher ce qui diffère de
la copie sauvegardée :

```bash
diff ~/crontab.before-journals <(crontab -l)      # jugé par vous
```

Soit lancer `crontab -e` et retirer les `#` posés (toujours valable), soit,
**seulement si le diff ne montre que vos trois `#` et si vous n'avez rien
changé d'autre depuis l'étape 1**, réinstaller la copie avec
`crontab ~/crontab.before-journals`. Si la crontab a changé autrement, ne pas
réinstaller la copie : elle effacerait ce changement. Puis vérifier :

```bash
crontab -l | grep -n 'platform-'                  # les trois lignes sont de nouveau actives
diff ~/crontab.before-journals <(crontab -l)      # vide si rien d'autre n'a changé
```

Conserver `~/crontab.before-journals` ; ne jamais le réécrire ni le supprimer.

## Alertes attendues

Le monitor tourne toutes les 5 minutes, la sauvegarde à 02:30, le test de
restauration le dimanche 04:00. Les messages du monitor restent identiques ;
l'étape affichée dans l'alerte garde son libellé français.

| Situation | Alerte | Jusqu'à |
|---|---|---|
| Étape 4 omise, S3 configuré | `copie S3 : aucune réussite enregistrée` (message Telegram rouge une seule fois, puis « en cours ») | la prochaine sauvegarde qui envoie vers S3 (la nuit suivante, environ 24 h au plus) |
| Étape 4 omise | `aucun test de restauration enregistré` (message rouge une fois) | le prochain test réussi (dimanche 04:00, ou lancé à la main) |
| Étape 4 omise | la ligne verte « dernière exécution de la sauvegarde » est simplement absente | la première sauvegarde |
| Étape 4 omise, S3 non configuré | rien pour S3 | |
| Étape 4 faite (monitor sans problème) avant la reprise | aucune alerte | |
| Archivage oublié | les anciennes lignes `resultat=SUCCÈS` ne sont pas comprises : `dernière sauvegarde en échec` (étape inconnue), `copie S3 : aucune réussite` et `dernier test de restauration en échec` (l'ancienne ligne de `restore-tests.log` est illisible) | la première sauvegarde v2 et le prochain test réussi ; il se corrige ensuite seul. L'archivage garde l'historique lisible |

Un journal modifié à la main (tabulation retirée, champ en trop) est jugé
invalide, donc jamais un succès : le monitor alerte.

## Retour arrière

Même règle : si un bloc se termine en erreur, ne pas passer au suivant. La
partie crontab est manuelle et réutilise `~/crontab.before-journals` (la copie
d'origine faite à l'étape 1) ; aucun autre fichier de crontab n'est créé.

**a. Suspendre à nouveau les tâches, à la main** : `crontab -e`, mettre un
`#` sur les trois lignes `platform-` (comme à l'étape 1), vérifier avec
`crontab -l | grep -n 'platform-'` (aucune ligne active), puis
`sleep 60; pgrep -fa 'platform-(backup|restore|restore-test|monitor)\.sh'`
ne doit rien afficher. Si l'échec a eu lieu à l'étape 3 ou 4, les lignes sont
déjà commentées : vérifier seulement.

**b. Conserver séparément les nouveaux journaux** avant de remettre les
anciens.

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
[ ! -e ~/odoo-vps.journals-v2-path ] || { echo "STOP: ~/odoo-vps.journals-v2-path existe déjà (reste d'un essai précédent)" >&2; exit 1; }
N="$R/backups/journals-v2-$(date -u +%Y%m%dT%H%M%SZ)"
( umask 077; mkdir "$N" )
( umask 077; printf '%s\n' "$N" > ~/odoo-vps.journals-v2-path )
for f in backup-status restore-tests restore-runs; do
  if [ -e "$R/backups/$f.log" ]; then
    [ ! -e "$N/$f.log" ]
    mv "$R/backups/$f.log" "$N/$f.log"
  fi
done
ls -l "$N"
EOF
```

En cas d'échec : comme l'étape 2 (état partiel ; le chemin est dans
`~/odoo-vps.journals-v2-path` ; remettre ce qui a été déplacé, puis relancer).

**c. Revenir au code précédent et à l'ancien binaire de la TUI.**

```bash
bash -euo pipefail <<'EOF'
G=/srv/docker/odoo-vps
git -C "$G" checkout "$(cat ~/odoo-vps.commit-before-journals)"
git -C "$G" log -1
if [ -e "$G/tui/build/odoo-vps-tui-linux-x64.v1" ]; then       # si la TUI est utilisée ici
  cp -p "$G/tui/build/odoo-vps-tui-linux-x64.v1" "$G/tui/build/odoo-vps-tui-linux-x64"
fi
EOF
```

Le checkout laisse un HEAD détaché. Sans la copie `.v1` de l'étape 3,
prendre le binaire de l'archive de release `odoo-vps-v1.0.0-linux-x64.tar.gz`.

**Ne pas lancer `git switch -` (ni revenir sur la branche) tant que vous êtes
revenu en arrière.** La branche contient toujours le nouveau code, puisque le
`pull` de l'étape 3 l'a avancée : y retourner remettrait les nouveaux scripts
sur les anciens journaux.

**d. Remettre les anciens journaux.**

```bash
bash -euo pipefail <<'EOF'
R=/srv/docker
A="$(cat ~/odoo-vps.archive-path)"
[ -d "$A" ]
for f in backup-status restore-tests restore-runs; do
  if [ -e "$A/$f.log" ]; then
    [ ! -e "$R/backups/$f.log" ]                  # la destination doit être absente
    mv "$A/$f.log" "$R/backups/$f.log"
  fi
done
ls -l "$R/backups"/*.log
EOF
```

En cas d'échec : état partiel ; comparer `ls -l "$A"` et
`ls -l /srv/docker/backups/*.log`, déplacer à la main les fichiers restants,
un à un, après avoir vérifié la destination.

**e. Reprendre les tâches, à la main**, exactement comme à l'étape 5 (`crontab -e` et retirer les `#`, ou réinstaller `~/crontab.before-journals` seulement si rien d'autre n'a changé dans la crontab ; juger avec `diff`).

Conséquences :

- les lignes écrites en v2 restent dans le dossier noté dans
  `~/odoo-vps.journals-v2-path` ; un monitor v1 ne les comprend pas ;
- après le retour arrière, le monitor juge sur les dernières lignes de
  l'ancien journal. Si l'archive date de plus de 26 h
  (`MONITOR_BACKUP_MAX_AGE_HOURS`), une alerte « copie S3 : dernière réussie
  il y a N h » apparaît jusqu'à la prochaine sauvegarde v1 réussie ; de même
  pour le test de restauration au-delà de 35 jours
  (`MONITOR_RESTORE_TEST_MAX_AGE_DAYS`).

## Refaire la bascule après un retour arrière

Les étapes 1, 2 et 3 et le retour arrière b refusent d'écraser les fichiers
laissés par l'essai précédent (`~/crontab.before-journals`,
`~/odoo-vps.archive-path`, `~/odoo-vps.commit-before-journals`,
`~/odoo-vps.journals-v2-path`, et la copie `.v1` du binaire de la TUI). Renommer
chacun avec un suffixe (`mv -n FICHIER FICHIER.run1`), ne jamais les supprimer.
Remettre ensuite la branche locale sur l'ancien commit, sinon l'étape 3
enregistrerait le nouveau commit comme « avant » et son `pull` ne ferait rien.
Avec `main` comme branche (remplacer si la vôtre est différente) :

```bash
G=/srv/docker/odoo-vps
git -C "$G" branch -f main "$(cat ~/odoo-vps.commit-before-journals.run1)"
git -C "$G" switch main
git -C "$G" status -sb | head -1          # main doit être en retard sur origin/main
```

Recommencer alors seulement à l'étape 0.

## Répétition avant mise en service

La bascule **et** le retour arrière doivent être répétés dans un
environnement isolé avant de toucher au vrai serveur : une VM de test (ou une
racine jetable), jamais la production, avec une crontab de test. Liste de
contrôles :

- [ ] VM de test ou racine jetable, crontab de test avec les trois tâches Odoo VPS et au moins une tâche étrangère
- [ ] ancienne version installée et quelques lignes de journaux v1 présentes
- [ ] somme de contrôle des trois journaux d'origine (`sha256sum backups/*.log`) et copie de la crontab notées
- [ ] étapes 0 à 5 exécutées telles qu'écrites, chaque bloc sortant avec le code 0
- [ ] après la bascule : `scripts/platform-monitor.sh <racine> --details` ne liste aucun problème
- [ ] un échec volontaire (par exemple un `mkdir` qui échoue) arrête réellement le bloc
- [ ] retour arrière a à e exécuté tel qu'écrit
- [ ] échec à l'étape 4 (faire échouer la sauvegarde volontairement, par exemple en créant d'abord `backups/.backup.lock` puis en le retirant ensuite) : les tâches ne sont pas reprises ; le retour arrière a vérifie seulement, le retour arrière e les reprend
- [ ] après l'étape 5 et après le retour arrière e : les trois lignes `platform-` sont actives, la tâche étrangère est intacte
- [ ] après le retour arrière : les journaux d'origine ont les mêmes sommes de contrôle, et `crontab -l` est identique à `~/crontab.before-journals`

Critère de réussite : après la bascule, le monitor en mode `--details` ne
signale aucun problème ; après le retour arrière, les journaux d'origine sont
identiques (somme de contrôle) et la crontab est identique à la copie
d'origine.

Refaire la répétition sur une VM isolée dès que ce guide change de façon
notable, et toujours avant la première utilisation en production.

## Ce qui est testé

Le comportement du code est couvert par les tests du projet.

La procédure a été répétée sur une VM Ubuntu 24.04 isolée (bucket S3 de test,
données fictives, sans Telegram), en décembre 2026 : étapes 0 à 5 de la
bascule ; une vraie sauvegarde, un test de restauration, un `apply` vers une
racine vierge et un `verify` (succès et échec) ; un échec volontaire de la
sauvegarde à l'étape 4 ; retour arrière a à e, une fois après une bascule
complète et une fois après l'étape 4 en échec. Après chaque retour arrière, les
trois journaux d'origine avaient les mêmes sommes de contrôle et la crontab
était identique à la copie sauvegardée. La répétition a révélé le problème de
l'entrée standard et celui de la branche décrits plus haut, corrigés dans ce
guide.

Non couvert : les alertes Telegram, l'affichage des nouveaux journaux dans la
TUI sur la VM, et le cron et l'environnement de production. La bascule en
production doit suivre la liste de contrôles de répétition ci-dessus (voir
aussi [platform/STAGING.fr.md](../platform/STAGING.fr.md) pour un VPS de
staging).
