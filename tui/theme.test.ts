import { expect, test } from "bun:test"
import { THEMES, contraste, icone, autreTheme, type ThemeName } from "./theme"

const NOMS = Object.keys(THEMES) as ThemeName[]

test("contraste : noir sur blanc 21, identique 1", () => {
  expect(contraste("#000000", "#ffffff")).toBeCloseTo(21, 0)
  expect(contraste("#777777", "#777777")).toBeCloseTo(1, 5)
})

// Texte lisible : au moins 4,5 contre le fond (WCAG AA) dans les deux thèmes.
for (const nom of NOMS) {
  test(`thème ${nom} : tout texte du journal a un contraste d'au moins 4,5 sur le fond`, () => {
    const t = THEMES[nom]
    for (const c of ["texte", "discret", "accent", "ok", "bloquant", "attention"] as const) {
      expect(contraste(t[c], t.fond), `${nom}.${c}`).toBeGreaterThanOrEqual(4.5)
    }
  })

  test(`thème ${nom} : sélection, bandeaux et bascule lisibles (4,5), bordure visible (3)`, () => {
    const t = THEMES[nom]
    expect(contraste(t.selectionTexte, t.selectionFond), "sélection").toBeGreaterThanOrEqual(4.5)
    expect(contraste(t.bandeauTexte, t.bandeauFond), "bandeau démo").toBeGreaterThanOrEqual(4.5)
    expect(contraste(t.reelTexte, t.reelFond), "bandeau réel").toBeGreaterThanOrEqual(4.5)
    expect(contraste(t.bordure, t.fond), "bordure").toBeGreaterThanOrEqual(3)
  })
}

test("icône de bascule : lune en sombre, soleil en clair, et l'autre thème en retour", () => {
  expect(icone("sombre")).toBe("☾")
  expect(icone("clair")).toBe("☀")
  expect(autreTheme("sombre")).toBe("clair")
  expect(autreTheme("clair")).toBe("sombre")
})
