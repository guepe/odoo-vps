# Test de la plateforme sur le staging

🇫🇷 Français · [🇬🇧 English](STAGING.en.md)

Répétition générale, sur le VPS de staging, de tout ce qui a été testé en
local : migration d'Odoo sans mise à niveau et rollback, opérations Odoo,
WordPress, sauvegardes S3 et test de restauration, monitoring. Elle suit
l'ordre de la future migration de production, pour la valider de bout en
bout. Contexte et détail de chaque script : [README.md](README.md),
[SCRIPTS.md](../SCRIPTS.md).

Cocher chaque étape et noter tout écart avec le résultat attendu : c'est ce
qui servira à corriger les scripts avant la production.

## Hypothèses

- Staging : Ubuntu 24.04, installation historique dans `~/apps/odoo-vps`,
  démarrée, avec ses données, utilisateur `odoo` membre du groupe `docker`.
- Mêmes commandes que la future production, avec deux différences : pas de
  DNS public (accès par IP ou fichier `hosts`), et un **bucket S3 de test**,
  jamais celui de la production.
- Les commandes sont lancées depuis le clone de la plateforme,
  `/srv/docker/odoo-vps`, avec :

```bash
A=~/apps/odoo-vps
R=/srv/docker
cd /srv/docker/odoo-vps
```

## 0. État de départ

```bash
free -h; df -h /; nproc
cd "$A" && docker compose ps && cd -
```

Attendu : la stack historique tourne (`postgres`, `odoo`, `caddy`). Noter la
RAM : la cible de production est de 8 Go minimum ; un staging plus petit
suffit pour ces tests, mais les mesures de charge n'y seront pas
représentatives. Espace libre conseillé : au moins 3 fois la taille de
`$A/postgres` + `$A/filestore`, plus environ 3 Go pour les images.

- [ ] Stack historique en marche, RAM et disque notés.

## 1. Sauvegarde de sécurité de l'existant

```bash
cd "$A" && legacy/scripts/backup.sh && cd -
```

Attendu : `backups/<horodatage>/db.sql.gz` et `filestore.tar.gz` dans `$A`.
Filet de sécurité indépendant de la plateforme, avant tout le reste.

- [ ] Sauvegarde historique faite.

## 2. Code et racine de la plateforme

```bash
sudo mkdir -p /srv/docker && sudo chown "$USER": /srv/docker
git clone git@github.com-odoo-vps:guepe/odoo-vps.git /srv/docker/odoo-vps
cd /srv/docker/odoo-vps
python3 -m unittest discover -s tests        # facultatif, sans effet
scripts/prepare-platform.sh "$R"
scripts/platform-networks.sh
```

Attendu : `$R/.env`, `$R/secrets/`, `$R/caddy/Caddyfile` (exemple local) et
les dossiers de données vides ; 35 tests OK ; trois réseaux `odoo-vps-*`
créés (un second lancement les dit « conformes »).

Caddy reprend l'image exacte de l'installation historique :

```bash
echo "CADDY_IMAGE=$(docker inspect --format '{{.Image}}' "$(cd "$A" && docker compose ps -q caddy)")" >> "$R/.env"
```

- [ ] Racine préparée, réseaux créés, `CADDY_IMAGE` renseignée.

## 3. Migration d'Odoo

Début de la coupure à `freeze-copy`. Toujours sans `sudo` (refusé par le
script). Si `freeze-copy` échoue : la source reste arrêtée et intacte ;
`scripts/platform-migrate-odoo.sh reset-copy "$A" "$R"` vide la cible, puis
relancer `freeze-copy`.

```bash
scripts/platform-migrate-odoo.sh inventory   "$A" "$R"
less "$R/backups/migration/inventory.txt"
scripts/platform-migrate-odoo.sh freeze-copy "$A" "$R"
scripts/platform-migrate-odoo.sh start       "$A" "$R"
```

Attendu :

- `inventory` : Odoo 19, PostgreSQL 16, nombre de modules, commits des
  addons ; `ODOO_IMAGE` et `POSTGRES_IMAGE` (IDs `sha256:`) dans `$R/.env`.
- `freeze-copy` : dump de point de retour, une ligne « copié » par dossier
  avec entrées et Ko, « Source arrêtée et intacte ».
- `start` : « cible conforme à l'inventaire : mêmes images, versions et N
  modules ; /web/health 200 ».

Vérifier à la main :

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8069/web/login   # 200
diff <(grep -c '^module ' "$R/backups/migration/inventory.txt") \
     <(grep -c '^module ' "$R/backups/migration/inventory-target.txt")
