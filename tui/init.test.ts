import { beforeEach, expect, test } from "bun:test"
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync, existsSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { initProfil } from "./init"

let dir: string
let racine: string
let fichier: string

// Racine préparée : .env + un site WordPress.
function preparer(sites: string[]) {
  mkdirSync(racine, { recursive: true })
  writeFileSync(join(racine, ".env"), "X=1\n")
  for (const s of sites) {
    mkdirSync(join(racine, "wordpress", s), { recursive: true })
    writeFileSync(join(racine, "wordpress", s, "site.env"), "Y=1\n")
  }
}
const lire = () => JSON.parse(readFileSync(fichier, "utf8"))

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "tui-init-"))
  racine = join(dir, "docker")
  fichier = join(dir, "tui", "profiles.json")
})

test("crée le fichier et le dossier, racine et site donnés", async () => {
  const msg = await initProfil(["--profile", "prod", "--racine", racine, "--site", "shop"], fichier, [])
  expect(lire()).toEqual({ prod: { racine, site: "shop" } })
  expect(msg).toContain("créé")
  expect(readFileSync(fichier, "utf8").endsWith("\n")).toBe(true)
})

test("devine la racine (un seul candidat avec .env) et le site (un seul site.env)", async () => {
  preparer(["shop"])
  await initProfil(["--profile", "prod"], fichier, [join(dir, "absent"), racine])
  expect(lire()).toEqual({ prod: { racine, site: "shop" } })
})

test("plusieurs sites ou aucun : refus qui liste les sites", async () => {
  preparer(["blog", "shop"])
  await expect(initProfil(["--profile", "p", "--racine", racine], fichier, [])).rejects.toThrow(/blog, shop.*--site/s)
  expect(existsSync(fichier)).toBe(false)
  const vide = join(dir, "vide")
  mkdirSync(vide)
  await expect(initProfil(["--profile", "p", "--racine", vide], fichier, [])).rejects.toThrow(/aucun site/)
})

test("racine non devinable : deux candidats ou aucun, demande --racine", async () => {
  preparer(["a"])
  const autre = join(dir, "autre")
  mkdirSync(autre)
  writeFileSync(join(autre, ".env"), "")
  await expect(initProfil(["--profile", "p"], fichier, [racine, autre])).rejects.toThrow(/--racine/)
  await expect(initProfil(["--profile", "p"], fichier, [join(dir, "nope")])).rejects.toThrow(/--racine/)
})

test("ajoute un profil sans toucher aux autres", async () => {
  mkdirSync(join(dir, "tui"))
  writeFileSync(fichier, JSON.stringify({ staging: { racine: "/srv/x", site: "blog" } }))
  await initProfil(["--profile", "prod", "--racine", racine, "--site", "shop", "--racine-plan", "/srv/plan"], fichier, [])
  expect(lire()).toEqual({
    staging: { racine: "/srv/x", site: "blog" },
    prod: { racine, racinePlan: "/srv/plan", site: "shop" },
  })
})

test("idempotent : même profil = rien à faire, profil différent refusé sauf --force", async () => {
  const a = ["--profile", "prod", "--racine", racine, "--site", "shop"]
  await initProfil(a, fichier, [])
  const avant = readFileSync(fichier, "utf8")
  expect(await initProfil(a, fichier, [])).toContain("déjà à jour")
  expect(readFileSync(fichier, "utf8")).toBe(avant)
  await expect(initProfil(["--profile", "prod", "--racine", racine, "--site", "autre"], fichier, [])).rejects.toThrow(/--force/)
  expect(readFileSync(fichier, "utf8")).toBe(avant)
  expect(await initProfil(["--profile", "prod", "--racine", racine, "--site", "autre", "--force"], fichier, [])).toContain("mis à jour")
  expect(lire().prod.site).toBe("autre")
})

test("refus : valeurs invalides, fichier illisible, option inconnue, nom manquant", async () => {
  await expect(initProfil(["--profile", "p", "--racine", "relatif", "--site", "a"], fichier, [])).rejects.toThrow(/absolu/)
  await expect(initProfil(["--profile", "p", "--racine", racine, "--site", "a b"], fichier, [])).rejects.toThrow(/site/)
  await expect(initProfil(["--racine", racine, "--site", "a"], fichier, [])).rejects.toThrow(/--profile/)
  await expect(initProfil(["--profile", "p", "--zut"], fichier, [])).rejects.toThrow(/option inconnue/)
  mkdirSync(join(dir, "tui"))
  writeFileSync(fichier, "pas du json")
  await expect(initProfil(["--profile", "p", "--racine", racine, "--site", "a"], fichier, [])).rejects.toThrow(/illisible/)
  expect(readFileSync(fichier, "utf8")).toBe("pas du json")
})

test("--profiles désigne un autre fichier", async () => {
  const autre = join(dir, "x", "p.json")
  await initProfil(["--profile", "p", "--racine", racine, "--site", "a", "--profiles", autre], fichier, [])
  expect(existsSync(fichier)).toBe(false)
  expect(JSON.parse(readFileSync(autre, "utf8")).p.site).toBe("a")
})
