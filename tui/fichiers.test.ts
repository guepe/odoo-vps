import { afterAll, beforeAll, expect, test } from "bun:test"
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { lireFichier } from "./runner"
import { listerSites } from "./sites"

let racine = ""

beforeAll(async () => {
  racine = await mkdtemp(join(tmpdir(), "tui-fichiers-"))
  for (const s of ["shop", "blog"]) {
    await mkdir(join(racine, "wordpress", s), { recursive: true })
    await writeFile(join(racine, "wordpress", s, "site.env"), "X=1\n")
  }
  await mkdir(join(racine, "wordpress", "sans-env"), { recursive: true })
  await mkdir(join(racine, "wordpress", "-option"), { recursive: true })
  await writeFile(join(racine, "wordpress", "-option", "site.env"), "X=1\n")
  await writeFile(join(racine, "wordpress", "fichier"), "pas un dossier")
})
afterAll(() => rm(racine, { recursive: true, force: true }))

test("sites : triés, seulement ceux avec un site.env, noms sains", async () => {
  expect(await listerSites(racine)).toEqual(["blog", "shop"])
})

test("sites : racine sans dossier wordpress", async () => {
  expect(await listerSites(join(racine, "absent"))).toEqual([])
})

test("lireFichier : dernières lignes, tabulations remplacées, code 0", async () => {
  const f = join(racine, "journal.log")
  await writeFile(f, Array.from({ length: 5 }, (_, i) => `ligne${i}\tresult=ok`).join("\n") + "\n")
  const r = await lireFichier(f, 2)
  expect(r.code).toBe(0)
  expect(r.lignes.map((l) => l.text)).toEqual(["ligne3 · result=ok", "ligne4 · result=ok"])
  // La ligne d'origine, tabulations intactes, sert au verdict ; « · » reste pour l'affichage.
  expect(r.lignes.map((l) => l.raw)).toEqual(["ligne3\tresult=ok", "ligne4\tresult=ok"])
})

test("lireFichier : absent ou vide = code 1 avec explication", async () => {
  const absent = await lireFichier(join(racine, "nope.log"))
  expect(absent.code).toBe(1)
  expect(absent.lignes[0]!.text).toContain("lecture impossible")
  const vide = join(racine, "vide.log")
  await writeFile(vide, "")
  expect((await lireFichier(vide)).code).toBe(1)
})

test("lireFichier : caractères de contrôle retirés de text seulement, jamais de raw ; CR final ignoré", async () => {
  const f = join(racine, "controle.log")
  await writeFile(f, "a\x1b[31m\tb\x07c\x7f\u0085d\r\n\r")
  const r = await lireFichier(f, 50)
  expect(r.lignes.map((l) => l.text)).toEqual(["a[31m · bcd"])
  expect(r.lignes.map((l) => l.raw)).toEqual(["a\x1b[31m\tb\x07c\x7f\u0085d"])
  const cr = join(racine, "cr.log")
  await writeFile(cr, "x\r\ny\r")
  expect((await lireFichier(cr, 50)).lignes.map((l) => l.raw)).toEqual(["x", "y"])
  await writeFile(cr, "x\r\r\n")
  expect((await lireFichier(cr, 50)).lignes.map((l) => l.raw)).toEqual(["x\r"])
})
