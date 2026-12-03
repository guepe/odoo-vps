// Données et logique du mode DÉMO : aucune exécution de script, aucun accès
// à Docker, à S3 ou à un serveur. Les sorties sont synthétiques, écrites à la
// main d'après le format des scripts du dépôt (préfixes [script], marqueurs
// BLOQUANT / attention / PRÊT / NON PRÊT).

import type { ActionId, Selection } from "./actions"
import { t } from "./i18n"

export type { ActionId }
export type Scenario = "reussi" | "bloque"

export interface Outcome {
  code: number
  lines: string[]
}

export const SCENARIOS: Record<Scenario, string> = {
  get reussi() {
    return t("scenario.reussi")
  },
  get bloque() {
    return t("scenario.bloque")
  },
}

// Sites proposés en démo (en réel, ils viennent de <racine>/wordpress/).
export const SITES_DEMO = ["blog", "boutique"]

// Sorties imitées des scripts, encore en français.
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
        ...(wp ? [`${P} attention : MariaDB n'est restaurée qu'une fois : les autres sites de l'ensemble (boutique) ne pourront plus l'être par apply, seulement par scripts/wordpress.sh import`] : []),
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

function composantsDemo(sel: Selection): string[] {
  if (sel.composant === "tous" || sel.composant === "socle") return ["odoo", "couchdb", `wordpress:${sel.site}`]
  return [sel.composant === "wordpress" ? `wordpress:${sel.site}` : sel.composant]
}

function verify(sc: Scenario, sel: Selection): Outcome {
  const comp = composantsDemo(sel)
  const cible = (c: string) =>
    c === "odoo"
      ? ["Odoo : conteneurs en marche", "Odoo /web/health : HTTP 200", "Odoo /web/login : HTTP 200"]
      : c === "couchdb"
        ? ["CouchDB : conteneurs en marche", "CouchDB /_up : HTTP 401"]
        : [`WordPress ${c.slice("wordpress:".length)} : conteneurs en marche`, `WordPress ${c.slice("wordpress:".length)} wp-login.php : HTTP 200`]
  if (sc === "reussi")
    return {
      code: 0,
      lines: [
        ...comp.flatMap((c) => [`${P} === vérification de ${c} ===`, ...cible(c).map((l) => `${P} ${l}`)]),
        `${P} tout est conforme : conteneurs en marche, services qui répondent (Caddy, DNS et certificats non vérifiés)`,
      ],
    }
  return {
    code: 1,
    lines: [
      ...comp.flatMap((c, i) =>
        i === 0
          ? [`${P} === vérification de ${c} ===`, `${P} ÉCHEC : ${c === "odoo" ? "Odoo" : c === "couchdb" ? "CouchDB" : "WordPress " + sel.site} : aucun conteneur en marche`]
          : [`${P} === vérification de ${c} ===`, ...cible(c).map((l) => `${P} ${l}`)],
      ),
      `${P} 1 composant(s) en échec`,
    ],
  }
}

function reprise(sc: Scenario, sel: Selection): Outcome {
  const l = (heure: string, comp: string, res: string, duree?: string) =>
    `2026-11-29T${heure}Z\tensemble=20261129T020000Z\tcomposant=${comp}\tresultat=${res}${duree ? `\tduree=${duree}s` : ""}`
  return {
    code: 0,
    lines: [
      l("14:17:19", "socle", "SUCCÈS", "3"),
      l("14:21:51", `wordpress:${sel.site}`, "SUCCÈS", "17"),
      l("14:40:11", "odoo", "SUCCÈS", "27"),
      l("14:40:36", "start:odoo", "SUCCÈS"),
      l("15:12:11", `verify:wordpress:${sel.site}`, sc === "reussi" ? "SUCCÈS" : "ÉCHEC"),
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
    case "verify": return verify(scenario, sel)
    case "reprise": return reprise(scenario, sel)
  }
}
