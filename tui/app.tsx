import { createSignal, For, onMount, Show } from "solid-js"
import { useKeyboard, useRenderer } from "@opentui/solid"
import { t } from "./i18n"
import { THEMES, autreTheme, icone, nomTheme, type ThemeName } from "./theme"
import { ACTIONS, ACTUALISABLES, COMPOSANTS, commandeTexte, type Action, type Profile, type Selection } from "./actions"
import { SCENARIOS, SITES_DEMO, runDemo, type Scenario } from "./demo"
import { lancer, lireFichier, type Ligne } from "./runner"
import { listerSites } from "./sites"
import { MOT_NIVEAU, heure, syntheseGlobale, type NiveauGlobal } from "./synthese"
import { countWarnings, lineKind, niveau, siteStatus, verdict, type LineKind, type Niveau } from "./verdict"

interface Run {
  action: Action
  mode: "demo" | "reel"
  scenario?: Scenario
  // Site choisi au moment du lancement (pour l'état du site après vérification).
  site: string
  commande: string
  lignes: Ligne[]
  // undefined : en cours ; null : non exécuté ou interrompu.
  code: number | null | undefined
  raison?: string
  duree?: number
}

export interface Props {
  profile?: Profile
  scriptsDir: string
  timeoutMs?: number
}

