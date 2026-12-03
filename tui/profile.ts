import type { Profile } from "./actions"
import { t } from "./i18n"

const RE_SITE = /^[A-Za-z0-9][A-Za-z0-9_.-]*$/
// Pas d'option déguisée, pas de saut de ligne ni d'octet nul.
const sain = (s: string) => !/[\0\r\n]/.test(s) && !s.startsWith("-")

export interface Brut {
  racine?: unknown
  racinePlan?: unknown
  site?: unknown
  ensemble?: unknown
}

export function validerProfil(nom: string, b: Brut): Profile {
  const str = (v: unknown, champ: string) => {
    if (typeof v !== "string" || v === "" || !sain(v)) throw new Error(t("erreur.profil.champ", { nom, champ }))
    return v
  }
  const racine = str(b.racine, "racine")
  if (!racine.startsWith("/")) throw new Error(t("erreur.profil.racine", { nom }))
  const racinePlan = b.racinePlan === undefined ? racine : str(b.racinePlan, "racinePlan")
  if (!racinePlan.startsWith("/")) throw new Error(t("erreur.profil.racinePlan", { nom }))
  const site = str(b.site, "site")
  if (!RE_SITE.test(site)) throw new Error(t("erreur.profil.site", { nom }))
  const ensemble = b.ensemble === undefined ? "latest" : str(b.ensemble, "ensemble")
  return { nom, racine, racinePlan, site, ensemble }
}

export interface Options {
  profil?: string
  fichier: string
  // Racine du dépôt (là où se trouve scripts/), si elle n'est pas déduite.
  depot?: string
}

export const usage = () => t("usage.profil")

export function lireOptions(argv: string[], defaut: string): Options {
  const o: Options = { fichier: defaut }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]!
    if (a === "--profile" && argv[i + 1]) o.profil = argv[++i]!
    else if (a === "--profiles" && argv[i + 1]) o.fichier = argv[++i]!
    else if (a === "--repo" && argv[i + 1]) o.depot = argv[++i]!
    else throw new Error(t("erreur.option.inconnue", { option: a, usage: usage() }))
  }
  return o
}

export async function chargerProfil(o: Options): Promise<Profile | undefined> {
  if (!o.profil) return undefined
  const f = Bun.file(o.fichier)
  if (!(await f.exists())) throw new Error(t("erreur.profil.fichierAbsent", { fichier: o.fichier }))
  let data: Record<string, Brut>
  try {
    data = (await f.json()) as Record<string, Brut>
  } catch {
    throw new Error(t("erreur.profil.fichierIllisible", { fichier: o.fichier }))
  }
  const b = data[o.profil]
  if (!b || typeof b !== "object") throw new Error(t("erreur.profil.introuvable", { nom: o.profil }))
  return validerProfil(o.profil, b)
}
