import { expect, test } from "bun:test"
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { lireFichier } from "./runner"
import { brutes, niveau } from "./verdict"

// Corpus partagé avec tests/test_platform.py (monitor) : mêmes lignes, mêmes verdicts.
const corpus = (await readFile(join(import.meta.dir, "../tests/fixtures/journal-corpus.tsv"), "utf8"))
  .split("\n")
  .filter((l) => l !== "" && !l.startsWith("#"))
  .map((l) => l.split("\t") as [string, string, string])

for (const [journal, brut, verdict] of corpus) {
  if (journal === "status") continue // lu par le monitor seulement
  test(`corpus ${journal} : ${brut.slice(0, 90)} => ${verdict}`, async () => {
    const contenu = brut.replaceAll("@TS@", "2026-11-29T03:30:00Z").replaceAll("\\x1b", "\x1b").replaceAll("\\t", "\t").replaceAll("\\r", "\r").replaceAll("\\n", "\n")
    const dir = await mkdtemp(join(tmpdir(), "corpus-"))
    const f = join(dir, "journal.log")
    await writeFile(f, contenu)
    const r = await lireFichier(f, 50)
    await rm(dir, { recursive: true, force: true })
    const n = niveau(journal === "tests" ? "tests" : "reprise", r.code, brutes(r.lignes))
    expect(n === "ok" ? "ok" : "ko").toBe(verdict)
  })
}
