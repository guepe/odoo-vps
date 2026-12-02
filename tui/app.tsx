import { createSignal, For, onMount, Show } from "solid-js"
import { useKeyboard, useRenderer } from "@opentui/solid"
import { THEMES, autreTheme, icone, type ThemeName } from "./theme"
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

  const t = () => THEMES[themeName()]
  const couleur = (k: LineKind) => (k === "bloquant" ? t().bloquant : k === "attention" ? t().attention : t().texte)
  const couleurNiveau = (n: Niveau | undefined) =>
    n === "ok" ? t().ok : n === "attention" ? t().attention : n === "ko" ? t().bloquant : t().discret
  const noter = (action: Action, code: number | null, lignes: Ligne[]) =>
    {
      setDernier((d) => ({ ...d, [action.id]: niveau(action.id, code, lignes.map((l) => l.text)) }))
      setQuand((q) => ({ ...q, [action.id]: Date.now() }))
    }
  const MOTS: Record<Niveau, string> = {
    ok: "✔ SUCCÈS",
    attention: "✔ SUCCÈS AVEC AVERTISSEMENTS",
    ko: "✘ ÉCHEC",
    interrompu: "■ INTERROMPU",
    vide: "○ AUCUNE DONNÉE",
  }
  const MOTS_GLOBAL: Record<NiveauGlobal, string> = {
    ok: "✔ TOUT EST BON",
    attention: "✔ BON, AVEC AVERTISSEMENTS",
    ko: "✘ À CORRIGER",
    incomplet: "○ INCOMPLET",
  }
  const niveauGlobalCouleur = (n: NiveauGlobal) =>
    n === "ok" ? t().ok : n === "attention" ? t().attention : n === "ko" ? t().bloquant : t().discret
  const synthese = () => syntheseGlobale(dernier())
  const detailSynthese = () => {
    const s = synthese()
    const parts = [
      s.ko > 0 ? `${s.ko} en échec` : "",
      s.attention > 0 ? `${s.attention} avec avertissements` : "",
      s.manquantes > 0 ? `${s.manquantes} non lancée(s)` : "",
    ].filter(Boolean)
    return parts.length > 0 ? parts.join(" · ") : `${ACTUALISABLES.length} contrôles réussis`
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
      ? `MODE RÉEL · lecture seule (verify ajoute une ligne au journal de reprise) · profil ${props.profile!.nom} · racine ${props.profile!.racine}`
      : "MODE DÉMO : sorties synthétiques, aucun script lancé, ni Docker, ni S3, ni serveur contacté"

  return (
    <box flexDirection="column" width="100%" height="100%" backgroundColor={t().fond}>
      <box flexDirection="row" backgroundColor={reel() ? t().reelFond : t().bandeauFond} paddingLeft={1} height={1}>
        <box flexGrow={1} height={1}>
          <text fg={reel() ? t().reelTexte : t().bandeauTexte}>{bandeau()}</text>
        </box>
        {/* Bascule lune/soleil : un clic ou la touche t, comme dans Komodo. */}
        <box width={12} height={1} onMouseDown={() => setThemeName(autreTheme)}>
          <text fg={reel() ? t().reelTexte : t().bandeauTexte}>{" " + icone(themeName()) + " " + themeName() + " "}</text>
        </box>
      </box>
      <box flexDirection="row" flexGrow={1}>
        <box border borderColor={t().bordure} backgroundColor={t().fond} title={replie() ? "" : "Actions"} width={replie() ? 7 : 44} flexDirection="column" padding={1}>
          {/* Bouton ☰ : un clic ou la touche b replie et déplie le menu. */}
          <box height={1} onMouseDown={() => setReplie((r) => !r)}>
            <text fg={t().accent}>{replie() ? "☰" : "☰ Menu (b)"}</text>
          </box>
          <box flexDirection="row" height={1} backgroundColor={pos() === 0 ? t().selectionFond : undefined}>
            <text fg={pos() === 0 ? t().selectionTexte : t().accent} bg={pos() === 0 ? t().selectionFond : undefined}>
              {replie() ? " ◈ " : (pos() === 0 ? "> " : "  ") + "◈ Synthèse"}
            </text>
          </box>
          <For each={ACTIONS}>
            {(a, i) => (
              <>
                <Show when={i() === 0 || ACTIONS[i() - 1]!.groupe !== a.groupe}>
                  <text> </text>
                </Show>
                <Show when={!replie() && (i() === 0 || ACTIONS[i() - 1]!.groupe !== a.groupe)}>
                  <text fg={t().discret}>{a.groupe}</text>
                </Show>
                <box flexDirection="row" height={1} backgroundColor={selected() === i() ? t().selectionFond : undefined}>
                  <text
                    fg={selected() === i() ? t().selectionTexte : replie() ? couleurNiveau(dernier()[a.id]) : t().texte}
                    bg={selected() === i() ? t().selectionFond : undefined}
                  >
                    {replie() ? " " + a.icone + " " : (selected() === i() ? "> " : "  ") + a.icone + " " + a.label}
                  </text>
                  <box flexGrow={1} />
                  <Show when={!replie()}>
                    <text fg={dernier()[a.id] ? couleurNiveau(dernier()[a.id]) : t().discret}>{dernier()[a.id] ? "●" : " "}</text>
                  </Show>
                </box>
              </>
            )}
          </For>
          <Show when={!replie()}>
            <text> </text>
            <text fg={t().texte}>{"Site : " + (sel().site || "aucun") + " (s)"}</text>
            <text fg={t().texte}>{"Composant : " + sel().composant + " (o)"}</text>
            <text fg={t().discret}>site, composant : plan et services</text>
            <text> </text>
            <Show when={!reel()}>
              <text fg={t().discret}>{"Cas simulé : " + SCENARIOS[scenario()]}</text>
            </Show>
            <text fg={t().discret}>{"Thème : " + themeName()}</text>
          </Show>
        </box>
        <Show when={pos() === 0}>
          <box border borderColor={t().bordure} backgroundColor={t().fond} title="Synthèse" flexGrow={1} flexDirection="column" padding={1}>
            <text flexShrink={0} fg={t().accent}>{reel() ? "Profil " + props.profile!.nom : "Démonstration : résultats simulés"}</text>
            <text flexShrink={0} fg={t().discret}>Dernier résultat de chaque action de cette session</text>
            <text flexShrink={0}> </text>
            <For each={ACTIONS}>
              {(a) => {
                const r = () => runs()[a.id]
                const n = () => dernier()[a.id]
                const encours = () => r() !== undefined && r()!.code === undefined
                const mot = () => (encours() ? "en cours…" : n() ? MOT_NIVEAU[n()!] : "pas lancé")
                return (
                  <box flexDirection="row" height={1} flexShrink={0}>
                    <text fg={encours() ? t().attention : couleurNiveau(n())}>{n() || encours() ? "● " : "◌ "}</text>
                    <text fg={t().texte}>{(a.label + (a.groupe === "Journaux" ? " (journal)" : "")).padEnd(46)}</text>
                    <text fg={encours() ? t().attention : couleurNiveau(n())}>{mot().padEnd(16)}</text>
                    <text fg={t().discret}>{quand()[a.id] !== undefined ? heure(quand()[a.id]!) : ""}</text>
                  </box>
                )
              }}
            </For>
            <box flexGrow={1} minHeight={0} />
            <box flexShrink={0} height={3} justifyContent="center" alignItems="center" backgroundColor={niveauGlobalCouleur(synthese().niveau)}>
              <text fg={t().fond}>{MOTS_GLOBAL[synthese().niveau] + "  ·  " + detailSynthese()}</text>
            </box>
            <text flexShrink={0}> </text>
            <text flexShrink={0} fg={t().discret}>Verdict sur les cinq contrôles ; les journaux n'y comptent pas.</text>
            <text flexShrink={0} fg={occupe() ? t().attention : t().texte}>
              {occupe() ? "En cours… (x pour interrompre)" : "Entrée : tout actualiser (lectures seules, aucun apply ni start)"}
            </text>
          </box>
        </Show>
        <Show when={pos() > 0}>
        <box border borderColor={t().bordure} backgroundColor={t().fond} title="Journal" flexGrow={1} flexDirection="column" padding={1}>
          <Show when={run()} fallback={<text flexShrink={0} fg={t().discret}>Choisir une action et appuyer sur Entrée.</text>}>
            {(r) => (
              <>
                <text flexShrink={0} fg={t().accent}>
                  {r().action.label + (r().mode === "demo" ? " (" + SCENARIOS[r().scenario!] + ", simulé)" : " (réel)")}
                </text>
                <text flexShrink={0} fg={t().discret}>
                  {(r().mode === "demo" ? "commande réelle équivalente, non exécutée : " : "commande exécutée : ") + r().commande}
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
                    <text fg={t().fond}>
                      {MOTS[niveau(r().action.id, r().code ?? null, r().lignes.map((l) => l.text))] + "  ·  " + verdict(r().action.id, r().code ?? null, r().lignes.map((l) => l.text))}
                    </text>
                  </box>
                </Show>
                <text flexShrink={0}> </text>
                <Show when={r().code === undefined}>
                  <text flexShrink={0} fg={t().attention}>En cours… (x pour interrompre)</text>
                </Show>
                <Show when={r().code !== undefined}>
                  <text flexShrink={0} fg={r().code === 0 ? t().ok : t().bloquant}>
                    {"Code de retour : " + (r().code === null ? "aucun" : r().code) + " : " + verdict(r().action.id, r().code ?? null, r().lignes.map((l) => l.text))}
                  </text>
                </Show>
                <Show when={r().raison}>
                  <text flexShrink={0} fg={t().bloquant}>{"Raison : " + r().raison}</text>
                </Show>
                <Show when={r().duree !== undefined}>
                  <text flexShrink={0} fg={t().discret}>{"Durée : " + ((r().duree ?? 0) / 1000).toFixed(1) + " s"}</text>
                </Show>
                <Show when={r().mode === "reel" && r().action.id === "check" && r().code !== undefined}>
                  <text flexShrink={0} fg={t().texte}>
                    {"Site " + siteStatus(r().lignes.map((l) => l.text), r().site, r().code ?? null)}
                  </text>
                </Show>
                <Show when={countWarnings(r().lignes.map((l) => l.text)) > 0}>
                  <text flexShrink={0} fg={t().attention}>{"Avertissements visibles ci-dessus : " + countWarnings(r().lignes.map((l) => l.text))}</text>
                </Show>
              </>
            )}
          </Show>
        </box>
        </Show>
      </box>
      <box height={1} paddingLeft={1}>
        <text fg={t().discret}>
          {replie()
            ? "Site : " + (sel().site || "aucun") + " · Composant : " + sel().composant + " · Entrée lancer · b menu · t thème · q quitter"
            : "↑/↓ choisir · Entrée " + (pos() === 0 ? "tout actualiser" : "lancer") + " · s site · o composant · b menu · " + (reel() ? "x interrompre" : "c cas") + " · t thème · q quitter"}
        </text>
      </box>
    </box>
  )
}
