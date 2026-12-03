import { afterEach, beforeEach, expect, test } from "bun:test"
import { testRender } from "@opentui/solid"
import { ACTIONS, assertLectureSeule, commandeTexte } from "./actions"
import { App } from "./app"
import { setLang } from "./i18n"
import { MOT_NIVEAU } from "./synthese"
import { nomTheme } from "./theme"
import { verdict } from "./verdict"

beforeEach(() => setLang("en"))
afterEach(() => setLang("fr"))

test("verdict en anglais, interpolation comprise", () => {
  expect(verdict("plan", 0, ["x attention : y"])).toBe("Plan with no blocker reported — 1 warning(s)")
  expect(verdict("check", null, [])).toBe("Not run or interrupted")
})

test("synthese, actions, thème en anglais", () => {
  expect(MOT_NIVEAU.ko).toBe("failed")
  expect(ACTIONS[0]!.label).toBe("Check the configuration")
  const tests = ACTIONS.find((a) => a.id === "tests")!
  expect(tests.groupe).toBe("Logs")
  expect(tests.groupeId).toBe("journaux")
  expect(nomTheme("sombre")).toBe("dark")
  expect(() => assertLectureSeule(["apply"])).toThrow("argument forbidden in the interface: apply")
  expect(commandeTexte(tests)).toBe("reading <racine>/backups/restore-tests.log (last lines)")
})

test("l'écran suit la langue, composants et barre du bas lisibles", async () => {
  const t = await testRender(() => <App scriptsDir="/nonexistent" />, { width: 130, height: 30 })
  try {
    await t.renderOnce()
    const f = t.captureCharFrame()
    expect(f).toContain("DEMO MODE")
    expect(f).not.toContain("MODE DÉMO")
    expect(f).toContain("dark")
    expect(f).toContain("Component: wordpress (o)")
    expect(f).toContain("↑/↓ choose · Enter refresh all · s site · o component · b menu · c case · t theme · q quit")
    t.mockInput.pressKey("o")
    await Bun.sleep(30)
    await t.renderOnce()
    expect(t.captureCharFrame()).toContain("Component: all (o)")
    t.mockInput.pressKey("b")
    await Bun.sleep(30)
    await t.renderOnce()
    expect(t.captureCharFrame()).toContain("Site: blog · Component: all · Enter run · b menu · t theme · q quit")
  } finally {
    await t.dispose()
  }
})
