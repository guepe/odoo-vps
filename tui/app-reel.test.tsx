import { afterAll, afterEach, beforeAll, expect, test } from "bun:test"
import { chmod, mkdir, mkdtemp, rm, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { testRender } from "@opentui/solid"
import { App } from "./app"
import type { Profile } from "./actions"

// Faux scripts : aucun vrai script du dépôt, ni Docker, ni S3.
let dir = ""
const profile: Profile = { nom: "test", racine: "/srv/test", racinePlan: "/srv/test-reprise", site: "blog", ensemble: "latest" }

async function faux(nom: string, corps: string) {
  const f = join(dir, nom)
  await writeFile(f, "#!/usr/bin/env bash\n" + corps)
  await chmod(f, 0o755)
}

beforeAll(async () => {
  dir = await mkdtemp(join(tmpdir(), "tui-app-"))
  await faux("check-platform.sh", `echo "[check-platform] wp-blog : configuration valide, images immuables"
echo "[check-platform] validation statique terminée"`)
  await faux("platform-fetch.sh", `echo "ID  Time  Host"; echo "args: $*" >&2; exit 1`)
  await faux("platform-restore.sh", `echo "[platform-restore] attention : Docker injoignable" >&2
echo "[platform-restore] PRÊT : aucun point bloquant, 1 avertissement(s)" >&2
echo "args: $*" >&2`)
})
afterAll(() => rm(dir, { recursive: true, force: true }))

const ouverts: { dispose: () => Promise<void> }[] = []
afterEach(async () => {
  while (ouverts.length) await ouverts.pop()!.dispose()
})

async function ecran(p: Profile | undefined = profile) {
  const t = await testRender(() => <App profile={p} scriptsDir={dir} />, { width: 120, height: 32 })
  ouverts.push(t)
  await t.renderOnce()
  return t
}
async function touche(t: Awaited<ReturnType<typeof ecran>>, k: "down" | "enter") {
  if (k === "down") t.mockInput.pressArrow("down")
  else t.mockInput.pressEnter()
  await Bun.sleep(30)
  await t.renderOnce()
}
async function attendre(t: Awaited<ReturnType<typeof ecran>>, texte: string) {
  for (let i = 0; i < 60; i++) {
    await Bun.sleep(50)
    await t.renderOnce()
    if (t.captureCharFrame().includes(texte)) return t.captureCharFrame()
  }
  throw new Error("introuvable : " + texte + "\n" + t.captureCharFrame())
}

test("bandeau RÉEL avec profil, racine et site", async () => {
  const f = (await ecran()).captureCharFrame()
  expect(f).toContain("MODE RÉEL")
  expect(f).toContain("/srv/test")
  expect(f).not.toContain("MODE DÉMO")
  expect(f).toContain("verify ajoute une ligne au journal de reprise")
})

test("vérifier : lance le script, code 0, site confirmé", async () => {
  const t = await ecran()
  await touche(t, "enter")
  const f = await attendre(t, "Code de retour : 0")
  expect(f).toContain("commande exécutée : scripts/check-platform.sh /srv/test")
  expect(f).toContain("Validation statique réussie")
  expect(f).toContain("Site blog : configuration valide (statique")
})

test("lister : échec affiché avec son code", async () => {
  const t = await ecran()
  await touche(t, "down")
  await touche(t, "enter")
  const f = await attendre(t, "Code de retour : 1")
  expect(f).toContain("scripts/platform-fetch.sh /srv/test list")
  expect(f).toContain("Liste en échec")
})

test("plan : racine de plan, arguments exacts, avertissement visible", async () => {
  const t = await ecran()
  for (let i = 0; i < 3; i++) await touche(t, "down")
  await touche(t, "enter")
  const f = await attendre(t, "Code de retour : 0")
  expect(f).toContain("Plan sans blocage signalé")
  expect(f).toContain("attention : Docker injoignable")
  expect(f).toContain("args: /srv/test-reprise plan latest --only wordpress:blog")
})

// Racine réelle de test : deux sites et un journal des tests.
async function racineTest() {
  const racine = await mkdtemp("/tmp/tui-r-")
  for (const s of ["blog", "shop"]) {
    await mkdir(join(racine, "wordpress", s), { recursive: true })
    await writeFile(join(racine, "wordpress", s, "site.env"), "X=1\n")
  }
  await mkdir(join(racine, "backups"), { recursive: true })
  await writeFile(
    join(racine, "backups", "restore-runs.log"),
    "2026-12-01T14:40:42Z\tensemble=A\tcomposant=start:couchdb\tresultat=SUCCÈS\n2026-12-01T15:12:15Z\tensemble=A\tcomposant=verify:couchdb\tresultat=SUCCÈS\n",
  )
  await writeFile(
    join(racine, "backups", "restore-tests.log"),
    "2026-11-28T03:30:00Z\tensemble=A\tresultat=SUCCÈS\tduree=210s\n2026-11-29T03:30:00Z\tensemble=B\tresultat=ÉCHEC\tduree=60s\n",
  )
  return racine
}

test("sites détectés : `s` change de site et le plan suit", async () => {
  const racine = await racineTest()
  const t = await ecran({ ...profile, racine, racinePlan: racine })
  await attendre(t, "Site : blog (s)")
  t.mockInput.pressKey("s")
  await Bun.sleep(30)
  await attendre(t, "Site : shop (s)")
  for (let i = 0; i < 3; i++) await touche(t, "down")
  await touche(t, "enter")
  const f = await attendre(t, "Code de retour : 0")
  expect(f).toContain("args: " + racine + " plan latest --only wordpress:shop")
  await rm(racine, { recursive: true, force: true })
})

test("`o` change de composant : --only suit, « tous » retire --only", async () => {
  const t = await ecran()
  for (let i = 0; i < 3; i++) await touche(t, "down")
  t.mockInput.pressKey("o") // wordpress -> tous
  await Bun.sleep(30)
  await touche(t, "enter")
  let f = await attendre(t, "Code de retour : 0")
  expect(f).toContain("args: /srv/test-reprise plan latest")
  expect(f).not.toContain("--only")
  t.mockInput.pressKey("o") // tous -> socle
  await Bun.sleep(30)
  await touche(t, "enter")
  f = await attendre(t, "--only socle")
})

test("images : lance list-images", async () => {
  const t = await ecran()
  await touche(t, "down")
  await touche(t, "down")
  await touche(t, "enter")
  const f = await attendre(t, "Code de retour : 1")
  expect(f).toContain("scripts/platform-fetch.sh /srv/test list-images")
})

test("journal des tests : lecture du fichier, verdict sur la dernière ligne, aucun script lancé", async () => {
  const racine = await racineTest()
  const t = await ecran({ ...profile, racine, racinePlan: racine })
  for (let i = 0; i < 5; i++) await touche(t, "down")
  await touche(t, "enter")
  const f = await attendre(t, "Code de retour : 0")
  expect(f).toContain("lecture de " + racine + "/backups/restore-tests.log")
  expect(f).toContain("resultat=ÉCHEC")
  expect(f).toContain("Dernier test de restauration : ÉCHEC")
  await rm(racine, { recursive: true, force: true })
})

test("verify : racine de la plateforme, --only selon le composant, jamais de socle", async () => {
  const t = await ecran()
  for (let i = 0; i < 4; i++) await touche(t, "down")
  await touche(t, "enter")
  let f = await attendre(t, "Code de retour : 0")
  expect(f).toContain("args: /srv/test verify latest --only wordpress:blog")
  t.mockInput.pressKey("o") // wordpress -> tous
  await Bun.sleep(30)
  await touche(t, "enter")
  f = await attendre(t, "--only odoo,couchdb,wordpress:blog")
  expect(f).not.toContain("--only socle")
})

test("journal de reprise : lecture du fichier, verdict sur la dernière ligne, aucun script lancé", async () => {
  const racine = await racineTest()
  const t = await ecran({ ...profile, racine, racinePlan: racine })
  for (let i = 0; i < 6; i++) await touche(t, "down")
  await touche(t, "enter")
  const f = await attendre(t, "Code de retour : 0")
  expect(f).toContain("lecture de " + racine + "/backups/restore-runs.log")
  expect(f).toContain("composant=verify:couchdb")
  expect(f).toContain("Dernière opération de reprise : SUCCÈS (verify:couchdb)")
  await rm(racine, { recursive: true, force: true })
})
