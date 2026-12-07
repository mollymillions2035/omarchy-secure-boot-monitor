// Checks that the Omarchy plugin manifest describes a loadable bar widget and
// that the id it declares is the same one BarWidget.qml registers and the
// README documents. Also runs Omarchy's own validator when it is installed;
// it is absent on CI, so that test skips instead of failing.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const { spawnSync } = require("node:child_process")

const root = path.join(__dirname, "..")
const manifest = JSON.parse(fs.readFileSync(path.join(root, "manifest.json"), "utf8"))
const readme = fs.readFileSync(path.join(root, "README.md"), "utf8")
const widget = fs.readFileSync(path.join(root, "BarWidget.qml"), "utf8")

// execvp semantics: a bare name is looked up in PATH, a path is used as given.
function onPath(name) {
  if (name.includes("/")) return fs.existsSync(name)
  return (process.env.PATH || "").split(path.delimiter).some(
    (dir) => dir !== "" && fs.existsSync(path.join(dir, name)))
}

// Resolve every state to the table row that documents it.
function readmeRow(state) {
  const match = readme.match(new RegExp("^\\|\\s*`" + state + "`\\s*\\|", "m"))
  return match ? match[0] : ""
}

test("manifest parses and carries the fields the schema requires", () => {
  assert.equal(manifest.schemaVersion, 1)
  for (const key of ["id", "name", "version", "author", "description"])
    assert.equal(typeof manifest[key], "string", key + " must be a string")
  for (const key of ["id", "name", "version", "author", "description"])
    assert.ok(manifest[key].trim() !== "", key + " must not be empty")
  assert.equal(manifest.license, "MIT")
})

test("kinds declares the widget as a bar widget", () => {
  assert.ok(Array.isArray(manifest.kinds))
  assert.ok(manifest.kinds.includes("bar-widget"))
})

test("the bar widget entry point names a file that exists", () => {
  assert.equal(typeof manifest.entryPoints.barWidget, "string")
  assert.ok(fs.existsSync(path.join(root, manifest.entryPoints.barWidget)),
    manifest.entryPoints.barWidget + " is missing")
})

test("bar widget metadata is complete enough to place on a section", () => {
  const meta = manifest.barWidget
  assert.equal(typeof meta.displayName, "string")
  assert.ok(meta.displayName.trim() !== "")
  assert.equal(typeof meta.description, "string")
  assert.ok(meta.description.trim() !== "")
  // A second copy would race for the same state files, so one per bar.
  assert.equal(meta.allowMultiple, false)
  assert.ok(["left", "center", "right"].includes(meta.defaultSection), meta.defaultSection)
})

test("the manifest id is the moduleName BarWidget.qml registers", () => {
  const match = widget.match(/moduleName:\s*"([^"]+)"/)
  assert.ok(match, "BarWidget.qml has no moduleName")
  assert.equal(match[1], manifest.id)
})

test("the README installs and removes the plugin by the manifest id", () => {
  // Once for `omarchy plugin add`, once for `omarchy plugin remove`.
  const uses = readme.split(manifest.id).length - 1
  assert.ok(uses >= 2, "README mentions " + manifest.id + " " + uses + " time(s), need 2")
  assert.match(readme, /omarchy plugin add\s+\S*omarchy-secure-boot-monitor/)
  // A plain substring check, not a RegExp built from the id: the id is not a
  // pattern, and escaping it by hand is what CodeQL flags as incomplete.
  assert.ok(
    readme.split("\n").some((line) => line.includes("omarchy plugin remove") && line.includes(manifest.id)),
    "no `omarchy plugin remove " + manifest.id + "` line in the README"
  )
})

test("the README documents every state the widget can produce", () => {
  for (const state of ["on", "audit", "lapsed", "off", "pending", "unknown", "unsupported", "unconfigured"])
    assert.ok(readmeRow(state) !== "", "no README table row for " + state)
})

test("omarchy plugin validate accepts the repository", { skip: !onPath("omarchy") && "omarchy is not on PATH" }, () => {
  // Give the validator an explicit directory so the cwd does not matter.
  const result = spawnSync("omarchy", ["plugin", "validate", root], { cwd: root, encoding: "utf8" })
  assert.equal(result.error, undefined, result.error && result.error.message)
  assert.equal(result.status, 0, result.stderr || result.stdout || "exit " + result.status)
})
