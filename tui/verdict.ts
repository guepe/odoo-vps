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

export type Niveau = "ok" | "attention" | "ko" | "interrompu" | "vide"

// Niveau d'un résultat, pour la pastille et le grand verdict. Un journal lu avec
// succès (code 0) n'est un succès que si sa dernière opération en est un.
export function niveau(action: ActionId, code: number | null, lines: string[]): Niveau {
  if (code === null) return "interrompu"
  if (action === "tests" || action === "reprise") {
    if (code !== 0) return "vide"
    return (lines[lines.length - 1] ?? "").includes("resultat=SUCCÈS") ? "ok" : "ko"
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
    const comp = /composant=(\S+)/.exec(dernier)?.[1]
    return `Dernière opération de reprise : ${dernier.includes("resultat=SUCCÈS") ? "SUCCÈS" : "ÉCHEC"}${comp ? ` (${comp})` : ""}`
  }
  if (action === "tests") {
    if (code !== 0) return "Aucun test de restauration enregistré"
    const dernier = lines[lines.length - 1] ?? ""
    return dernier.includes("resultat=SUCCÈS") ? "Dernier test de restauration : SUCCÈS" : "Dernier test de restauration : ÉCHEC"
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
