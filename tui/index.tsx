import { dirname } from "node:path"
import { render } from "@opentui/solid"
import { App } from "./app"
import { setLang, langDepuis } from "./i18n"
import { initProfil } from "./init"
import { chargerProfil, lireOptions } from "./profile"

// Dossier tui/ : le code source, ou, dans un binaire compilé (chemin virtuel
// /$bunfs ou B:), le dossier build/ à côté duquel se trouve le binaire.
const virtuel = /^(\/\$bunfs|[A-Za-z]:[\\/]~BUN)/.test(import.meta.dir)
const tui = virtuel ? dirname(dirname(process.execPath)) : import.meta.dir

async function main() {
  // Langue lue une fois au démarrage : ODOO_VPS_LANG=fr|en (défaut fr).
  setLang(langDepuis(process.env))
  // « init » écrit seulement le fichier de profils, sans ouvrir l'interface.
  if (process.argv[2] === "init") {
    console.log(await initProfil(process.argv.slice(3), `${tui}/profiles.json`))
    return
  }
  const opts = lireOptions(process.argv.slice(2), `${tui}/profiles.json`)
  const depot = opts.depot ?? dirname(tui)
  const profile = await chargerProfil(opts)
  render(() => <App profile={profile} scriptsDir={`${depot}/scripts`} />)
}

main().catch((e) => {
  console.error(e instanceof Error ? e.message : String(e))
  process.exit(2)
})
