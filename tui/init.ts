import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { t } from "./i18n"
import { validerProfil } from "./profile"

// Racines essayées, dans l'ordre, quand --racine n'est pas donné.
export const RACINES_USUELLES = ["/srv/docker", "/srv/odoo-vps"]

export const usageInit = () => t("usage.init")

interface OptionsInit {
  nom?: string
  racine?: string
  site?: string
  racinePlan?: string
  fichier: string
  force: boolean
}

function lire(argv: string[], fichier: string): OptionsInit {
  const o: OptionsInit = { fichier, force: false }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]!
    const v = argv[i + 1]
    if (a === "--force") o.force = true
    else if (a === "--profile" && v) o.nom = argv[++i]
    else if (a === "--racine" && v) o.racine = argv[++i]
    else if (a === "--site" && v) o.site = argv[++i]
    else if (a === "--racine-plan" && v) o.racinePlan = argv[++i]
    else if (a === "--profiles" && v) o.fichier = argv[++i]!
    else throw new Error(t("erreur.option.inconnue", { option: a, usage: usageInit() }))
  }
  return o
}

function deviner(racine: string | undefined, candidats: string[]): string {
  if (racine) return racine
  const trouves = candidats.filter((c) => existsSync(join(c, ".env")))
  if (trouves.length === 1) return trouves[0]!
  throw new Error(
    trouves.length ? t("erreur.init.racinePlusieurs", { racines: trouves.join(", ") }) : t("erreur.init.racineAucune"),
  )
}

function sites(racine: string): string[] {
  const dossier = join(racine, "wordpress")
  if (!existsSync(dossier)) return []
  return readdirSync(dossier)
    .filter((s) => existsSync(join(dossier, s, "site.env")))
    .sort()
}

// Crée ou met à jour un profil dans le fichier de profils, sans toucher aux autres.
// Renvoie le message à afficher ; lève une erreur en cas de refus (rien n'est écrit).
export async function initProfil(argv: string[], defaut: string, candidats = RACINES_USUELLES): Promise<string> {
  const o = lire(argv, defaut)
  if (!o.nom) throw new Error(t("erreur.init.nomObligatoire", { usage: usageInit() }))
  const racine = deviner(o.racine, candidats)
  let site = o.site
  if (!site) {
    const trouves = sites(racine)
    if (trouves.length === 0) throw new Error(t("erreur.init.siteAucun", { racine }))
    if (trouves.length > 1) throw new Error(t("erreur.init.sitePlusieurs", { racine, sites: trouves.join(", ") }))
    site = trouves[0]
  }
  const brut: Record<string, string> = { racine }
  if (o.racinePlan) brut.racinePlan = o.racinePlan
  brut.site = site!
  validerProfil(o.nom, brut)

  let data: Record<string, unknown> = {}
  if (existsSync(o.fichier)) {
    try {
      data = JSON.parse(readFileSync(o.fichier, "utf8"))
      if (typeof data !== "object" || data === null || Array.isArray(data)) throw new Error()
    } catch {
      throw new Error(t("erreur.profil.fichierIllisible", { fichier: o.fichier }))
    }
  }
  const ancien = data[o.nom]
  const existe = ancien !== undefined
  if (existe && JSON.stringify(ancien) === JSON.stringify(brut)) return t("init.aJour", { nom: o.nom, fichier: o.fichier })
  if (existe && !o.force) {
    throw new Error(t("erreur.init.existeDeja", { nom: o.nom }))
  }
  data[o.nom] = brut
  mkdirSync(dirname(o.fichier), { recursive: true })
  writeFileSync(o.fichier, JSON.stringify(data, null, 2) + "\n")
  return t(existe ? "init.misAJour" : "init.cree", { nom: o.nom, fichier: o.fichier, racine, site: site! })
}
