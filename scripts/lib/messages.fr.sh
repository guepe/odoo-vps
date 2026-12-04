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
	esac
}
