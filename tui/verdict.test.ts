import { expect, test } from "bun:test"
import { readFileSync } from "node:fs"
import { lineKind, niveau, siteStatus, verdict } from "./verdict"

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

test("niveau : succès, avertissements, échec, interrompu, sans donnée", () => {
  expect(niveau("check", 0, [])).toBe("ok")
  expect(niveau("plan", 0, ["[platform-restore] attention : x"])).toBe("attention")
  expect(niveau("plan", 1, [])).toBe("ko")
  expect(niveau("verify", null, [])).toBe("interrompu")
  expect(niveau("tests", 1, [])).toBe("vide")
})

// Un journal lu avec succès (code 0) dont la dernière opération a échoué n'est pas un succès.
test("niveau d'un journal : suit la dernière ligne, pas le code de lecture", () => {
  expect(niveau("tests", 0, ["a · resultat=SUCCÈS"])).toBe("ok")
  expect(niveau("tests", 0, ["a · resultat=SUCCÈS", "b · resultat=ÉCHEC"])).toBe("ko")
  expect(niveau("reprise", 0, ["a · composant=verify:odoo · resultat=ÉCHEC"])).toBe("ko")
  expect(niveau("reprise", 1, [])).toBe("vide")
})

test("site confirmé aussi avec la ligne anglaise (ODOO_VPS_LANG=en)", () => {
  const en = "[check-platform] wp-blog: valid configuration, immutable images"
  expect(siteStatus([en], "blog", 0)).toContain("configuration valide (statique")
  expect(siteStatus([en], "blogue", 0)).toContain("non confirmé")
  expect(siteStatus([en + " "], "blog", 0)).toContain("non confirmé")
  expect(siteStatus([en], "blog", 1)).toContain("échec")
})

// Les lignes reconnues doivent rester celles des catalogues des scripts.
test("lignes reconnues = catalogues messages.fr.sh / messages.en.sh", () => {
  for (const [lang, attendu] of [
    ["fr", "[check-platform] wp-blog : configuration valide, images immuables"],
    ["en", "[check-platform] wp-blog: valid configuration, immutable images"],
  ]) {
    const cat = readFileSync(new URL(`../scripts/lib/messages.${lang}.sh`, import.meta.url), "utf8")
    const fmt = /check\.ok_images\) fmt='([^']*)'/.exec(cat)?.[1] ?? ""
    expect(`[check-platform] ${fmt.replace("%s", "wp-blog")}`).toBe(attendu)
    expect(siteStatus([attendu], "blog", 0)).toContain("configuration valide (statique")
  }
})
