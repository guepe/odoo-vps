// Données et logique du mode DÉMO : aucune exécution de script, aucun accès
// à Docker, à S3 ou à un serveur. Les sorties sont synthétiques, écrites à la
// main d'après le format des scripts du dépôt (préfixes [script], marqueurs
// BLOQUANT / attention / PRÊT / NON PRÊT).

import type { ActionId, Selection } from "./actions"

export type { ActionId }
export type Scenario = "reussi" | "bloque"

export interface Outcome {
  code: number
  lines: string[]
}

export const SCENARIOS: Record<Scenario, string> = {
  reussi: "Cas réussi",
  bloque: "Cas bloqué",
}

// Sites proposés en démo (en réel, ils viennent de <racine>/wordpress/).
export const SITES_DEMO = ["blog", "boutique"]

const P = "[platform-restore]"
const C = "[check-platform]"

function check(sc: Scenario): Outcome {
  if (sc === "reussi")
    return {
      code: 0,
      lines: [
        `${C} caddy : configuration valide, images immuables`,
        `${C} odoo : configuration valide, images immuables`,
        `${C} mariadb : configuration valide, images immuables`,
        ...SITES_DEMO.map((s) => `${C} wp-${s} : configuration valide, images immuables`),
        `${C} validation statique terminée ; disponibilité des images, permissions et restauration à tester séparément`,
      ],
    }
  return {
    code: 1,
    lines: [
      `${C} caddy : configuration valide, images immuables`,
      `${C} odoo : configuration valide, images immuables`,
      `${C} mariadb : configuration valide, images immuables`,
      `${C} wp-blog : configuration valide, images immuables`,
      `${C} ERREUR : wp-boutique : secret absent ou vide : secrets/wordpress/boutique/db_password`,
    ],
  }
}

function list(sc: Scenario): Outcome {
  if (sc === "reussi")
    return {
      code: 0,
      lines: [
        "ID        Time                 Host      Tags",
        "-----------------------------------------------------------------------",
        "3f9a1c02  2026-11-27 02:00:11  odoo-vps  platform,set:20261127T020000Z",
        "b71d0e45  2026-11-28 02:00:09  odoo-vps  platform,set:20261128T020000Z",
        "c04e77aa  2026-11-29 02:00:14  odoo-vps  platform,set:20261129T020000Z",
        "-----------------------------------------------------------------------",
        "3 snapshots",
      ],
    }
  return { code: 1, lines: ["Fatal: unable to open repository at s3:s3.example.invalid/demo: connection refused"] }
}

function images(sc: Scenario): Outcome {
  if (sc === "reussi")
    return {
      code: 0,
      lines: [
        "ID        Time                 Host      Tags",
        "-----------------------------------------------------------------------",
        "9d2e10aa  2026-11-20 02:10:03  odoo-vps  image:odoo-vps/odoo:19.0-local",
        "e5b7c3f1  2026-11-20 02:10:41  odoo-vps  image:odoo-vps/wordpress:6.8-local",
        "-----------------------------------------------------------------------",
        "2 snapshots",
      ],
    }
  return { code: 1, lines: ["Fatal: unable to open repository at s3:s3.example.invalid/demo: connection refused"] }
}

function tests(sc: Scenario): Outcome {
  const ligne = (jour: string, res: string, duree: number) =>
    `${jour}T03:30:00Z · ensemble=${jour.replaceAll("-", "")}T020000Z · source=/srv/odoo-vps/backups/${jour.replaceAll("-", "")}T020000Z · resultat=${res} · duree=${duree}s · wordpress:blog`
  return {
    code: 0,
    lines: [
      ligne("2026-11-22", "SUCCÈS", 212),
      ligne("2026-11-26", "SUCCÈS", 218),
      ligne("2026-11-29", sc === "reussi" ? "SUCCÈS" : "ÉCHEC", sc === "reussi" ? 215 : 61),
    ],
  }
}

function plan(sc: Scenario, sel: Selection): Outcome {
  const comp = sel.composant === "tous" ? ["socle", "couchdb", `wordpress:${sel.site}`, "odoo"] : [sel.composant === "wordpress" ? `wordpress:${sel.site}` : sel.composant]
  const wp = comp.some((c) => c.startsWith("wordpress:"))
  const entete = `${P} ensemble : 20261129T020000Z (${comp.length} composant(s) : ${comp.join(", ")})`
  if (sc === "reussi")
    return {
      code: 0,
      lines: [
        entete,
        `${P} sommes de contrôle : conformes`,
        `${P} attention : Docker injoignable, conteneurs et images non vérifiés`,
        ...(wp ? [`${P} attention : image WORDPRESS_IMAGE du site.env non contrôlée (seule l'image commune l'est)`] : []),
        `${P} --- ce que apply ferait (composants : ${comp.join(", ")}) ---`,
        ...comp.map((c) => `${P}   - ${c}`),
        `${P} --- verdict ---`,
        `${P} PRÊT : aucun point bloquant, ${wp ? 2 : 1} avertissement(s)`,
      ],
    }
  const cible = comp[0]!
  return {
    code: 1,
    lines: [
      entete,
      `${P} BLOQUANT : somme de contrôle différente : ${cible.startsWith("wordpress:") ? "wordpress/" + sel.site + "/html.tar" : cible + "/data.tar"}`,
      `${P} BLOQUANT : ${cible.startsWith("wordpress:") ? "site WordPress déjà présent : " + sel.site : "composant déjà présent : " + cible}`,
      `${P} attention : Docker injoignable, conteneurs et images non vérifiés`,
      `${P} --- ce que apply ferait (composants : ${comp.join(", ")}) ---`,
      `${P} --- verdict ---`,
      `${P} NON PRÊT : 2 point(s) bloquant(s), 1 avertissement(s)`,
    ],
  }
}

export function runDemo(action: ActionId, scenario: Scenario, sel: Selection = { site: "blog", composant: "wordpress" }): Outcome {
  switch (action) {
    case "check": return check(scenario)
    case "list": return list(scenario)
    case "images": return images(scenario)
    case "tests": return tests(scenario)
    case "plan": return plan(scenario, sel)
  }
}
