// Registre fermé des actions : la seule source de ce que l'interface peut
// lancer ou lire. Toutes sont en lecture seule ; aucune ne modifie la plateforme.

export type ActionId = "check" | "list" | "images" | "plan" | "tests"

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
  // Un script du dépôt, ou la lecture d'un fichier (journal des tests).
  type: "script" | "fichier"
  script: string
  argv: (p: Profile, s: Selection) => string[]
  fichier?: (p: Profile) => string
}

const nomComposant = (s: Selection) => (s.composant === "wordpress" ? `wordpress:${s.site}` : s.composant)

export const ACTIONS: Action[] = [
  { id: "check", label: "Vérifier la configuration", type: "script", script: "check-platform.sh", argv: (p) => [p.racine] },
  {
    id: "list",
    label: "Lister les sauvegardes S3",
    type: "script",
    script: "platform-fetch.sh",
    argv: (p) => [p.racine, "list"],
  },
  {
    id: "images",
    label: "Lister les images sauvegardées",
    type: "script",
    script: "platform-fetch.sh",
    argv: (p) => [p.racine, "list-images"],
  },
  {
    id: "plan",
    label: "Afficher un plan de restauration",
    type: "script",
    script: "platform-restore.sh",
    argv: (p, s) => [p.racinePlan, "plan", p.ensemble, ...(s.composant === "tous" ? [] : ["--only", nomComposant(s)])],
  },
  {
    id: "tests",
    label: "Journal des tests de restauration",
    type: "fichier",
    script: "",
    argv: () => [],
    fichier: (p) => `${p.racine}/backups/restore-tests.log`,
  },
]

// Arguments qui écrivent, téléchargent ou appliquent : refusés quoi qu'il arrive.
const INTERDITS = ["apply", "load-image", "--confirm", "--pull-images"]

export function assertLectureSeule(argv: readonly string[]): void {
  for (const a of argv) {
    for (const interdit of INTERDITS) {
      if (a === interdit || a.startsWith(interdit + "=")) {
        throw new Error(`argument interdit dans l'interface : ${interdit}`)
      }
    }
  }
}

const MODELE: Profile = { nom: "", racine: "<racine>", racinePlan: "<racine>", site: "<site>", ensemble: "<ensemble>" }

// Commande telle qu'on la taperait à la main, pour l'affichage.
export function commandeTexte(a: Action, p?: Profile, s?: Selection): string {
  const prof = p ?? MODELE
  const sel = s ?? { site: "<site>", composant: p ? "tous" : "wordpress" }
  if (a.type === "fichier") return `lecture de ${a.fichier!(prof)} (dernières lignes)`
  return ["scripts/" + a.script, ...a.argv(prof, sel)].join(" ")
}
