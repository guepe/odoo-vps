import { expect, test } from "bun:test"
import { lineKind, niveau, siteStatus, verdict } from "./verdict"

const TEST_OK = "2026-11-28T03:30:00Z\tset=20261113T020000Z\tsource=/x/A\tresult=ok\tduree=210s\t"
const TEST_KO = "2026-11-29T03:30:00Z\tset=20261114T020000Z\tsource=/x/B\tresult=failed\tduree=60s\t"
const RUN_OK = "2026-11-29T14:40:36Z\tset=20261113T020000Z\tcomponent=verify:odoo\tresult=ok"
const RUN_APPLY = "2026-11-29T14:40:11Z\tset=20261113T020000Z\tcomponent=odoo\tresult=ok\tduree=27s"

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
  expect(niveau("tests", 0, [TEST_OK])).toBe("ok")
  expect(niveau("tests", 0, [TEST_OK, TEST_KO])).toBe("ko")
  expect(niveau("reprise", 0, ["T\tset=20261113T020000Z\tcomponent=verify:odoo\tresult=failed"])).toBe("ko")
  expect(niveau("reprise", 1, [])).toBe("vide")
})

// Seules les positions fixes comptent : un détail libre ne peut jamais produire un succès.
test("journal des tests : lecture par position, détail trompeur, anciens formats", () => {
  const faux = [
    "T\tset=20261113T020000Z\tsource=/x\tresult=failed\tduree=1s\tdétail\tresult=ok\tduree=2s",
    "T\tset=20261113T020000Z\tsource=/x\tresult=failed\tduree=1s\tresult=ok",
    "T\tset=20261113T020000Z\tsource=/x\tresult=failed\tduree=1s\tresult=ok\t",
    "T\tset=20261113T020000Z\tsource=/x\tresult=ok\tdurée=1s",
    "T\tset=20261113T020000Z\tsource=/x\tresult=ok\tduree=xs\t",
    "T\tset=20261113T020000Z\tresult=ok\tduree=1s\t",
    "T\tset=20261113T020000Z\tsource=/x\tresult=okay\tduree=1s\t",
    "T\tensemble=A\tsource=/x\tresult=ok\tduree=1s\t",
    "T\tset=20261113T020000Z\tsource=/x\tresultat=SUCCÈS\tduree=1s\t",
    "T\tensemble=A\tsource=/x\tresultat=SUCCÈS\tduree=1s\t",
  ]
  for (const l of faux) {
    expect(niveau("tests", 0, [l])).toBe("ko")
    expect(verdict("tests", 0, [l])).toBe("Dernier test de restauration : ÉCHEC")
  }
  expect(niveau("tests", 0, [TEST_OK])).toBe("ok")
  expect(niveau("tests", 0, ["T\tset=20261113T020000Z\tsource=/x\tresult=ok\tduree=1s"])).toBe("ko")
  expect(niveau("tests", 0, ["T\tset=20261113T020000Z\tsource=/x\tresult=ok\tduree=1s\tdétail\tresult=failed"])).toBe("ko")
  expect(niveau("tests", 0, ["T\tset=20261113T020000Z\tsource=/x\tresult=ok\tduree=1s\tdétail result=failed"])).toBe("ok")
  expect(niveau("tests", 0, ["T\tset=20261113T020000Z\tsource=/x/a\tb\tresult=ok\tduree=1s\t"])).toBe("ko")
})

test("journal de reprise : 4 ou 5 parties exactes, composant lu sur component=", () => {
  expect(niveau("reprise", 0, [RUN_OK])).toBe("ok")
  expect(niveau("reprise", 0, [RUN_APPLY])).toBe("ok")
  expect(verdict("reprise", 0, [RUN_OK])).toBe("Dernière opération de reprise : SUCCÈS (verify:odoo)")
  expect(verdict("reprise", 0, ["T\tset=20261113T020000Z\tcomponent=verify:odoo\tresult=failed"])).toBe(
    "Dernière opération de reprise : ÉCHEC (verify:odoo)",
  )
  const faux = [
    "T\tset=20261113T020000Z\tcomponent=odoo\tresult=ok\tduree=27s\tresult=ok",
    "T\tset=20261113T020000Z\tcomponent=odoo\tresult=ok\tduree=27",
    "T\tset=20261113T020000Z\tcomponent=odoo\tresult=ok\tx=27s",
    "T\tset=20261113T020000Z\tcomponent=odoo\tresult=failed\tduree=27s\tresult=ok",
    "T\tset=20261113T020000Z\tcomponent=odoo",
    "T\tset=20261113T020000Z\tresult=ok\tcomponent=odoo",
    "T\tset=20261113T020000Z\tcomposant=odoo\tresult=ok",
    "T\tset=20261113T020000Z\tcomponent=odoo\tresult=ok-ish",
    "T\tensemble=A\tcomponent=odoo\tresult=ok",
    "T\tensemble=A\tcomposant=verify:odoo\tresultat=SUCCÈS",
    "T\tset=20261113T020000Z\tcomposant=verify:odoo\tresultat=SUCCÈS",
    "",
  ]
  for (const l of faux) {
    expect(niveau("reprise", 0, [l])).toBe("ko")
    expect(verdict("reprise", 0, [l])).toContain("ÉCHEC")
  }
  expect(verdict("reprise", 0, ["T\tensemble=A\tcomposant=verify:odoo\tresultat=SUCCÈS"])).toBe("Dernière opération de reprise : ÉCHEC")
})

test("reprise : seule la dernière ligne compte, component= non vide, duree= sans effet sur un échec", () => {
  const apply = "T\tset=20261113T020000Z\tcomponent=odoo\tresult=ok\tduree=3s"
  const applyKo = "T\tset=20261113T020000Z\tcomponent=odoo\tresult=failed\tduree=3s"
  const verifyOk = "T\tset=20261113T020000Z\tcomponent=verify:odoo\tresult=ok"
  const verifyKo = "T\tset=20261113T020000Z\tcomponent=verify:odoo\tresult=failed"
  expect(niveau("reprise", 0, [apply, verifyKo])).toBe("ko")
  expect(niveau("reprise", 0, [applyKo, verifyOk])).toBe("ok")
  expect(verdict("reprise", 0, [applyKo])).toBe("Dernière opération de reprise : ÉCHEC (odoo)")
  expect(niveau("reprise", 0, ["T\tset=20261113T020000Z\tcomponent=\tresult=ok"])).toBe("ko")
  expect(verdict("reprise", 0, ["T\tset=20261113T020000Z\tcomponent=\tresult=failed"])).toBe("Dernière opération de reprise : ÉCHEC")
  for (const id of ["set=", "set=?", "set=a b"]) {
    expect(niveau("reprise", 0, [`T\t${id}\tcomponent=odoo\tresult=ok`])).toBe("ko")
    expect(niveau("tests", 0, [`T\t${id}\tsource=/x\tresult=ok\tduree=1s\t`])).toBe("ko")
  }
  expect(niveau("tests", 0, ["T\tset=20261113T020000Z\tsource=/x\tresult=ok\tduree=1s\ta\tb"])).toBe("ko")
})

test("reprise : component= limité à [A-Za-z0-9:_.-]", () => {
  const ligne = (c: string) => `T\tset=20261113T020000Z\tcomponent=${c}\tresult=ok`
  expect(niveau("reprise", 0, [ligne("wordpress:blog_2.x-y")])).toBe("ok")
  for (const c of ["a b", "a·b", "a\x1b[31m", "a\rb", "é", "a/b"]) expect(niveau("reprise", 0, [ligne(c)])).toBe("ko")
})
