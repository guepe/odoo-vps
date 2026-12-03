import { afterAll, beforeAll, expect, test } from "bun:test"
import { chmod, mkdtemp, readFile, rm, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { lancer } from "./runner"

let dir = ""

async function faux(nom: string, corps: string) {
  const f = join(dir, nom)
  await writeFile(f, "#!/usr/bin/env bash\n" + corps)
  await chmod(f, 0o755)
}

beforeAll(async () => {
  dir = await mkdtemp(join(tmpdir(), "tui-runner-"))
  await faux("echo-args.sh", 'for a in "$@"; do echo "arg=[$a]"; done; echo "diag" >&2; exit 3')
  await faux("lent.sh", "sleep 30")
  await faux("lang.sh", 'echo "lang=[${ODOO_VPS_LANG-unset}]"')
  await faux("flux.sh", 'echo un; echo deux >&2; echo trois')
})
afterAll(() => rm(dir, { recursive: true, force: true }))

test("capte stdout, stderr et le code de sortie", async () => {
  const r = await lancer("echo-args.sh", ["a", "b"], { scriptsDir: dir })
  expect(r.code).toBe(3)
  expect(r.lignes.filter((l) => l.stream === "out").map((l) => l.text)).toEqual(["arg=[a]", "arg=[b]"])
  expect(r.lignes.filter((l) => l.stream === "err").map((l) => l.text)).toEqual(["diag"])
})

test("aucun shell : les métacaractères restent des arguments littéraux", async () => {
  const piege = join(dir, "pwned")
  const r = await lancer("echo-args.sh", [`x; touch ${piege}`, "$(touch " + piege + ")", "`id`"], { scriptsDir: dir })
  expect(r.lignes.filter((l) => l.stream === "out")).toHaveLength(3)
  await expect(readFile(piege)).rejects.toThrow()
})

test("refuse les arguments d'écriture sans lancer le script", async () => {
  for (const interdit of ["apply", "load-image", "--confirm", "--confirm=20261129T020000Z", "--pull-images"]) {
    const r = await lancer("echo-args.sh", ["/x", interdit], { scriptsDir: dir })
    expect(r.code).toBeNull()
    expect(r.raison).toContain("interdit")
    expect(r.lignes).toEqual([])
  }
})

test("script introuvable : code null et raison", async () => {
  const r = await lancer("absent.sh", ["/x"], { scriptsDir: dir })
  expect(r.code).toBeNull()
  expect(r.raison).toBeTruthy()
})

test("délai dépassé : le script est tué", async () => {
  const t0 = Date.now()
  const r = await lancer("lent.sh", [], { scriptsDir: dir, timeoutMs: 300 })
  expect(r.code).toBeNull()
  expect(r.raison).toContain("délai")
  expect(Date.now() - t0).toBeLessThan(5000)
})

test("interruption par signal d'abandon", async () => {
  const c = new AbortController()
  setTimeout(() => c.abort(), 200)
  const r = await lancer("lent.sh", [], { scriptsDir: dir, signal: c.signal })
  expect(r.code).toBeNull()
  expect(r.raison).toBe("interrompu")
})

test("onLigne reçoit les lignes au fil de l'eau", async () => {
  const vues: string[] = []
  const r = await lancer("flux.sh", [], { scriptsDir: dir, onLigne: (l) => vues.push(l.text) })
  expect(r.code).toBe(0)
  expect(vues.sort()).toEqual(["deux", "trois", "un"])
})

test("le script lancé hérite de ODOO_VPS_LANG", async () => {
  const avant = process.env.ODOO_VPS_LANG
  process.env.ODOO_VPS_LANG = "en"
  try {
    const r = await lancer("lang.sh", [], { scriptsDir: dir })
    expect(r.lignes.map((l) => l.text)).toEqual(["lang=[en]"])
  } finally {
    if (avant === undefined) delete process.env.ODOO_VPS_LANG
    else process.env.ODOO_VPS_LANG = avant
  }
})
