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

// L'écran s'ouvre sur la synthèse ; sauf demande contraire, on se place sur la
// première action (Vérifier la configuration), comme avant la synthèse.
async function ecran(synthese = false) {
  const t = await testRender(() => <App scriptsDir="/nonexistent" />, { width: 130, height: 30 })
  ouverts.push(t)
  await t.renderOnce()
  if (!synthese) await touche(t, "down")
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
  for (const i of ["◈", "✓", "≡", "▣", "◇", "◉", "▤", "↻"]) expect(f, i).toContain(i)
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

// Couleur d'avant-plan (hex) du premier span contenant ce texte.
function avantPlan(t: Ecran, texte: string): string {
  for (const l of t.captureSpans().lines) {
    const sp = l.spans.find((s) => s.text.includes(texte))
    if (sp) {
      const h = (v: number) => Math.round(v * 255).toString(16).padStart(2, "0")
      return "#" + h(sp.fg.r) + h(sp.fg.g) + h(sp.fg.b)
    }
  }
  throw new Error("introuvable : " + texte)
}

test("menu : actions regroupées sous des titres, visibles seulement quand il est ouvert", async () => {
  const t = await ecran()
  let f = t.captureCharFrame()
  for (const g of ["Configuration", "Sauvegardes S3", "Reprise", "Journaux"]) expect(f, g).toContain(g)
  await touche(t, "b")
  f = t.captureCharFrame()
  for (const g of ["Configuration", "Sauvegardes S3", "Journaux"]) expect(f, g).not.toContain(g)
})

test("grand verdict : SUCCÈS, SUCCÈS AVEC AVERTISSEMENTS, ÉCHEC", async () => {
  const t = await ecran()
  await touche(t, "enter") // vérifier la configuration : réussi
  let f = t.captureCharFrame()
  expect(f).toContain("✔ SUCCÈS")
  expect(f).not.toContain("AVEC AVERTISSEMENTS")
  for (let i = 0; i < 3; i++) await touche(t, "down")
  await touche(t, "enter") // plan réussi, avec avertissements
  expect(t.captureCharFrame()).toContain("✔ SUCCÈS AVEC AVERTISSEMENTS")
  await touche(t, "c")
  await touche(t, "enter") // plan bloqué
  f = t.captureCharFrame()
  expect(f).toContain("✘ ÉCHEC")
  expect(f).not.toContain("SUCCÈS AVEC")
})

test("grand verdict d'un journal : ÉCHEC si la dernière opération a échoué, malgré le code 0", async () => {
  const t = await ecran()
  await touche(t, "c") // cas bloqué
  for (let i = 0; i < 5; i++) await touche(t, "down") // journal des tests
  await touche(t, "enter")
  const f = t.captureCharFrame()
  expect(f).toContain("Code de retour : 0")
  expect(f).toContain("✘ ÉCHEC")
})

test("pastille de dernier état : couleur du résultat, à côté de l'action lancée", async () => {
  const t = await ecran()
  expect(t.captureCharFrame()).not.toContain("●")
  await touche(t, "enter") // vérifier la configuration : réussi
  expect(avantPlan(t, "●")).toBe(THEMES.sombre.ok)
  await touche(t, "down")
  await touche(t, "c")
  await touche(t, "enter") // lister : échec
  await touche(t, "up")
  // La première action garde sa pastille verte, la seconde est rouge (ligne non sélectionnée).
  const lignes = t.captureSpans().lines
  const couleurs = lignes.flatMap((l) => l.spans.filter((s) => s.text.includes("●")).map((s) => s.fg))
  expect(couleurs.length).toBe(2)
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

const compte = (f: string, mot: string) => f.split(mot).length - 1

test("synthèse : écran d'ouverture, rien n'est lancé, verdict incomplet", async () => {
  const t = await ecran(true)
  const f = t.captureCharFrame()
  expect(f).toContain("Synthèse")
  expect(compte(f, "pas lancé")).toBe(7)
  expect(f).toContain("○ INCOMPLET")
  expect(f).toContain("5 non lancée(s)")
  expect(f).toContain("Entrée : tout actualiser")
  expect(f).not.toContain("✔")
})

test("synthèse : Entrée lance les cinq contrôles, les journaux restent non lus", async () => {
  const t = await ecran(true)
  await touche(t, "enter")
  const f = t.captureCharFrame()
  // Démo réussie : le plan porte un avertissement, tout le reste est ok.
  expect(compte(f, "pas lancé")).toBe(2)
  expect(f).toContain("avertissements")
  expect(f).toContain("✔ BON, AVEC AVERTISSEMENTS")
  expect(f).not.toContain("INCOMPLET")
  expect(f).toMatch(/\d\d:\d\d:\d\d/)
})

test("synthèse : un contrôle en échec donne « À CORRIGER », jamais un vert", async () => {
  const t = await ecran(true)
  await touche(t, "c")
  await touche(t, "enter")
  const f = t.captureCharFrame()
  expect(f).toContain("✘ À CORRIGER")
  expect(f).toContain("échec")
  expect(f).not.toContain("✔")
})

test("synthèse : une seule action lancée ne donne pas un vert complet", async () => {
  const t = await ecran()
  await touche(t, "enter") // vérifier la configuration : ok
  await touche(t, "up") // retour à la synthèse
  const f = t.captureCharFrame()
  expect(f).toContain("○ INCOMPLET")
  expect(f).toContain("4 non lancée(s)")
})

test("synthèse : choisir une action affiche le journal conservé de sa dernière exécution", async () => {
  const t = await ecran(true)
  await touche(t, "enter")
  await touche(t, "down") // check
  await touche(t, "down") // list
  const f = t.captureCharFrame()
  expect(f).toContain("Lister les sauvegardes S3 (Cas réussi, simulé)")
  expect(f).toContain("3 snapshots")
})
