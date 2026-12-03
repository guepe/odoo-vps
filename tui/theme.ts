import { t } from "./i18n"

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
    bordure: "#5b6472",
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
    bordure: "#7d8691",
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

// Nom affiché du thème ; les identifiants internes restent sombre / clair.
export function nomTheme(n: ThemeName): string {
  return t(n === "sombre" ? "theme.sombre" : "theme.clair")
}

// Luminance relative et rapport de contraste WCAG entre deux couleurs « #rrggbb ».
function luminance(hex: string): number {
  const c = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255)
  const lin = c.map((v) => (v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4))
  return 0.2126 * lin[0]! + 0.7152 * lin[1]! + 0.0722 * lin[2]!
}

export function contraste(a: string, b: string): number {
  const [l1, l2] = [luminance(a), luminance(b)].sort((x, y) => y - x)
  return (l1! + 0.05) / (l2! + 0.05)
}

// Icône de la bascule : le thème actuel (lune pour le sombre, soleil pour le clair).
export function icone(n: ThemeName): string {
  return n === "sombre" ? "☾" : "☀"
}
