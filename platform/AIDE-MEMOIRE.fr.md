# Aide-mémoire de la plateforme

🇫🇷 Français · [🇬🇧 English](AIDE-MEMOIRE.md)

Les commandes du quotidien. Détails et procédures complètes :
[README.fr.md](README.fr.md) et [SCRIPTS.fr.md](../SCRIPTS.fr.md). Toujours avec
l'utilisateur `odoo` (groupe `docker`), **jamais avec `sudo`**, depuis
`/srv/docker/odoo-vps`.

**Pas de `docker compose` à la main dans `/srv/docker/odoo-vps` ni dans
`~/apps/odoo-vps`** : le `compose.yaml` de ces dossiers est celui de
l'ancienne installation (tags flottants, `pull` possible). Un
`docker compose pull` ou `up` y casse l'accord avec les images figées de la
plateforme. Pour la plateforme : les scripts, ou `pc <projet> …` ci-dessous.
Mêmes règles pour Komodo : aucun Stack, Auto Update ni Auto Prune sur les
projets `odoo-vps-*`.
Ancienne installation mise en sommeil : `mv ~/apps/odoo-vps/compose.yaml{,.legacy}`.
**Avant un rollback**, la remettre : `mv ~/apps/odoo-vps/compose.yaml{.legacy,}`
(le script de migration refuse un dossier sans `compose.yaml`).

## Mise en place (une fois, dans `~/.bashrc`)

```bash
R=/srv/docker
# docker compose sur un projet de la plateforme : pc odoo|caddy|mariadb|backup ...
pc() { local p="$1"; shift; docker compose --env-file "$R/.env" --project-name "odoo-vps-$p" \
  --file /srv/docker/odoo-vps/platform/$p/compose.yaml "$@"; }
```

Les exemples ci-dessous utilisent `$R` et `pc`.

## Où en est-on ?

```bash
docker ps --format 'table {{.Names}}\t{{.Status}}'   # conteneurs et santé
scripts/platform-monitor.sh "$R" --details             # tout ce qui est surveillé, ✓ / ✗
scripts/wordpress.sh "$R" list                         # sites WordPress
scripts/check-platform.sh "$R"                         # configuration valide ?
df -h /srv/docker; free -h                             # disque, mémoire
```

## Odoo

```bash
pc odoo logs -f --tail 100 odoo                        # journal en direct (Ctrl-C pour sortir)
pc odoo restart odoo                                   # redémarrer Odoo
git -C "$R/odoo/addons/comics-collections" pull        # nouveau code d'un dépôt d'addons…
scripts/platform-odoo.sh update "$R"                   # …puis mise à jour des modules par défaut
scripts/platform-odoo.sh update "$R" comic_shop,comic_ai   # modules précis (doivent être installés)
pc odoo exec postgres psql -U odoo -d odoo             # console SQL (\q pour sortir)
```

## WordPress

```bash
scripts/wordpress.sh "$R" add <site> <domaine> [www.domaine]    # créer (ou changer les domaines)
scripts/wordpress.sh "$R" import <site> <dump.sql[.gz|.bz2|.xz]> <fichiers.tar[.gz|.bz2|.xz]>
scripts/wordpress.sh "$R" up [<site>]                  # (re)démarrer un site ou tous
scripts/wordpress.sh "$R" remove <site>                # supprimer (sauvegardé d'abord, nom à retaper)
scripts/wordpress.sh "$R" wp <site> plugin list        # WP-CLI : extensions
scripts/wordpress.sh "$R" wp <site> core version       # version de WordPress
scripts/wordpress.sh "$R" wp <site> cache flush        # vider le cache
scripts/wordpress.sh "$R" wp <site> search-replace 'https://ancien' 'https://nouveau' --skip-columns=guid --dry-run
docker logs -f --tail 100 odoo-vps-wp-<site>-wordpress-1   # journal d'un site
```

Domaines : `nom` (HTTPS automatique) ou `http://nom` (tests sans HTTPS),
**sans barre oblique finale ni chemin**.

## Caddy (accès web, HTTPS)

```bash
pc caddy logs --tail 50 caddy                          # journal (certificats, erreurs)
pc caddy exec caddy caddy reload --config /etc/caddy/Caddyfile   # relire la configuration
cat "$R/caddy/sites/<site>.caddy"                      # règle d'un site WordPress
```

## Sauvegardes

```bash
scripts/platform-backup.sh "$R"                        # sauvegarde complète + copie S3, maintenant
scripts/platform-backup.sh "$R" --images-only          # images à ID local (Odoo, PostgreSQL) vers S3
cat "$R/backups/images-status.log"                     # résultat par image
ls "$R/backups"                                        # ensembles locaux (AAAAMMJJTHHMMSSZ)
scripts/platform-restore-test.sh "$R" latest           # tester la dernière (environnement isolé)
cat "$R/backups/restore-tests.log"                     # historique des tests
scripts/platform-fetch.sh "$R" list                    # ensembles dans S3
scripts/platform-fetch.sh "$R" <identifiant>           # récupérer un ensemble depuis S3
tail -50 ~/platform-backup.log                         # journal de la sauvegarde de nuit
```

