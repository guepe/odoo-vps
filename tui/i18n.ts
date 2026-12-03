import { MESSAGES } from "./messages"

export type Lang = "fr" | "en"

let courante: Lang = "fr"

// Langue de l'interface d'après ODOO_VPS_LANG (fr | en) ; tout le reste donne fr.
export function langDepuis(env: Record<string, string | undefined>): Lang {
  return env.ODOO_VPS_LANG?.trim().toLowerCase() === "en" ? "en" : "fr"
}

export function setLang(l: Lang): void {
  courante = l
}

export function getLang(): Lang {
  return courante
}

// Texte d'une clé dans la langue courante, avec {nom} remplacé par vars.nom.
// Une clé inconnue ou une variable manquante lève une erreur.
export function t(cle: string, vars: Record<string, string | number> = {}): string {
  const texte = (MESSAGES[courante] as Record<string, string>)[cle]
  if (texte === undefined) throw new Error(`clé de message inconnue : ${cle}`)
  return texte.replace(/\{(\w+)\}/g, (_, nom: string) => {
    if (!(nom in vars)) throw new Error(`variable manquante {${nom}} pour ${cle}`)
    return String(vars[nom])
  })
}
