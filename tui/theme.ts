// Palettes de l'écran : sombre (par défaut) et clair.
export type ThemeName = "sombre" | "clair"

export interface Theme {
  fond: string
  bordure: string
  texte: string
  discret: string
  accent: string
  selectionFond: string
  selectionTexte: string
  bandeauFond: string
  bandeauTexte: string
  reelFond: string
  reelTexte: string
  ok: string
  bloquant: string
  attention: string
}

export const THEMES: Record<ThemeName, Theme> = {
  sombre: {
    fond: "#14161a",
    bordure: "#3a3f4b",
    texte: "#d7dae0",
    discret: "#7d8590",
    accent: "#7fd1ff",
    selectionFond: "#264f78",
    selectionTexte: "#ffffff",
    bandeauFond: "#5c4300",
    bandeauTexte: "#ffe08a",
    reelFond: "#7a1f2b",
    reelTexte: "#ffd9dd",
    ok: "#7bd88f",
    bloquant: "#ff7b72",
    attention: "#e3b341",
  },
  clair: {
    fond: "#f6f8fa",
    bordure: "#8c959f",
    texte: "#1f2328",
    discret: "#57606a",
    accent: "#0550ae",
    selectionFond: "#0969da",
    selectionTexte: "#ffffff",
    bandeauFond: "#b8860b",
    bandeauTexte: "#000000",
    reelFond: "#b4232c",
    reelTexte: "#ffffff",
    ok: "#1a7f37",
    bloquant: "#cf222e",
    attention: "#9a6700",
  },
}

export function autreTheme(n: ThemeName): ThemeName {
  return n === "sombre" ? "clair" : "sombre"
}
