import { afterEach, expect, test } from "bun:test"
import { testRender } from "@opentui/solid"
import { App } from "./app"
import { THEMES } from "./theme"

type Ecran = Awaited<ReturnType<typeof ecran>>

// Les touches simulées passent par un flux : on laisse la boucle les traiter
// avant de redessiner.
async function touche(t: Ecran, k: "down" | "up" | "enter" | "c" | "t" | "b") {
  if (k === "down" || k === "up") t.mockInput.pressArrow(k)
  else if (k === "enter") t.mockInput.pressEnter()
  else t.mockInput.pressKey(k)
  await Bun.sleep(30)
  await t.renderOnce()
}

const ouverts: { dispose: () => Promise<void> }[] = []
afterEach(async () => {
  while (ouverts.length) await ouverts.pop()!.dispose()
})

async function ecran() {
  const t = await testRender(() => <App scriptsDir="/nonexistent" />, { width: 110, height: 30 })
  ouverts.push(t)
  await t.renderOnce()
  return t
}

test("bandeau DÉMO visible dès le départ", async () => {
  const t = await ecran()
  expect(t.captureCharFrame()).toContain("MODE DÉMO")
})

test("parcours clavier : plan réussi, puis plan bloqué", async () => {
  const t = await ecran()
  for (let i = 0; i < 3; i++) await touche(t, "down")
  await touche(t, "enter")
  let f = t.captureCharFrame()
  expect(f).toContain("Code de retour : 0")
  expect(f).toContain("Plan sans blocage signalé")
  expect(f).toContain("attention : Docker injoignable")

  await touche(t, "c")
  await touche(t, "enter")
  f = t.captureCharFrame()
  expect(f).toContain("Code de retour : 1")
  expect(f).toContain("Plan bloqué")
  expect(f).not.toContain("Plan sans blocage signalé")
  expect(f).toContain("BLOQUANT")
})

test("vérifier et lister affichent leur code", async () => {
  const t = await ecran()
  await touche(t, "enter")
  expect(t.captureCharFrame()).toContain("Code de retour : 0")
  await touche(t, "down")
  await touche(t, "enter")
  expect(t.captureCharFrame()).toContain("3 snapshots")
})

// Position (colonne, ligne) d'un texte dans l'écran affiché.
function position(t: Ecran, texte: string): { x: number; y: number } {
  const lignes = t.captureCharFrame().split("\n")
  for (let y = 0; y < lignes.length; y++) {
    const x = lignes[y]!.indexOf(texte)
    if (x >= 0) return { x, y }
  }
  throw new Error("introuvable : " + texte)
}

test("bascule lune/soleil dans le bandeau : la touche t et le clic changent de thème", async () => {
  const t = await ecran()
  expect(t.captureCharFrame()).toContain("☾ sombre")
  await touche(t, "t")
  expect(t.captureCharFrame()).toContain("☀ clair")
  expect(t.captureCharFrame()).not.toContain("☾ sombre")
  // Un clic sur l'icône revient au thème sombre.
  const { x, y } = position(t, "☀ clair")
  await t.mockMouse.click(x + 1, y)
  await Bun.sleep(30)
  await t.renderOnce()
  expect(t.captureCharFrame()).toContain("☾ sombre")
  expect(fondHex(t)).toBe(THEMES.sombre.fond)
})

test("menu : replié il ne garde que les icônes, le journal s'élargit, `b` ou un clic le rouvre", async () => {
  const t = await ecran()
  let f = t.captureCharFrame()
  expect(f).toContain("Vérifier la configuration")
  expect(f).toContain("✓")
  const largeurOuvert = position(t, "Journal").x

  await touche(t, "b")
  f = t.captureCharFrame()
  expect(f).not.toContain("Vérifier la configuration")
  expect(f).not.toContain("Lister les sauvegardes S3")
  for (const i of ["✓", "≡", "▣", "◇", "◉", "▤", "↻"]) expect(f, i).toContain(i)
  expect(position(t, "Journal").x).toBeLessThan(largeurOuvert - 20)

  await touche(t, "b")
  expect(t.captureCharFrame()).toContain("Vérifier la configuration")
  expect(position(t, "Journal").x).toBe(largeurOuvert)

  // Le bouton ☰ du menu fait la même chose à la souris.
  const { x, y } = position(t, "☰")
  await t.mockMouse.click(x, y)
  await Bun.sleep(30)
  await t.renderOnce()
  expect(t.captureCharFrame()).not.toContain("Vérifier la configuration")
})

