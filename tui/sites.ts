import { readdir, stat } from "node:fs/promises"

const RE_SITE = /^[A-Za-z0-9][A-Za-z0-9_.-]*$/

// Sites WordPress d'une racine : un dossier <racine>/wordpress/<site>/ avec un site.env.
export async function listerSites(racine: string): Promise<string[]> {
  try {
    const entrees = await readdir(`${racine}/wordpress`)
    const sites: string[] = []
    for (const nom of entrees.sort()) {
      if (!RE_SITE.test(nom)) continue
      const f = await stat(`${racine}/wordpress/${nom}/site.env`).catch(() => null)
      if (f?.isFile()) sites.push(nom)
    }
    return sites
  } catch {
    return []
  }
}
