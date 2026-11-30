import { expect, test } from "bun:test"
import { ACTIONS } from "./actions"
import { runDemo } from "./demo"
import { countWarnings, lineKind, verdict } from "./verdict"

test("cinq actions, toutes en lecture seule", () => {
  expect(ACTIONS.map((a) => a.id)).toEqual(["check", "list", "images", "plan", "tests"])
})

test("plan réussi : code 0, avertissements comptés, libellé sans blocage", () => {
  const o = runDemo("plan", "reussi")
  expect(o.code).toBe(0)
  expect(countWarnings(o.lines)).toBe(2)
  expect(verdict("plan", o.code, o.lines)).toBe("Plan sans blocage signalé — 2 avertissement(s)")
})

test("plan bloqué : code 1, jamais « sans blocage »", () => {
  const o = runDemo("plan", "bloque")
  expect(o.code).toBe(1)
  expect(verdict("plan", o.code, o.lines)).not.toContain("sans blocage")
  expect(o.lines.some((l) => lineKind(l) === "bloquant")).toBe(true)
})

// Le journal des tests se lit toujours avec le code 0 : c'est son verdict qui change.
test("chaque script a un cas réussi (0) et un cas en échec (≠0)", () => {
  for (const a of ACTIONS.filter((x) => x.id !== "tests")) {
    expect(runDemo(a.id, "reussi").code).toBe(0)
    expect(runDemo(a.id, "bloque").code).not.toBe(0)
  }
})

test("le mode démo n'importe aucun module d'exécution", async () => {
  const src = await Bun.file(new URL("./demo.ts", import.meta.url)).text()
  const app = await Bun.file(new URL("./app.tsx", import.meta.url)).text()
  for (const code of [src, app]) {
    expect(code).not.toMatch(/child_process|Bun\.spawn|Bun\.\$|node:net|fetch\(/)
  }
})

test("plan par composant : l'en-tête et le nombre d'avertissements suivent le composant", () => {
  const odoo = runDemo("plan", "reussi", { site: "blog", composant: "odoo" })
  expect(odoo.lines[0]).toContain("1 composant(s) : odoo")
  expect(countWarnings(odoo.lines)).toBe(1)
  const tous = runDemo("plan", "reussi", { site: "boutique", composant: "tous" })
  expect(tous.lines[0]).toContain("wordpress:boutique")
})

test("journal des tests : le verdict suit la dernière ligne", () => {
  const ok = runDemo("tests", "reussi")
  expect(verdict("tests", ok.code, ok.lines)).toBe("Dernier test de restauration : SUCCÈS")
  const ko = runDemo("tests", "bloque")
  expect(verdict("tests", ko.code, ko.lines)).toBe("Dernier test de restauration : ÉCHEC")
  expect(verdict("tests", 1, [])).toBe("Aucun test de restauration enregistré")
})
