import { dirname } from "node:path"
import { render } from "@opentui/solid"
import { App } from "./app"
import { chargerProfil, lireOptions } from "./profile"

// Dossier tui/ : le code source, ou, dans un binaire compilé (chemin virtuel
// /$bunfs ou B:), le dossier build/ à côté duquel se trouve le binaire.
const virtuel = /^(\/\$bunfs|[A-Za-z]:[\\/]~BUN)/.test(import.meta.dir)
const tui = virtuel ? dirname(dirname(process.execPath)) : import.meta.dir

async function main() {
  const opts = lireOptions(process.argv.slice(2), `${tui}/profiles.json`)
  const depot = opts.depot ?? dirname(tui)
  const profile = await chargerProfil(opts)
  render(() => <App profile={profile} scriptsDir={`${depot}/scripts`} />)
}

main().catch((e) => {
  console.error(e instanceof Error ? e.message : String(e))
  process.exit(2)
})
