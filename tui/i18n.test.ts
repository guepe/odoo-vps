import { afterEach, expect, test } from "bun:test"
import { readdirSync, readFileSync } from "node:fs"
import { getLang, langDepuis, setLang, t } from "./i18n"
import { MESSAGES } from "./messages"

afterEach(() => setLang("fr"))

test("langDepuis : fr par défaut, en seulement si demandé", () => {
  expect(langDepuis({})).toBe("fr")
  expect(langDepuis({ ODOO_VPS_LANG: "fr" })).toBe("fr")
  expect(langDepuis({ ODOO_VPS_LANG: "en" })).toBe("en")
  expect(langDepuis({ ODOO_VPS_LANG: "EN" })).toBe("en")
  expect(langDepuis({ ODOO_VPS_LANG: "de" })).toBe("fr")
  expect(langDepuis({ ODOO_VPS_LANG: "" })).toBe("fr")
  expect(langDepuis({ ODOO_VPS_LANG: undefined })).toBe("fr")
})

test("setLang / getLang : fr au départ", () => {
  expect(getLang()).toBe("fr")
  setLang("en")
  expect(getLang()).toBe("en")
})

test("t : texte, variables, clé inconnue, variable manquante", () => {
  expect(t("menu.synthese")).toBe("Synthèse")
  expect(t("journal.duree", { s: "1.5" })).toBe("Durée : 1.5 s")
  expect(() => t("cle.inexistante")).toThrow()
  expect(() => t("journal.duree")).toThrow()
})

const placeholders = (s: string) => [...s.matchAll(/\{(\w+)\}/g)].map((m) => m[1]!).sort()

test("fr et en : mêmes clés, mêmes placeholders", () => {
  expect(Object.keys(MESSAGES.en).sort()).toEqual(Object.keys(MESSAGES.fr).sort())
  for (const k of Object.keys(MESSAGES.fr)) {
    expect(placeholders((MESSAGES.en as Record<string, string>)[k]!)).toEqual(placeholders((MESSAGES.fr as Record<string, string>)[k]!))
  }
})

test("tout t(\"…\") des sources existe dans MESSAGES", () => {
  const sources = readdirSync(import.meta.dir).filter((f) => /\.tsx?$/.test(f) && !/\.test\./.test(f) && f !== "messages.ts")
  let trouvees = 0
  for (const f of sources) {
    const code = readFileSync(`${import.meta.dir}/${f}`, "utf8")
    for (const m of code.matchAll(/\bt\(\s*["'`]([A-Za-z0-9_.]+)["'`]\s*[,)]/g)) {
      trouvees++
      expect(Object.keys(MESSAGES.fr), `${f} : ${m[1]}`).toContain(m[1]!)
    }
  }
  expect(trouvees).toBeGreaterThan(20)
})

// Clés construites dans app.tsx ("mot." + niveau) : le scan ci-dessus ne les voit pas.
test("clés dynamiques : un mot par niveau et par niveau global", () => {
  for (const n of ["ok", "attention", "ko", "interrompu", "vide"]) expect(t("mot." + n)).not.toBe("")
  for (const n of ["ok", "attention", "ko", "incomplet"]) expect(t("mot.global." + n)).not.toBe("")
})

test("clés dynamiques : une étiquette par composant", () => {
  for (const c of ["tous", "socle", "couchdb", "odoo", "wordpress"]) expect(t("composant." + c)).not.toBe("")
})
