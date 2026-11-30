// Binaire autonome : `bun run build [cible]`, cible par défaut = la machine
// courante (ex. bun-linux-x64, bun-linux-arm64). Sortie dans build/ (ignoré par git).
import solidPlugin from "@opentui/solid/bun-plugin"

const cible = (process.argv[2] ?? "") as Bun.Build.CompileTarget | ""
const nom = cible ? `odoo-vps-tui-${cible.replace(/^bun-/, "")}` : "odoo-vps-tui"
const r = await Bun.build({
  entrypoints: ["./index.tsx"],
  target: "bun",
  plugins: [solidPlugin],
  // autoloadBunfig false : le binaire ne relit pas bunfig.toml du dossier courant
  // (son préchargement ne sert qu'au développement).
  compile: { ...(cible ? { target: cible } : {}), outfile: `build/${nom}`, autoloadBunfig: false },
})
if (!r.success) {
  for (const l of r.logs) console.error(String(l))
  process.exit(1)
}
console.log(`build/${nom}`)