docker compose --env-file "$R/.env" --project-name odoo-vps-odoo \
  --file platform/odoo/compose.yaml logs odoo | grep -iE 'error|upgrad' | head
```

Puis, dans le navigateur (`http://<ip-staging>`) : connexion, ouverture de
fiches avec pièces jointes, page des modules Comics, tâches planifiées
(Réglages → Technique → Actions planifiées : prochaines exécutions cohérentes).

Une erreur « `comic_shop` n'est pas chargé » qui existait déjà sur la source
n'est **pas** un défaut de migration (voir étape 5).

- [ ] Inventaire, copie et démarrage conformes.
- [ ] Contrôles manuels faits (connexion, pièces jointes, modules, crons).

## 4. Rollback, puis retour sur la cible

```bash
docker exec "$(docker compose --env-file "$R/.env" --project-name odoo-vps-odoo \
  --file platform/odoo/compose.yaml ps -q postgres)" \
  psql -U odoo -d odoo -c "CREATE TABLE test_rollback(x int)"
scripts/platform-migrate-odoo.sh rollback "$A" "$R"
scripts/platform-migrate-odoo.sh start    "$A" "$R"     # doit être refusé
cd "$A" && docker compose stop && cd -
scripts/platform-migrate-odoo.sh start    "$A" "$R"
```

Attendu : rollback avec « source relancée et saine » ; la table
`test_rollback` absente de la source ; `start` refusé tant que la source
tourne ; après arrêt de la source, la cible repart, la table présente (ses
données ont été conservées). Supprimer ensuite la table de test.

Mesurer la durée de la coupure (de `freeze-copy` à la fin de `start`) : elle
servira à annoncer la fenêtre de maintenance de la production.

- [ ] Rollback et retour validés, durée de coupure notée.

## 5. Opérations Odoo et correction de `comic_shop`

`comic_shop` est désormais dans Comics-collections-pro. Sur la cible :

```bash
git clone -b 19.0 git@github.com-comics-collections-pro:guepe/Comics-collections-pro.git \
  "$R/odoo/addons/comics-collections-pro"
git -C "$R/odoo/addons/comics-collections" pull
grep addons_path "$R/secrets/odoo/odoo.conf"
```

Si `addons_path` ne liste que `comics-collections`, le remplacer par
`/mnt/extra-addons,/mnt/extra-addons/*` (fichier en lecture seule : `chmod
u+w`, modifier, `chmod 444`), puis :

```bash
docker compose --env-file "$R/.env" --project-name odoo-vps-odoo \
  --file platform/odoo/compose.yaml restart odoo
scripts/platform-odoo.sh update "$R"
scripts/platform-odoo.sh update "$R" module_qui_n_existe_pas    # doit être refusé
```

Attendu : plus d'erreur `comic_shop` dans les logs ; `update` arrête Odoo,
met à jour, le relance ; le module inexistant est refusé **sans** couper Odoo.

- [ ] `comic_shop` chargé, `update` validé, refus validé.

## 6. WordPress

