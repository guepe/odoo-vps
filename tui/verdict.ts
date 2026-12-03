import type { ActionId } from "./actions"
import { t } from "./i18n"

export type LineKind = "bloquant" | "attention" | "normal"

// Motifs de la sortie des scripts, encore en français.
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
// Les marqueurs lus dans les lignes (resultat=SUCCÈS, composant=) viennent de
// la sortie des scripts, encore en français.
export function verdict(action: ActionId, code: number | null, lines: string[]): string {
  if (code === null) return t("verdict.nonExecute")
  const w = countWarnings(lines)
  const avert = w > 0 ? t("verdict.avertissements", { n: w }) : ""
  if (action === "plan") return t(code === 0 ? "verdict.plan.ok" : "verdict.plan.ko") + avert
  if (action === "check") return t(code === 0 ? "verdict.check.ok" : "verdict.check.ko")
  if (action === "verify") return t(code === 0 ? "verdict.verify.ok" : "verdict.verify.ko")
  if (action === "reprise") {
    if (code !== 0) return t("verdict.reprise.aucune")
    const dernier = lines[lines.length - 1] ?? ""
    const comp = /composant=(\S+)/.exec(dernier)?.[1]
    return t("verdict.reprise.derniere", {
      resultat: t(dernier.includes("resultat=SUCCÈS") ? "verdict.resultat.succes" : "verdict.resultat.echec"),
      composant: comp ? ` (${comp})` : "",
    })
  }
  if (action === "tests") {
    if (code !== 0) return t("verdict.tests.aucun")
    const dernier = lines[lines.length - 1] ?? ""
    return t(dernier.includes("resultat=SUCCÈS") ? "verdict.tests.succes" : "verdict.tests.echec")
  }
  return t(code === 0 ? "verdict.liste.ok" : "verdict.liste.ko")
}

// État du site choisi d'après check-platform.sh : la ligne `wp-<site>` doit
// être présente. Le script s'arrête à la première erreur, donc une ligne peut
// exister alors que la vérification globale a échoué.
export function siteStatus(lines: string[], site: string, code: number | null): string {
  // Sortie du script selon ODOO_VPS_LANG ; textes de scripts/lib/messages.{fr,en}.sh
  // (clé check.ok_images), vérifiés par verdict.test.ts.
  const presente =
    lines.includes(`[check-platform] wp-${site} : configuration valide, images immuables`) ||
    lines.includes(`[check-platform] wp-${site}: valid configuration, immutable images`)
  if (!presente) return t("site.nonConfirme", { site })
  if (code === 0) return t("site.valide", { site })
  return t("site.valideAvantEchec", { site })
}
