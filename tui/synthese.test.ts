import { expect, test } from "bun:test"
import { ACTIONS, ACTUALISABLES, assertLectureSeule, type Profile } from "./actions"
import { syntheseGlobale, MOT_NIVEAU, heure } from "./synthese"

const tous = (n: "ok" | "attention" | "ko" | "interrompu" | "vide") =>
  Object.fromEntries(ACTUALISABLES.map((id) => [id, n]))

test("synthèse : tout vert seulement si les cinq actions sont ok", () => {
  expect(syntheseGlobale(tous("ok")).niveau).toBe("ok")
})

test("synthèse : une action jamais lancée empêche tout verdict vert", () => {
  const d = { ...tous("ok") } as Record<string, "ok">
  delete d.plan
  const s = syntheseGlobale(d)
  expect(s.niveau).toBe("incomplet")
  expect(s.manquantes).toBe(1)
  expect(syntheseGlobale({}).niveau).toBe("incomplet")
})

test("synthèse : le pire niveau gagne (ko, puis incomplet, puis attention)", () => {
  const base = tous("ok") as Record<string, string>
  expect(syntheseGlobale({ ...base, verify: "ko", plan: "attention" } as never).niveau).toBe("ko")
  expect(syntheseGlobale({ ...base, verify: "ko" } as never).ko).toBe(1)
  expect(syntheseGlobale({ ...base, plan: "attention" } as never).niveau).toBe("attention")
  expect(syntheseGlobale({ ...base, plan: "attention", list: "interrompu" } as never).niveau).toBe("incomplet")
  expect(syntheseGlobale({ ...base, list: "vide" } as never).niveau).toBe("incomplet")
})

test("synthèse : les journaux ne comptent pas dans le verdict global", () => {
  expect(syntheseGlobale({ ...tous("ok"), tests: "ko", reprise: "ko" } as never).niveau).toBe("ok")
})

test("« tout actualiser » : cinq actions, aucune interdite, aucune écriture", () => {
  expect(ACTUALISABLES).toEqual(["check", "list", "images", "plan", "verify"])
  const p: Profile = { nom: "t", racine: "/r", racinePlan: "/r", site: "blog", ensemble: "latest" }
  for (const id of ACTUALISABLES) {
    const a = ACTIONS.find((x) => x.id === id)!
    expect(a.type).toBe("script")
    expect(() => assertLectureSeule(a.argv(p, { site: "blog", composant: "tous" }))).not.toThrow()
  }
  expect(ACTUALISABLES).not.toContain("tests")
  expect(ACTUALISABLES).not.toContain("reprise")
})

test("libellés de niveau et heure", () => {
  expect(MOT_NIVEAU.ko).toBe("échec")
  expect(heure(new Date(2026, 11, 2, 9, 5, 7).getTime())).toBe("09:05:07")
})