Avant toute opération risquée (mise à jour d'image, de modules, import) :
une sauvegarde manuelle d'abord.

## Reprise sur un serveur vierge

Procédure complète et pièges : [REPRISE.fr.md](REPRISE.fr.md). Opérateur avec le même
UID que l'ancien serveur, dépôt cloné, `secrets/backup/` posés, puis :

```bash
scripts/platform-image.sh "$R" RESTIC_IMAGE restic/restic:0.18.1   # une fois : image restic
scripts/platform-fetch.sh "$R" list                    # l'identifiant est dans le tag set:<identifiant>
scripts/platform-fetch.sh "$R" <identifiant>           # écrit backups/s3-<identifiant>/
scripts/platform-restore.sh "$R" plan s3-<identifiant> # lecture seule : empreintes, images, espace
docker pull <image>@sha256:<digest>                    # image avec digest (liste dans le plan)
scripts/platform-fetch.sh "$R" load-image sha256:<ID>  # image à ID local : Odoo, PostgreSQL
scripts/platform-restore.sh "$R" apply s3-<identifiant> --only socle,couchdb,odoo,wordpress:<site> --confirm=<identifiant> [--pull-images]
scripts/platform-restore.sh "$R" start s3-<identifiant> --only wordpress:<site>,odoo,couchdb --confirm=<identifiant>   # démarre, sans Caddy
scripts/platform-restore.sh "$R" stop s3-<identifiant> --only caddy,couchdb,odoo,wordpress:<site> --confirm=<identifiant>   # arrête (données conservées)
scripts/platform-restore.sh "$R" verify s3-<identifiant> --only wordpress:<site>,odoo,couchdb   # conteneurs + HTTP ; ajouter caddy après start --only caddy --local-tls
scripts/check-platform.sh "$R"                         # après le socle seulement
scripts/platform-restore-test.sh "$R" "$R/backups/s3-<identifiant>"   # Odoo, WordPress, CouchDB jetables
```

Sur un serveur de test : clé S3 en lecture seule, ni `platform-backup.sh`, ni
`platform-monitor.sh`, pas de vrais certificats Caddy. `apply` ne démarre aucun service ; `start` démarre ce qui est
restauré, Caddy seulement avec `--only caddy --local-tls` (essai, sans ACME) ou `--certificats-reels`.

## Monitoring et tâches planifiées

```bash
scripts/platform-monitor.sh "$R"                       # contrôle immédiat (alerte si problème)
tail -50 ~/platform-monitor.log                        # journal du monitoring
crontab -l                                             # tâches planifiées
```

Compte rendu Telegram chaque matin à 7 h 30 : **son absence signale que le
monitoring ne tourne plus.**

## Mettre à jour une image (correctifs de sécurité)

```bash
scripts/platform-backup.sh "$R"                                      # d'abord
scripts/platform-image.sh "$R" CADDY_IMAGE caddy:2.10                # puis la commande affichée
scripts/platform-image.sh "$R" WORDPRESS_IMAGE wordpress:6.8-php8.4-apache --site <site>
cat "$R/backups/image-changes.log"                                   # anciennes valeurs (retour arrière)
```

Odoo et PostgreSQL : refusés ici (mise à niveau planifiée, voir README).

## Tout arrêter / tout démarrer

```bash
# Arrêt (ordre : accès web, sites, bases)
pc caddy stop
for s in $(scripts/wordpress.sh "$R" list | awk '/base:/ {print $1}'); do
  docker stop "odoo-vps-wp-$s-wordpress-1"; done
pc mariadb stop; pc odoo stop

# Démarrage (ordre inverse)
scripts/platform-networks.sh
pc odoo up -d --wait; pc mariadb up -d --wait
scripts/wordpress.sh "$R" up                           # tous les sites, puis recharge Caddy
pc caddy up -d --wait
```

Après un redémarrage du serveur, tout repart seul (`restart: unless-stopped`) ;
un conteneur arrêté à la main reste arrêté.

## Dépannage express

| Symptôme | Première commande |
|---|---|
| Un site WordPress affiche des pages Odoo 404 | `cat "$R/caddy/sites/<site>.caddy"` : domaine sans `/` final ? puis `scripts/wordpress.sh "$R" up <site>` |
| « injoignable : nom inconnu… » dans une alerte | le nom est-il dans le DNS (ou `/etc/hosts` en test) ? `getent hosts <nom>` |
| Odoo ne répond plus | `pc odoo logs --tail 100 odoo`, puis `pc odoo restart odoo` |
| « Error establishing a database connection » sur un site | `pc mariadb ps` et `pc mariadb logs --tail 50 mariadb` |
| Pas de compte rendu Telegram le matin | `crontab -l`, `tail ~/platform-monitor.log`, `scripts/platform-monitor.sh "$R" --details` (ligne Telegram) |
| La sauvegarde de nuit a échoué | `tail -3 "$R/backups/backup-status.log"` (champs `step=` et `s3=`), puis `tail -50 ~/platform-backup.log` (rien n'est purgé en cas d'échec) |
| « image … absente de ce serveur » | `docker pull <dépôt>@sha256:…` (la référence est dans le message). Ne jamais lancer `docker image prune -a` ni `docker system prune -a` ici. Komodo (ou autre outil) : désactiver *Auto Prune* sur ce serveur |
| Disque presque plein | `du -sh "$R"/backups/*` ; les `removed-*` et `s3-*` se suppriment à la main |
