import { expect, test } from "bun:test"
import { lineKind, siteStatus, verdict } from "./verdict"

const L = "[check-platform] wp-blog : configuration valide, images immuables"

test("site confirmé seulement avec la ligne exacte et le code 0", () => {
  expect(siteStatus([L], "blog", 0)).toContain("configuration valide (statique")
  expect(siteStatus([L], "blogue", 0)).toContain("non confirmé")
  expect(siteStatus([], "blog", 0)).toContain("non confirmé")
})

test("ligne présente mais échec global : jamais présenté comme un succès", () => {
  const s = siteStatus([L], "blog", 1)
  expect(s).toContain("échec")
  expect(s).not.toContain("configuration valide")
})

test("une ligne copiée avec un suffixe n'est pas une confirmation", () => {
  expect(siteStatus([L + " : configuration valide, images immuables"], "blog", 0)).toContain("non confirmé")
})

test("code null (interrompu) : pas de verdict de réussite", () => {
  expect(verdict("plan", null, [])).toBe("Non exécuté ou interrompu")
})

test("une ligne « ÉCHEC : » de verify est un blocage", () => {
  expect(lineKind("[platform-restore] ÉCHEC : Odoo /web/login : HTTP 500 (attendu : 200)")).toBe("bloquant")
  expect(lineKind("[platform-restore] Odoo /web/login : HTTP 200")).toBe("normal")
})
