import { ACTUALISABLES, type ActionId } from "./actions"
import { t } from "./i18n"
import type { Niveau } from "./verdict"

export type NiveauGlobal = "ok" | "attention" | "ko" | "incomplet"

export interface Synthese {
  niveau: NiveauGlobal
  ko: number
  attention: number
  // Actions jamais lancées, interrompues ou sans donnée : le verdict n'est pas complet.
  manquantes: number
}

// Libellé court du niveau d'une action, pour la ligne de la synthèse.
export const MOT_NIVEAU: Record<Niveau, string> = {
  get ok() {
    return t("niveau.ok")
  },
  get attention() {
    return t("niveau.attention")
  },
  get ko() {
    return t("niveau.ko")
  },
  get interrompu() {
    return t("niveau.interrompu")
  },
  get vide() {
    return t("niveau.vide")
  },
}

// Verdict global des actions que « tout actualiser » lance. Le pire gagne :
// échec, puis incomplet (jamais de vert si une action manque), puis
// avertissements. Les journaux (tests, reprise) n'y comptent pas.
export function syntheseGlobale(dernier: Partial<Record<ActionId, Niveau>>): Synthese {
  let ko = 0
  let attention = 0
  let manquantes = 0
  for (const id of ACTUALISABLES) {
    const n = dernier[id]
    if (n === "ko") ko++
    else if (n === "attention") attention++
    else if (n !== "ok") manquantes++
  }
  const niveau: NiveauGlobal = ko > 0 ? "ko" : manquantes > 0 ? "incomplet" : attention > 0 ? "attention" : "ok"
  return { niveau, ko, attention, manquantes }
}

export function heure(ms: number): string {
  const d = new Date(ms)
  const p = (n: number) => String(n).padStart(2, "0")
  return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`
}
