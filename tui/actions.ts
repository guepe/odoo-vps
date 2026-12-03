// Registre fermé des actions : la seule source de ce que l'interface peut
// lancer ou lire. Aucune ne restaure ni ne démarre quoi que ce soit : apply, start
// et stop restent à la ligne de commande. Seule écriture possible : la ligne que
// `verify` ajoute au journal de reprise (backups/restore-runs.log).

import { t } from "./i18n"

export type ActionId = "check" | "list" | "images" | "plan" | "verify" | "tests" | "reprise"

export type Composant = "tous" | "socle" | "couchdb" | "odoo" | "wordpress"
export const COMPOSANTS: Composant[] = ["tous", "socle", "couchdb", "odoo", "wordpress"]

export interface Profile {
  nom: string
  // Racine préparée de la plateforme : vérification, sauvegardes, journal des tests.
  racine: string
  // Racine (vierge) pour le plan ; par défaut la même.
  racinePlan: string
  // Site par défaut ; les autres sont détectés sous <racine>/wordpress/.
  site: string
  // `latest`, un identifiant sous <racinePlan>/backups/ ou un chemin absolu.
  ensemble: string
}

// Paramètres choisis à l'écran (touches s et o).
export interface Selection {
  site: string
  composant: Composant
}

export interface Action {
  id: ActionId
  label: string
  // Un caractère Unicode courant (largeur 1) : seul visible quand le menu est replié.
  icone: string
  // Identifiant stable du groupe (pour les comparaisons) et son titre traduit.
  groupeId: "configuration" | "s3" | "reprise" | "journaux"
  // Titre sous lequel l'action est rangée dans le menu (actions consécutives).
  groupe: string
  // Un script du dépôt, ou la lecture d'un fichier (journal des tests).
  type: "script" | "fichier"
  script: string
  argv: (p: Profile, s: Selection) => string[]
  fichier?: (p: Profile) => string
}

const nomComposant = (s: Selection) => (s.composant === "wordpress" ? `wordpress:${s.site}` : s.composant)

// Composants que verify sait contrôler : jamais le socle (rien à contrôler en HTTP).
const composantsVerify = (s: Selection) =>
  s.composant === "tous" || s.composant === "socle" ? `odoo,couchdb,wordpress:${s.site}` : nomComposant(s)

export const ACTIONS: Action[] = [
  {
    id: "check",
    get label() {
      return t("action.check")
    },
    icone: "✓",
    groupeId: "configuration",
    get groupe() {
      return t("groupe.configuration")
    },
    type: "script",
    script: "check-platform.sh",
    argv: (p) => [p.racine],
  },
  {
    id: "list",
    get label() {
      return t("action.list")
    },
    icone: "≡",
    groupeId: "s3",
    get groupe() {
      return t("groupe.s3")
    },
    type: "script",
    script: "platform-fetch.sh",
    argv: (p) => [p.racine, "list"],
  },
  {
    id: "images",
    get label() {
      return t("action.images")
    },
    icone: "▣",
    groupeId: "s3",
    get groupe() {
      return t("groupe.s3")
    },
    type: "script",
    script: "platform-fetch.sh",
    argv: (p) => [p.racine, "list-images"],
  },
  {
    id: "plan",
    get label() {
      return t("action.plan")
    },
    icone: "◇",
    groupeId: "reprise",
    get groupe() {
      return t("groupe.reprise")
    },
    type: "script",
    script: "platform-restore.sh",
    argv: (p, s) => [p.racinePlan, "plan", p.ensemble, ...(s.composant === "tous" ? [] : ["--only", nomComposant(s)])],
  },
  {
    // Contrôle les services démarrés de la plateforme (racine), pas la racine de plan.
    id: "verify",
    get label() {
      return t("action.verify")
    },
    icone: "◉",
    groupeId: "reprise",
    get groupe() {
      return t("groupe.reprise")
    },
    type: "script",
    script: "platform-restore.sh",
    argv: (p, s) => [p.racine, "verify", p.ensemble, "--only", composantsVerify(s)],
  },
  {
    id: "tests",
    get label() {
      return t("action.tests")
    },
    icone: "▤",
    groupeId: "journaux",
    get groupe() {
      return t("groupe.journaux")
    },
    type: "fichier",
    script: "",
    argv: () => [],
    fichier: (p) => `${p.racine}/backups/restore-tests.log`,
  },
  {
    id: "reprise",
    get label() {
      return t("action.reprise")
    },
    icone: "↻",
    groupeId: "journaux",
    get groupe() {
      return t("groupe.journaux")
    },
    type: "fichier",
    script: "",
    argv: () => [],
    fichier: (p) => `${p.racine}/backups/restore-runs.log`,
  },
]

// Ce que « tout actualiser » lance, dans cet ordre : cinq lectures, jamais
// apply, start ni stop (verify ajoute seulement sa ligne au journal de reprise).
// Les journaux n'en font pas partie.
export const ACTUALISABLES: ActionId[] = ["check", "list", "images", "plan", "verify"]

// Arguments qui écrivent, téléchargent, appliquent ou démarrent : refusés quoi qu'il arrive.
const INTERDITS = ["apply", "start", "stop", "load-image", "--confirm", "--pull-images"]

export function assertLectureSeule(argv: readonly string[]): void {
  for (const a of argv) {
    for (const interdit of INTERDITS) {
      if (a === interdit || a.startsWith(interdit + "=")) {
        throw new Error(t("action.interdit", { arg: interdit }))
      }
    }
  }
}

const MODELE: Profile = { nom: "", racine: "<racine>", racinePlan: "<racine>", site: "<site>", ensemble: "<ensemble>" }

// Commande telle qu'on la taperait à la main, pour l'affichage.
export function commandeTexte(a: Action, p?: Profile, s?: Selection): string {
  const prof = p ?? MODELE
  const sel = s ?? { site: "<site>", composant: p ? "tous" : "wordpress" }
  if (a.type === "fichier") return t("action.lecture", { fichier: a.fichier!(prof) })
  return ["scripts/" + a.script, ...a.argv(prof, sel)].join(" ")
}
