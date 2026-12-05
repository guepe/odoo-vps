import { readFile } from "node:fs/promises"
import { assertLectureSeule } from "./actions"

export interface Ligne {
  text: string
  // Ligne d'origine, tabulations intactes (journaux lus) : sert au verdict ; `text` à l'affichage.
  raw?: string
  stream: "out" | "err"
}

export interface Resultat {
  // null : script jamais lancé, interrompu ou délai dépassé.
  code: number | null
  lignes: Ligne[]
  duree: number
  raison?: string
}

export interface OptionsRun {
  scriptsDir: string
  timeoutMs?: number
  signal?: AbortSignal
  onLigne?: (l: Ligne) => void
}

async function lire(flux: ReadableStream<Uint8Array>, stream: Ligne["stream"], push: (l: Ligne) => void) {
  const dec = new TextDecoder()
  let reste = ""
  for await (const morceau of flux) {
    reste += dec.decode(morceau, { stream: true })
    const parts = reste.split(/\r?\n/)
    reste = parts.pop() ?? ""
    for (const text of parts) if (text !== "") push({ text, stream })
  }
  reste += dec.decode()
  if (reste !== "") push({ text: reste, stream })
}

// Lance un script du dépôt par chemin absolu, tableau d'arguments, sans shell,
// sans entrée standard. Les deux flux sont lus en parallèle, ligne à ligne.
export async function lancer(script: string, argv: string[], o: OptionsRun): Promise<Resultat> {
  const debut = Date.now()
  const lignes: Ligne[] = []
  const push = (l: Ligne) => {
    lignes.push(l)
    o.onLigne?.(l)
  }
  const fin = (code: number | null, raison?: string): Resultat => ({ code, lignes, duree: Date.now() - debut, raison })

  try {
    assertLectureSeule(argv)
  } catch (e) {
    return fin(null, e instanceof Error ? e.message : String(e))
  }

  let enfant: ReturnType<typeof Bun.spawn>
  try {
    // detached : le script devient chef de son groupe de processus, ce qui
    // permet d'arrêter aussi ses enfants (docker, restic…) en cas d'abandon.
    enfant = Bun.spawn([`${o.scriptsDir}/${script}`, ...argv], {
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
      detached: true,
    })
  } catch (e) {
    return fin(null, `lancement impossible : ${e instanceof Error ? e.message : String(e)}`)
  }

  let raison: string | undefined
  const signaler = (sig: NodeJS.Signals) => {
    try {
      process.kill(-enfant.pid, sig)
    } catch {
      enfant.kill(sig)
    }
  }
  const tuer = (r: string) => {
    raison ??= r
    signaler("SIGTERM")
    setTimeout(() => signaler("SIGKILL"), 2000).unref?.()
  }
  const minuteur = o.timeoutMs ? setTimeout(() => tuer(`délai dépassé (${o.timeoutMs} ms)`), o.timeoutMs) : undefined
  const surAbandon = () => tuer("interrompu")
  o.signal?.addEventListener("abort", surAbandon)
  if (o.signal?.aborted) surAbandon()

  try {
    const flux = Promise.all([
      lire(enfant.stdout as ReadableStream<Uint8Array>, "out", push),
      lire(enfant.stderr as ReadableStream<Uint8Array>, "err", push),
    ])
    const code = await enfant.exited
    // Un petit-enfant resté vivant peut garder les tubes ouverts : on laisse
    // une courte grâce pour vider les flux, puis on rend la main.
    await Promise.race([flux, new Promise((r) => setTimeout(r, 1000))])
    return fin(raison ? null : code, raison)
  } finally {
    if (minuteur) clearTimeout(minuteur)
    o.signal?.removeEventListener("abort", surAbandon)
  }
}

// Lecture seule d'un fichier texte : les `max` dernières lignes, tabulations
// remplacées par « · ». Code 0 si le fichier contient quelque chose, 1 sinon.
// Affichage seulement : tabulations en « · », caractères de contrôle retirés (séquences
// d'échappement d'un journal altéré). Le verdict lit `raw`, jamais ce texte.
export function affichable(ligne: string): string {
  return ligne.replaceAll("\t", " · ").replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, "")
}

export async function lireFichier(chemin: string, max = 50): Promise<Resultat> {
  const debut = Date.now()
  try {
    const texte = await readFile(chemin, "utf8")
    // Un CR final est ignoré (comme le monitor) ; un CR interne reste et invalide la ligne.
    const toutes = texte.split("\n").map((l) => l.replace(/\r$/, "")).filter((l) => l !== "")
    const lignes: Ligne[] = toutes.slice(-max).map((l) => ({ text: affichable(l), raw: l, stream: "out" as const }))
    if (lignes.length === 0) return { code: 1, lignes: [{ text: `${chemin} : vide`, stream: "err" }], duree: Date.now() - debut }
    return { code: 0, lignes, duree: Date.now() - debut }
  } catch (e) {
    const raison = e instanceof Error ? e.message : String(e)
    return { code: 1, lignes: [{ text: `lecture impossible : ${raison}`, stream: "err" }], duree: Date.now() - debut }
  }
}
