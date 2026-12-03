# shellcheck shell=bash
# Messages des scripts en français (défaut) ou en anglais, d'après
# ODOO_VPS_LANG (fr | en, casse ignorée ; absente ou inconnue : fr).
# Chargé par `source`, sans effet s'il l'est deux fois. Compatible bash 3.2.
#
# Usage : echo "[script] $(msg cle "$valeur")" >&2
# `msg` écrit sur stdout, sans retour à la ligne, le format printf de la clé.
# Clé inconnue : la clé est écrite telle quelle et le code de retour est 1.
# Catalogues : messages.fr.sh et messages.en.sh (mêmes clés, mêmes %s).

if [[ -z "${_I18N_LOADED:-}" ]]; then
	_I18N_LOADED=1
	_I18N_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
	case "$(printf '%s' "${ODOO_VPS_LANG:-}" | tr '[:upper:]' '[:lower:]')" in
		en) i18n_lang=en ;;
		*) i18n_lang=fr ;;
	esac
	# shellcheck source=scripts/lib/messages.fr.sh
	source "${_I18N_DIR}/messages.fr.sh"
	# shellcheck source=scripts/lib/messages.en.sh
	source "${_I18N_DIR}/messages.en.sh"

	msg() {
		local key="$1" fmt=""
		shift
		"_msg_${i18n_lang}" "${key}"
		if [[ -z "${fmt}" ]]; then
			printf '%s' "${key}"
			return 1
		fi
		# shellcheck disable=SC2059 # le format vient des catalogues, pas de l'utilisateur
		printf -- "${fmt}" "$@"
	}
fi
