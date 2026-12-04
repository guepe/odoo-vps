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
		fetch.usage) fmt='usage: scripts/platform-fetch.sh <root> list|list-images|load-image <ref>|<identifier> [destination]' ;;
		fetch.s3_absent) fmt='S3 not configured: %s missing' ;;
		fetch.load_usage) fmt='usage: scripts/platform-fetch.sh <root> load-image <sha256:...> (full local ID, see: list-images)' ;;
		fetch.image_presente) fmt='image %s already present' ;;
		fetch.image_chargement) fmt='loading image %s from S3' ;;
		fetch.image_introuvable) fmt='image %s not found or unreadable in the repository (see: list-images)' ;;
		fetch.image_id_perdu) fmt='image loaded but %s is missing afterwards: this Docker engine does not keep the image ID' ;;
		fetch.image_ok) fmt='image %s loaded and verified' ;;
		fetch.id_invalide) fmt="invalid identifier: '%s' (e.g. 20261113T020000Z, see: list)" ;;
		fetch.dest_relative) fmt='destination: absolute path expected' ;;
		fetch.dest_existe) fmt='the destination already exists: %s' ;;
		fetch.recuperation) fmt='fetching set %s' ;;
		fetch.set_introuvable) fmt='set %s not found in the repository (see: list)' ;;
		fetch.set_incomplet) fmt='set %s incomplete in the repository' ;;
		fetch.verif) fmt='verifying checksums' ;;
		fetch.empreintes) fmt='invalid checksums' ;;
		fetch.ok) fmt='set %s fetched and verified: %s' ;;
		lib.racine_invalide) fmt="invalid root: '%s' (absolute path of a prepared root)" ;;
		lib.env_absent) fmt='%s/.env missing (see scripts/prepare-platform.sh)' ;;
		lib.racine_differente) fmt='PLATFORM_ROOT in %s/.env does not match the given root' ;;
		lib.docker_injoignable) fmt='Docker engine unreachable' ;;
		lib.attente) fmt='waiting for %s (%s)…' ;;
		lib.caddy_vide) fmt='CADDY_IMAGE is empty: needed to handle container files' ;;
		lib.hint_locale) fmt='local image (cannot be downloaded): reload it from an --images backup (docker image load) or rebuild it' ;;
		lib.hint_pull) fmt='fetch it identically: docker pull %s' ;;
	esac
}
