import { expect, test } from "bun:test"
import { lireOptions, validerProfil } from "./profile"
import { ACTIONS, assertLectureSeule, commandeTexte } from "./actions"

const ok = { racine: "/srv/odoo-vps", site: "blog" }

test("profil valide : valeurs par défaut", () => {
  expect(validerProfil("staging", ok)).toEqual({
    nom: "staging", racine: "/srv/odoo-vps", racinePlan: "/srv/odoo-vps", site: "blog", ensemble: "latest",
  })
})

test("profil invalide : racine relative, site exotique, options déguisées, retour à la ligne", () => {
  expect(() => validerProfil("x", { ...ok, racine: "srv/x" })).toThrow()
  expect(() => validerProfil("x", { ...ok, racine: "/srv/a\nb" })).toThrow()
  expect(() => validerProfil("x", { ...ok, site: "a b" })).toThrow()
  expect(() => validerProfil("x", { ...ok, site: "../x" })).toThrow()
  expect(() => validerProfil("x", { ...ok, ensemble: "--confirm" })).toThrow()
  expect(() => validerProfil("x", { site: "blog" })).toThrow()
})

test("options : sans option = démo, option inconnue refusée", () => {
  expect(lireOptions([], "/f").profil).toBeUndefined()
  expect(lireOptions(["--profile", "staging"], "/f").profil).toBe("staging")
  expect(() => lireOptions(["--apply"], "/f")).toThrow()
})

test("le registre : sept actions, aucune ne contient d'argument interdit", () => {
  const p = validerProfil("s", { ...ok, racinePlan: "/srv/reprise", ensemble: "20261129T020000Z" })
  const s = { site: "blog", composant: "wordpress" as const }
  expect(ACTIONS.map((a) => a.id)).toEqual(["check", "list", "images", "plan", "verify", "tests", "reprise"])
  for (const a of ACTIONS) assertLectureSeule(a.argv(p, s))
  const plan = ACTIONS[3]!
  expect(plan.argv(p, s)).toEqual(["/srv/reprise", "plan", "20261129T020000Z", "--only", "wordpress:blog"])
  expect(plan.argv(p, { ...s, composant: "odoo" })).toEqual(["/srv/reprise", "plan", "20261129T020000Z", "--only", "odoo"])
  expect(plan.argv(p, { ...s, composant: "tous" })).toEqual(["/srv/reprise", "plan", "20261129T020000Z"])
  expect(ACTIONS[2]!.argv(p, s)).toEqual(["/srv/odoo-vps", "list-images"])
  expect(commandeTexte(ACTIONS[1]!, p, s)).toBe("scripts/platform-fetch.sh /srv/odoo-vps list")
  expect(commandeTexte(ACTIONS[5]!, p, s)).toContain("/srv/odoo-vps/backups/restore-tests.log")
  expect(commandeTexte(ACTIONS[6]!, p, s)).toContain("/srv/odoo-vps/backups/restore-runs.log")
})

test("verify : racine de la plateforme, --only selon le composant, jamais de socle", () => {
  const p = validerProfil("s", { ...ok, racinePlan: "/srv/reprise", ensemble: "20261129T020000Z" })
  const verify = ACTIONS[4]!
  const s = { site: "blog", composant: "wordpress" as const }
  expect(verify.script).toBe("platform-restore.sh")
  expect(verify.argv(p, s)).toEqual(["/srv/odoo-vps", "verify", "20261129T020000Z", "--only", "wordpress:blog"])
  expect(verify.argv(p, { ...s, composant: "odoo" })).toEqual(["/srv/odoo-vps", "verify", "20261129T020000Z", "--only", "odoo"])
  expect(verify.argv(p, { ...s, composant: "couchdb" })).toEqual(["/srv/odoo-vps", "verify", "20261129T020000Z", "--only", "couchdb"])
  for (const c of ["tous", "socle"] as const)
    expect(verify.argv(p, { ...s, composant: c })).toEqual(["/srv/odoo-vps", "verify", "20261129T020000Z", "--only", "odoo,couchdb,wordpress:blog"])
})

test("le garde-fou refuse apply, start, stop, load-image, --confirm et --pull-images", () => {
  for (const x of ["apply", "start", "stop", "load-image", "--confirm", "--confirm=1", "--pull-images"])
    expect(() => assertLectureSeule(["/r", x])).toThrow()
})

test("option --repo", () => {
  expect(lireOptions(["--repo", "/srv/odoo-vps"], "/f").depot).toBe("/srv/odoo-vps")
  expect(() => lireOptions(["--repo"], "/f")).toThrow()
})
