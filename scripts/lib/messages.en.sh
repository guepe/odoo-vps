# shellcheck shell=bash
# English catalog (see i18n.sh). One key = one printf format (%s).

# fmt is read by msg (i18n.sh), which declares it local.
# shellcheck disable=SC2034
_msg_en() {
	case "$1" in
		check.usage) fmt='Usage: scripts/check-platform.sh /absolute/path/to/root' ;;
		check.illisible_acces) fmt='unreadable (access denied to %s; see: ls -ldn %s)' ;;
		check.illisible_droits) fmt='unreadable (insufficient permissions; see: ls -ln %s)' ;;
		check.absent_ou_vide) fmt='missing or empty' ;;
		check.fichier) fmt='file %s: %s' ;;
		check.backup_fichier) fmt='backup: file %s: %s' ;;
		check.site_secret) fmt='wp-%s: secret %s: %s' ;;
		check.racine_differente) fmt='PLATFORM_ROOT does not match the root to check' ;;
		check.image_mutable) fmt='%s: an immutable image reference is required (sha256)' ;;
		check.ok_images) fmt='%s: valid configuration, immutable images' ;;
		check.ok_image) fmt='%s: valid configuration, immutable image' ;;
		check.fin) fmt='static validation complete; image availability, permissions and restore must be tested separately' ;;
	esac
}