export function App(props: Props) {
  const renderer = useRenderer()
  const reel = () => props.profile !== undefined
  // Position dans le menu : 0 = la synthèse (écran d'ouverture), puis les actions.
  const [pos, setPos] = createSignal(0)
  const selected = () => pos() - 1
  const [scenario, setScenario] = createSignal<Scenario>("reussi")
  const [themeName, setThemeName] = createSignal<ThemeName>("sombre")
  // Menu replié : seules les icônes restent, le journal prend la place.
  const [replie, setReplie] = createSignal(false)
  // Dernier niveau de résultat de chaque action (pastille du menu).
  const [dernier, setDernier] = createSignal<Partial<Record<Action["id"], Niveau>>>({})
  // Heure du dernier résultat de chaque action, et dernier journal conservé par action.
  const [quand, setQuand] = createSignal<Partial<Record<Action["id"], number>>>({})
  const [runs, setRuns] = createSignal<Partial<Record<Action["id"], Run>>>({})
  const [occupe, setOccupe] = createSignal(false)
  const run = (): Run | null => (selected() >= 0 ? runs()[ACTIONS[selected()]!.id] ?? null : null)
  const majRun = (id: Action["id"], f: (r: Run | undefined) => Run | undefined) =>
    setRuns((m) => ({ ...m, [id]: f(m[id]) }))
  const [sites, setSites] = createSignal<string[]>(reel() ? [props.profile!.site] : SITES_DEMO)
  const [siteIdx, setSiteIdx] = createSignal(0)
  const [compIdx, setCompIdx] = createSignal(COMPOSANTS.indexOf("wordpress"))
  const sel = (): Selection => ({ site: sites()[siteIdx()] ?? "", composant: COMPOSANTS[compIdx()]! })
  let abandon: AbortController | undefined

  onMount(async () => {
    if (!reel()) return
    const trouves = await listerSites(props.profile!.racine)
    if (trouves.length === 0) return
    setSites(trouves)
    setSiteIdx(Math.max(0, trouves.indexOf(props.profile!.site)))
  })

  const th = () => THEMES[themeName()]
  const couleur = (k: LineKind) => (k === "bloquant" ? th().bloquant : k === "attention" ? th().attention : th().texte)
  const couleurNiveau = (n: Niveau | undefined) =>
    n === "ok" ? th().ok : n === "attention" ? th().attention : n === "ko" ? th().bloquant : th().discret
  const noter = (action: Action, code: number | null, lignes: Ligne[]) =>
    {
      setDernier((d) => ({ ...d, [action.id]: niveau(action.id, code, lignes.map((l) => l.text)) }))
      setQuand((q) => ({ ...q, [action.id]: Date.now() }))
    }
  const MOTS = (n: Niveau) => t("mot." + n)
  const MOTS_GLOBAL = (n: NiveauGlobal) => t("mot.global." + n)
  const niveauGlobalCouleur = (n: NiveauGlobal) =>
    n === "ok" ? th().ok : n === "attention" ? th().attention : n === "ko" ? th().bloquant : th().discret
  const synthese = () => syntheseGlobale(dernier())
  const detailSynthese = () => {
    const s = synthese()
    const parts = [
      s.ko > 0 ? t("synthese.detail.ko", { n: s.ko }) : "",
      s.attention > 0 ? t("synthese.detail.attention", { n: s.attention }) : "",
      s.manquantes > 0 ? t("synthese.detail.manquantes", { n: s.manquantes }) : "",
    ].filter(Boolean)
    return parts.length > 0 ? parts.join(" · ") : t("synthese.detail.ok", { n: ACTUALISABLES.length })
  }

  // Dans un script réel, une ligne d'erreur d'une action non-plan n'a pas de
  // marqueur : après un échec, le diagnostic sur stderr est marqué comme blocage.
  function genre(r: Run, l: Ligne): LineKind {
    const k = lineKind(l.text)
    if (k === "normal" && r.mode === "reel" && l.stream === "err" && r.action.id !== "plan" && r.action.id !== "verify" && typeof r.code === "number" && r.code !== 0)
      return "bloquant"
    return k
  }

  async function lancerAction(action: Action, ctrl: AbortController) {
    if (!reel()) {
      const o = runDemo(action.id, scenario(), sel())
      const lignes = o.lines.map((text) => ({ text, stream: "err" as const }))
      majRun(action.id, () => ({
        action, mode: "demo", scenario: scenario(), site: sel().site, commande: commandeTexte(action), lignes, code: o.code,
      }))
      noter(action, o.code, lignes)
      return
    }
    const p = props.profile!
    const base: Run = { action, mode: "reel", site: sel().site, commande: commandeTexte(action, p, sel()), lignes: [], code: undefined }
    majRun(action.id, () => base)
    if (action.type === "fichier") {
      const res = await lireFichier(action.fichier!(p))
      majRun(action.id, () => ({ ...base, lignes: res.lignes, code: res.code, duree: res.duree }))
      noter(action, res.code, res.lignes)
      return
    }
    const res = await lancer(action.script, action.argv(p, sel()), {
      scriptsDir: props.scriptsDir,
      timeoutMs: props.timeoutMs ?? 120_000,
      signal: ctrl.signal,
      onLigne: (l) => majRun(action.id, (r) => (r && r.code === undefined ? { ...r, lignes: [...r.lignes, l] } : r)),
    })
    majRun(action.id, () => ({ ...base, lignes: res.lignes, code: res.code, raison: res.raison, duree: res.duree }))
    noter(action, res.code, res.lignes)
  }

  // Une seule exécution à la fois ; `x` interrompt l'action en cours et, pour
  // « tout actualiser », les suivantes.
  async function exclusif(actions: Action[]) {
    if (occupe()) return
    const ctrl = new AbortController()
    abandon = ctrl
    setOccupe(true)
    try {
      for (const a of actions) {
        if (ctrl.signal.aborted) break
        await lancerAction(a, ctrl)
      }
    } finally {
      setOccupe(false)
    }
  }

  const lancerSelection = () =>
    pos() === 0
      ? exclusif(ACTUALISABLES.map((id) => ACTIONS.find((a) => a.id === id)!))
      : exclusif([ACTIONS[selected()]!])

  useKeyboard((key) => {
    if (key.name === "up" || key.name === "k") setPos((i) => (i + ACTIONS.length) % (ACTIONS.length + 1))
    else if (key.name === "down" || key.name === "j") setPos((i) => (i + 1) % (ACTIONS.length + 1))
    else if (key.name === "c" && !reel()) setScenario((s) => (s === "reussi" ? "bloque" : "reussi"))
    else if (key.name === "s") setSiteIdx((i) => (i + 1) % Math.max(1, sites().length))
    else if (key.name === "o") setCompIdx((i) => (i + 1) % COMPOSANTS.length)
    else if (key.name === "t") setThemeName(autreTheme)
    else if (key.name === "b") setReplie((r) => !r)
    else if (key.name === "x") abandon?.abort()
    else if (key.name === "return" || key.name === "enter") void lancerSelection()
    else if (key.name === "q" || (key.ctrl && key.name === "c")) {
      abandon?.abort()
      renderer.destroy()
    }
  })

  const bandeau = () =>
    reel()
      ? t("bandeau.reel", { profil: props.profile!.nom, racine: props.profile!.racine })
      : t("bandeau.demo")

  return (
    <box flexDirection="column" width="100%" height="100%" backgroundColor={th().fond}>
      <box flexDirection="row" backgroundColor={reel() ? th().reelFond : th().bandeauFond} paddingLeft={1} height={1}>
        <box flexGrow={1} height={1}>
          <text fg={reel() ? th().reelTexte : th().bandeauTexte}>{bandeau()}</text>
        </box>
        {/* Bascule lune/soleil : un clic ou la touche t, comme dans Komodo. */}
        <box width={12} height={1} onMouseDown={() => setThemeName(autreTheme)}>
          <text fg={reel() ? th().reelTexte : th().bandeauTexte}>{" " + icone(themeName()) + " " + nomTheme(themeName()) + " "}</text>
        </box>
      </box>
      <box flexDirection="row" flexGrow={1}>
        <box border borderColor={th().bordure} backgroundColor={th().fond} title={replie() ? "" : t("menu.actions")} width={replie() ? 7 : 44} flexDirection="column" padding={1}>
          {/* Bouton ☰ : un clic ou la touche b replie et déplie le menu. */}
          <box height={1} onMouseDown={() => setReplie((r) => !r)}>
            <text fg={th().accent}>{replie() ? "☰" : t("menu.bouton")}</text>
          </box>
          <box flexDirection="row" height={1} backgroundColor={pos() === 0 ? th().selectionFond : undefined}>
            <text fg={pos() === 0 ? th().selectionTexte : th().accent} bg={pos() === 0 ? th().selectionFond : undefined}>
              {replie() ? " ◈ " : (pos() === 0 ? "> " : "  ") + "◈ " + t("menu.synthese")}
            </text>
          </box>
          <For each={ACTIONS}>
            {(a, i) => (
              <>
                <Show when={i() === 0 || ACTIONS[i() - 1]!.groupeId !== a.groupeId}>
                  <text> </text>
                </Show>
                <Show when={!replie() && (i() === 0 || ACTIONS[i() - 1]!.groupeId !== a.groupeId)}>
                  <text fg={th().discret}>{a.groupe}</text>
                </Show>
                <box flexDirection="row" height={1} backgroundColor={selected() === i() ? th().selectionFond : undefined}>
                  <text
                    fg={selected() === i() ? th().selectionTexte : replie() ? couleurNiveau(dernier()[a.id]) : th().texte}
                    bg={selected() === i() ? th().selectionFond : undefined}
                  >
                    {replie() ? " " + a.icone + " " : (selected() === i() ? "> " : "  ") + a.icone + " " + a.label}
                  </text>
                  <box flexGrow={1} />
                  <Show when={!replie()}>
                    <text fg={dernier()[a.id] ? couleurNiveau(dernier()[a.id]) : th().discret}>{dernier()[a.id] ? "●" : " "}</text>
                  </Show>
                </box>
              </>
            )}
          </For>
          <Show when={!replie()}>
            <text> </text>
            <text fg={th().texte}>{t("app.site", { site: sel().site || t("app.siteAucun") })}</text>
            <text fg={th().texte}>{t("app.composant", { composant: t("composant." + sel().composant) })}</text>
            <text fg={th().discret}>{t("app.aideSiteComposant")}</text>
            <text> </text>
            <Show when={!reel()}>
              <text fg={th().discret}>{t("app.cas", { cas: SCENARIOS[scenario()] })}</text>
            </Show>
            <text fg={th().discret}>{t("app.theme", { theme: nomTheme(themeName()) })}</text>
          </Show>
        </box>
        <Show when={pos() === 0}>
          <box border borderColor={th().bordure} backgroundColor={th().fond} title={t("synthese.titre")} flexGrow={1} flexDirection="column" padding={1}>
            <text flexShrink={0} fg={th().accent}>{reel() ? t("synthese.profil", { nom: props.profile!.nom }) : t("synthese.demo")}</text>
            <text flexShrink={0} fg={th().discret}>{t("synthese.sousTitre")}</text>
            <text flexShrink={0}> </text>
            <For each={ACTIONS}>
              {(a) => {
                const r = () => runs()[a.id]
                const n = () => dernier()[a.id]
                const encours = () => r() !== undefined && r()!.code === undefined
                const mot = () => (encours() ? t("synthese.enCours") : n() ? MOT_NIVEAU[n()!] : t("synthese.nonLance"))
                return (
                  <box flexDirection="row" height={1} flexShrink={0}>
                    <text fg={encours() ? th().attention : couleurNiveau(n())}>{n() || encours() ? "● " : "◌ "}</text>
                    <text fg={th().texte}>{(a.groupeId === "journaux" ? t("synthese.journal", { label: a.label }) : a.label).padEnd(46)}</text>
                    <text fg={encours() ? th().attention : couleurNiveau(n())}>{mot().padEnd(16)}</text>
                    <text fg={th().discret}>{quand()[a.id] !== undefined ? heure(quand()[a.id]!) : ""}</text>
                  </box>
                )
              }}
            </For>
            <box flexGrow={1} minHeight={0} />
            <box flexShrink={0} height={3} justifyContent="center" alignItems="center" backgroundColor={niveauGlobalCouleur(synthese().niveau)}>
              <text fg={th().fond}>{MOTS_GLOBAL(synthese().niveau) + "  ·  " + detailSynthese()}</text>
            </box>
            <text flexShrink={0}> </text>
            <text flexShrink={0} fg={th().discret}>{t("synthese.note")}</text>
            <text flexShrink={0} fg={occupe() ? th().attention : th().texte}>
              {occupe() ? t("synthese.occupe") : t("synthese.entree")}
            </text>
          </box>
        </Show>
        <Show when={pos() > 0}>
        <box border borderColor={th().bordure} backgroundColor={th().fond} title={t("journal.titre")} flexGrow={1} flexDirection="column" padding={1}>
          <Show when={run()} fallback={<text flexShrink={0} fg={th().discret}>{t("journal.choisir")}</text>}>
            {(r) => (
              <>
                <text flexShrink={0} fg={th().accent}>
                  {t(r().mode === "demo" ? "journal.titreDemo" : "journal.titreReel", { label: r().action.label, cas: r().mode === "demo" ? SCENARIOS[r().scenario!] : "" })}
                </text>
                <text flexShrink={0} fg={th().discret}>
                  {t(r().mode === "demo" ? "journal.commandeDemo" : "journal.commandeReel", { commande: r().commande })}
                </text>
                <text flexShrink={0}> </text>
                <scrollbox flexGrow={1} minHeight={0}>
                  <For each={r().lignes}>{(l) => <text flexShrink={0} fg={couleur(genre(r(), l))}>{l.text}</text>}</For>
                </scrollbox>
                <Show when={r().code !== undefined}>
                  {/* Grand verdict : couleur et mot, fondés sur le niveau du résultat. */}
                  <box
                    flexShrink={0}
                    height={3}
                    marginTop={1}
                    justifyContent="center"
                    alignItems="center"
                    backgroundColor={couleurNiveau(niveau(r().action.id, r().code ?? null, r().lignes.map((l) => l.text)))}
                  >
                    <text fg={th().fond}>
                      {MOTS(niveau(r().action.id, r().code ?? null, r().lignes.map((l) => l.text))) + "  ·  " + verdict(r().action.id, r().code ?? null, r().lignes.map((l) => l.text))}
                    </text>
                  </box>
                </Show>
                <text flexShrink={0}> </text>
                <Show when={r().code === undefined}>
                  <text flexShrink={0} fg={th().attention}>{t("synthese.occupe")}</text>
                </Show>
                <Show when={r().code !== undefined}>
                  <text flexShrink={0} fg={r().code === 0 ? th().ok : th().bloquant}>
                    {t("journal.code", { code: r().code === null ? t("journal.codeAucun") : r().code!, verdict: verdict(r().action.id, r().code ?? null, r().lignes.map((l) => l.text)) })}
                  </text>
                </Show>
                <Show when={r().raison}>
                  <text flexShrink={0} fg={th().bloquant}>{t("journal.raison", { raison: r().raison! })}</text>
                </Show>
                <Show when={r().duree !== undefined}>
                  <text flexShrink={0} fg={th().discret}>{t("journal.duree", { s: ((r().duree ?? 0) / 1000).toFixed(1) })}</text>
                </Show>
                <Show when={r().mode === "reel" && r().action.id === "check" && r().code !== undefined}>
                  <text flexShrink={0} fg={th().texte}>
                    {t("journal.site", { statut: siteStatus(r().lignes.map((l) => l.text), r().site, r().code ?? null) })}
                  </text>
                </Show>
                <Show when={countWarnings(r().lignes.map((l) => l.text)) > 0}>
                  <text flexShrink={0} fg={th().attention}>{t("journal.avertissements", { n: countWarnings(r().lignes.map((l) => l.text)) })}</text>
                </Show>
              </>
            )}
          </Show>
        </box>
        </Show>
      </box>
      <box height={1} paddingLeft={1}>
        <text fg={th().discret}>
          {replie()
            ? t("touches.replie", { site: sel().site || t("app.siteAucun"), composant: t("composant." + sel().composant) })
            : t("touches.complet", {
                entree: t(pos() === 0 ? "touches.toutActualiser" : "touches.lancer"),
                x: t(reel() ? "touches.interrompre" : "touches.cas"),
              })}
        </text>
      </box>
    </box>
  )
}