Images (téléchargement d'un tag explicite, digest écrit dans `$R/.env`),
secret root MariaDB, démarrage de MariaDB :

```bash
scripts/platform-image.sh "$R" MARIADB_IMAGE mariadb:11.4
scripts/platform-image.sh "$R" WORDPRESS_IMAGE wordpress:6.8-php8.3-apache
scripts/platform-image.sh "$R" WORDPRESS_CLI_IMAGE wordpress:cli-php8.3
(umask 077 && openssl rand -hex 32 > "$R/secrets/mariadb/root_password")
chmod 444 "$R/secrets/mariadb/root_password"
docker compose --env-file "$R/.env" --project-name odoo-vps-mariadb \
  --file platform/mariadb/compose.yaml up -d --wait
scripts/check-platform.sh "$R"
```

Site de test. Sans DNS, déclarer les noms des sites à deux endroits :
`<ip-staging> wp-test.staging ph-delaval.staging` dans le fichier `hosts` de
ton poste (navigateur), et `127.0.0.1 wp-test.staging ph-delaval.staging`
dans `/etc/hosts` du staging (le monitoring de l'étape 8 y appelle les sites) :

```bash
scripts/wordpress.sh "$R" add wp-test http://wp-test.staging
```

Attendu : « site wp-test prêt » ; `http://wp-test.staging` affiche
l'installation de WordPress ; la terminer. Puis, si possible, **importer un
de tes vrais sites** (export SQL et archive des fichiers de l'hébergeur) dans
un second site :

```bash
scripts/wordpress.sh "$R" add ph-delaval http://ph-delaval.staging
scripts/wordpress.sh "$R" import ph-delaval export.sql.gz site.tar.gz
scripts/wordpress.sh "$R" wp ph-delaval search-replace 'https://ph-delaval.be' \
  'http://ph-delaval.staging' --skip-columns=guid --dry-run
```

Formats acceptés : dump `.sql`, `.sql.gz`, `.sql.bz2` ou `.sql.xz`, archive
`.tar`, `.tar.gz`, `.tar.bz2` ou `.tar.xz` (un `.zip` est refusé avec la
commande de conversion). Attendu : préfixe des tables détecté, avertissements éventuels sur
`.user.ini`/`.htaccess` à noter ; après `search-replace` réel, site navigable
(pages, médias, permaliens, administration).

- [ ] Site neuf créé et installé.
- [ ] Site réel importé et navigable ; avertissements notés.

## 7. Sauvegardes, S3 et test de restauration

Bucket **de test** créé chez le fournisseur, puis :

```bash
scripts/platform-image.sh "$R" RESTIC_IMAGE restic/restic:0.18.1
echo "BACKUP_S3_REGION=<région>" >> "$R/.env"
(umask 077
 echo 's3:https://<endpoint>/<bucket-de-test>/staging' > "$R/secrets/backup/restic_repository"
 openssl rand -base64 32 > "$R/secrets/backup/restic_password"
 printf '[default]\naws_access_key_id = <id>\naws_secret_access_key = <clé>\n' > "$R/secrets/backup/aws_credentials")
scripts/check-platform.sh "$R"
time scripts/platform-backup.sh "$R"
ID=$(ls "$R/backups" | grep -E '^[0-9]{8}T[0-9]{6}Z$' | tail -1)
scripts/platform-restore-test.sh "$R" "$ID"
scripts/platform-fetch.sh "$R" list
scripts/platform-fetch.sh "$R" "$ID"
scripts/platform-restore-test.sh "$R" "$R/backups/s3-$ID"
cat "$R/backups/restore-tests.log"
```

Attendu : ensemble local complet puis « S3 : ensemble … envoyé » ; deux tests
de restauration en **SUCCÈS** (modules, fichiers joints tous présents, HTTP
200 pour Odoo et chaque site) ; aucun conteneur `odoo-vps-restoretest-*`
restant (`docker ps -a`). Noter la durée de la sauvegarde et la taille de
l'ensemble.

- [ ] Sauvegarde locale et S3, deux tests de restauration réussis.

## 8. Monitoring

```bash
scripts/platform-monitor.sh "$R"; echo "code $?"
docker stop odoo-vps-wp-wp-test-wordpress-1
scripts/platform-monitor.sh "$R"
scripts/wordpress.sh "$R" up wp-test
scripts/platform-monitor.sh "$R"
```

Attendu : premier passage « aucun problème » (code 0) ; arrêt détecté
(🔴 conteneur et HTTP), puis « ✅ problème résolu ». Facultatif : créer
`$R/secrets/monitor/telegram_bot_token` et `telegram_chat_id` pour recevoir
les alertes, et ajouter la ligne cron indiquée dans SCRIPTS.md.

- [ ] Détection et résolution vues.

## 8 bis. Planification

Installer les tâches automatiques décrites dans
[README.md](README.md#planification--tâches-automatiques) (cron et
rotation des journaux), puis vérifier le lendemain : compte rendu quotidien
reçu à 7 h 30, nouvel ensemble dans `$R/backups/`, journal
`~/platform-backup.log` sans erreur. `scripts/platform-monitor.sh "$R"
--details` liste à tout moment ce qui est surveillé.

- [ ] Tâches installées, compte rendu et sauvegarde nocturne constatés.

## 9. Retour à l'état historique (fin de test)

Pour remettre le staging comme avant :

```bash
for site in wp-test ph-delaval; do
  docker compose --env-file "$R/.env" --env-file "$R/wordpress/$site/site.env" \
    --project-name "odoo-vps-wp-$site" --file platform/wordpress/compose.yaml down
done
docker compose --env-file "$R/.env" --project-name odoo-vps-mariadb --file platform/mariadb/compose.yaml down
scripts/platform-migrate-odoo.sh rollback "$A" "$R"
```

Garder `$R` pour un nouvel essai ou le supprimer (`sudo rm -rf /srv/docker`,
après avoir arrêté tous ses projets). Le crontab éventuel est à retirer.

- [ ] Staging revenu à l'installation historique (ou laissé sur la cible, au choix).

## À rapporter

Pour chaque étape : OK, ou l'écart constaté (message exact, commande). Aussi :
RAM et disque du staging, durée de coupure de la migration, durée et taille
de la sauvegarde, avertissements de l'import WordPress.
