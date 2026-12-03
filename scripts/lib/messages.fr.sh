# shellcheck shell=bash
# Catalogue français (voir i18n.sh). Une clé = un format printf (%s).

# fmt est lu par msg (i18n.sh), qui l'a déclarée locale.
# shellcheck disable=SC2034
_msg_fr() {
	case "$1" in
		check.usage) fmt='Usage : scripts/check-platform.sh /chemin/absolu/vers/la/racine' ;;
		check.illisible_acces) fmt='illisible (accès refusé à %s ; voir : ls -ldn %s)' ;;
		check.illisible_droits) fmt='illisible (droits insuffisants ; voir : ls -ln %s)' ;;
		check.absent_ou_vide) fmt='absent ou vide' ;;
		check.fichier) fmt='fichier %s : %s' ;;
		check.backup_fichier) fmt='backup : fichier %s : %s' ;;
		check.site_secret) fmt='wp-%s : secret %s : %s' ;;
		check.racine_differente) fmt='PLATFORM_ROOT ne correspond pas à la racine à vérifier' ;;
		check.image_mutable) fmt="%s : une référence d'image immuable est obligatoire (sha256)" ;;
		check.ok_images) fmt='%s : configuration valide, images immuables' ;;
		check.ok_image) fmt='%s : configuration valide, image immuable' ;;
		check.fin) fmt='validation statique terminée ; disponibilité des images, permissions et restauration à tester séparément' ;;
		fetch.usage) fmt='usage : scripts/platform-fetch.sh <racine> list|list-images|load-image <ref>|<identifiant> [destination]' ;;
		fetch.s3_absent) fmt='S3 non configuré : %s absent' ;;
		fetch.load_usage) fmt='usage : scripts/platform-fetch.sh <racine> load-image <sha256:...> (ID local complet, voir : list-images)' ;;
		fetch.image_presente) fmt='image %s déjà présente' ;;
		fetch.image_chargement) fmt="chargement de l'image %s depuis S3" ;;
		fetch.image_introuvable) fmt='image %s introuvable ou illisible dans le dépôt (voir : list-images)' ;;
		fetch.image_id_perdu) fmt="image chargée mais %s absente ensuite : ce moteur Docker ne conserve pas l'ID de l'image" ;;
		fetch.image_ok) fmt='image %s chargée et vérifiée' ;;
		fetch.id_invalide) fmt="identifiant invalide : '%s' (ex. 20261113T020000Z, voir : list)" ;;
		fetch.dest_relative) fmt='destination : chemin absolu attendu' ;;
		fetch.dest_existe) fmt='la destination existe déjà : %s' ;;
		fetch.recuperation) fmt="récupération de l'ensemble %s" ;;
		fetch.set_introuvable) fmt='ensemble %s introuvable dans le dépôt (voir : list)' ;;
		fetch.set_incomplet) fmt='ensemble %s incomplet dans le dépôt' ;;
		fetch.verif) fmt='vérification des empreintes' ;;
		fetch.empreintes) fmt='empreintes invalides' ;;
		fetch.ok) fmt='ensemble %s récupéré et vérifié : %s' ;;
		lib.racine_invalide) fmt="racine invalide : '%s' (chemin absolu d'une racine préparée)" ;;
		lib.env_absent) fmt='%s/.env absent (voir scripts/prepare-platform.sh)' ;;
		lib.racine_differente) fmt='PLATFORM_ROOT de %s/.env ne correspond pas à la racine donnée' ;;
		lib.docker_injoignable) fmt='moteur Docker injoignable' ;;
		lib.attente) fmt='attente de %s (%s)…' ;;
		lib.caddy_vide) fmt='CADDY_IMAGE vide : nécessaire pour manipuler les fichiers des conteneurs' ;;
		lib.hint_locale) fmt='image locale (non téléchargeable) : la recharger depuis une sauvegarde --images (docker image load) ou la reconstruire' ;;
		lib.hint_pull) fmt="la récupérer à l'identique : docker pull %s" ;;
	esac
}
