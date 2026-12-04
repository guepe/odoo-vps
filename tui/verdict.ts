import type { ActionId } from "./actions"

export type LineKind = "bloquant" | "attention" | "normal"

export function lineKind(line: string): LineKind {
  if (/\bBLOQUANT :|\bNON PRÊT\b|ERREUR :|ÉCHEC :|Fatal:/.test(line)) return "bloquant"
  if (/\battention :/.test(line)) return "attention"
  return "normal"
}

export function countWarnings(lines: string[]): number {
  return lines.filter((l) => lineKind(l) === "attention").length
}

// Journaux à tabulations, lus sur les lignes BRUTES (tabulations intactes ; « · » n'est
// qu'un affichage) :
// lecture par position fixe, jamais par sous-chaîne. Tout autre format, y
// compris l'ancien (resultat=SUCCÈS), n'est pas un succès.
const SEP = "\t"
const DUREE = /^duree=\d+s$/
const ENSEMBLE = /^set=\d+T\d+Z$/

// Dernier test de restauration : exactement 6 parties (TS, set=, source=, result=,
// duree=Ns, détail) : un identifiant forgé avec des tabulations décale les champs.
function testReussi(ligne: string): boolean {
  const p = ligne.split(SEP)
  return p.length === 6 && ENSEMBLE.test(p[1]!) && p[2]!.startsWith("source=") && p[3] === "result=ok" && DUREE.test(p[4]!)
}

// Dernière opération de reprise : TS, set=, component=, result=, [duree=Ns].
function reprise(ligne: string): { ok: boolean; comp?: string } | null {
  const p = ligne.split(SEP)
  if (p.length !== 4 && p.length !== 5) return null
  if (!ENSEMBLE.test(p[1]!) || !/^component=[A-Za-z0-9:_.-]+$/.test(p[2]!)) return null
  if (p[3] !== "result=ok" && p[3] !== "result=failed") return null
  if (p.length === 5 && !DUREE.test(p[4]!)) return null
  return { ok: p[3] === "result=ok", comp: p[2]!.slice("component=".length) }
}

// Lignes à donner à niveau()/verdict() : la ligne brute si elle existe, sinon le texte.
export function brutes(lignes: { text: string; raw?: string }[]): string[] {
  return lignes.map((l) => l.raw ?? l.text)
}

export type Niveau = "ok" | "attention" | "ko" | "interrompu" | "vide"

// Niveau d'un résultat, pour la pastille et le grand verdict. Un journal lu avec
// succès (code 0) n'est un succès que si sa dernière opération en est un.
export function niveau(action: ActionId, code: number | null, lines: string[]): Niveau {
  if (code === null) return "interrompu"
  if (action === "tests" || action === "reprise") {
    if (code !== 0) return "vide"
    const dernier = lines[lines.length - 1] ?? ""
    const reussi = action === "tests" ? testReussi(dernier) : reprise(dernier)?.ok === true
    return reussi ? "ok" : "ko"
  }
  if (code !== 0) return "ko"
  return countWarnings(lines) > 0 ? "attention" : "ok"
}

// Libellé de verdict : pour le plan, « Plan sans blocage signalé » seulement
// si le code vaut 0 (ce n'est pas une garantie de reprise).
export function verdict(action: ActionId, code: number | null, lines: string[]): string {
  if (code === null) return "Non exécuté ou interrompu"
  const w = countWarnings(lines)
  const avert = w > 0 ? ` — ${w} avertissement(s)` : ""
  if (action === "plan") return (code === 0 ? "Plan sans blocage signalé" : "Plan bloqué") + avert
  if (action === "check") return code === 0 ? "Validation statique réussie" : "Validation en échec"
  if (action === "verify") return code === 0 ? "Tous les composants contrôlés répondent" : "Au moins un contrôle en échec"
  if (action === "reprise") {
    if (code !== 0) return "Aucune opération de reprise enregistrée"
    const dernier = lines[lines.length - 1] ?? ""
    const r = reprise(dernier)
    return `Dernière opération de reprise : ${r?.ok ? "SUCCÈS" : "ÉCHEC"}${r?.comp ? ` (${r.comp})` : ""}`
  }
  if (action === "tests") {
    if (code !== 0) return "Aucun test de restauration enregistré"
    const dernier = lines[lines.length - 1] ?? ""
    return testReussi(dernier) ? "Dernier test de restauration : SUCCÈS" : "Dernier test de restauration : ÉCHEC"
  }
  return code === 0 ? "Liste affichée" : "Liste en échec"
}

// État du site choisi d'après check-platform.sh : la ligne `wp-<site>` doit
// être présente. Le script s'arrête à la première erreur, donc une ligne peut
// exister alors que la vérification globale a échoué.
export function siteStatus(lines: string[], site: string, code: number | null): string {
  const ligne = `[check-platform] wp-${site} : configuration valide, images immuables`
  const presente = lines.includes(ligne)
  if (!presente) return `${site} : non confirmé par le script`
  if (code === 0) return `${site} : configuration valide (statique, rien n'est démarré)`
  return `${site} : validé avant l'échec, mais la vérification globale a échoué`
}