test("menu replié : la navigation au clavier et le lancement fonctionnent, le site reste visible", async () => {
  const t = await ecran()
  await touche(t, "b")
  for (let i = 0; i < 3; i++) await touche(t, "down")
  await touche(t, "enter")
  const f = t.captureCharFrame()
  expect(f).toContain("Plan sans blocage signalé")
  // Site et composant, cachés avec le menu, passent dans la barre du bas.
  expect(f).toContain("Site : blog")
  expect(f).toContain("Composant : wordpress")
  expect(f).not.toContain("Site : blog (s)")
  // La barre du bas reste lisible en entier, jusqu'à « quitter ».
  expect(f).toContain("q quitter")
})

// Couleur de fond (RGBA 0..1) de la première cellule du journal, en hex.
function fondHex(t: Ecran): string {
  const spans = t.captureSpans()
  const bg = spans.lines[3]!.spans.find((s) => s.text.trim().length > 0)!.bg
  const h = (v: number) => Math.round(v * 255).toString(16).padStart(2, "0")
  return "#" + h(bg.r) + h(bg.g) + h(bg.b)
}

test("thème sombre par défaut, `t` bascule vers le clair et inversement", async () => {
  const t = await ecran()
  expect(t.captureCharFrame()).toContain("Thème : sombre")
  expect(fondHex(t)).toBe(THEMES.sombre.fond)
  await touche(t, "t")
  expect(t.captureCharFrame()).toContain("Thème : clair")
  expect(fondHex(t)).toBe(THEMES.clair.fond)
  await touche(t, "t")
  expect(fondHex(t)).toBe(THEMES.sombre.fond)
})

test("démo : `s` change de site, `o` de composant, le plan les reflète", async () => {
  const t = await ecran()
  t.mockInput.pressKey("s")
  t.mockInput.pressKey("o") // wordpress -> tous
  await Bun.sleep(30)
  await t.renderOnce()
  expect(t.captureCharFrame()).toContain("Site : boutique (s)")
  expect(t.captureCharFrame()).toContain("Composant : tous (o)")
  for (let i = 0; i < 3; i++) await touche(t, "down")
  await touche(t, "enter")
  const f = t.captureCharFrame()
  expect(f).toContain("4 composant(s)")
  expect(f).toContain("wordpress:boutique")
})

test("démo : images et journal des tests", async () => {
  const t = await ecran()
  await touche(t, "down")
  await touche(t, "down")
  await touche(t, "enter")
  expect(t.captureCharFrame()).toContain("image:odoo-vps/odoo")
  for (let i = 0; i < 3; i++) await touche(t, "down")
  await touche(t, "enter")
  expect(t.captureCharFrame()).toContain("Dernier test de restauration : SUCCÈS")
})

test("démo : vérification des services, réussie puis en échec, et journal de reprise", async () => {
  const t = await ecran()
  for (let i = 0; i < 4; i++) await touche(t, "down")
  await touche(t, "enter")
  let f = t.captureCharFrame()
  expect(f).toContain("Code de retour : 0")
  expect(f).toContain("Tous les composants contrôlés répondent")
  await touche(t, "c")
  await touche(t, "enter")
  f = t.captureCharFrame()
  expect(f).toContain("Code de retour : 1")
  expect(f).toContain("Au moins un contrôle en échec")
  expect(f).toContain("ÉCHEC")
  for (let i = 0; i < 2; i++) await touche(t, "down")
  await touche(t, "enter")
  expect(t.captureCharFrame()).toContain("Dernière opération de reprise")
})
