// Regression coverage for the firmware parsing that drives the widget: the
// efivar byte layout, the state machine, and the labels that reach the bar and
// the card. Firmware.js is a QML library, so the pragma is dropped and the
// file is evaluated with a CommonJS module in scope.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")

const source = fs.readFileSync(path.join(__dirname, "..", "Firmware.js"), "utf8")
  .replace(/^\.pragma library\n/, "")
const mod = { exports: {} }
new Function("module", "exports", source)(mod, mod.exports)
const Firmware = mod.exports

// The five bytes efivarfs holds for a boolean variable: attributes, then value.
function efivar(value) {
  return "\u0006\u0000\u0000\u0000" + String.fromCharCode(value)
}

test("efiBool reads the value byte of a five-byte variable", () => {
  assert.equal(Firmware.efiBool(efivar(1)), 1)
  assert.equal(Firmware.efiBool(efivar(0)), 0)
})

test("efiBool rejects files that are missing, short or not boolean", () => {
  assert.equal(Firmware.efiBool(""), -1)
  assert.equal(Firmware.efiBool(null), -1)
  assert.equal(Firmware.efiBool(undefined), -1)
  assert.equal(Firmware.efiBool("\u0006\u0000\u0000\u0000"), -1)
  assert.equal(Firmware.efiBool(efivar(1) + "\n"), -1)
  assert.equal(Firmware.efiBool("\u0006\u0000\u0000\u0000\u0002"), -1)
})

test("classify names the state the firmware is in", () => {
  const base = { uefi: true, secureBoot: 1, setupMode: 0, auditMode: 0, deployedMode: 1 }
  assert.equal(Firmware.classify(base), "on")
  assert.equal(Firmware.classify({ ...base, auditMode: 1 }), "audit")
  assert.equal(Firmware.classify({ ...base, secureBoot: 0 }), "off")
  assert.equal(Firmware.classify({ uefi: false, secureBoot: -1, setupMode: -1 }), "unsupported")
  assert.equal(Firmware.classify({ uefi: true, secureBoot: -1, setupMode: 0 }), "unknown")
  assert.equal(Firmware.classify({ uefi: true, secureBoot: 1, setupMode: -1 }), "unknown")
  assert.equal(Firmware.classify({ uefi: true, secureBoot: 2, setupMode: 0 }), "unknown")
  assert.equal(Firmware.classify({}), "unsupported")
})

test("classify reports dropped keys as lapsed even if a stale value says on", () => {
  assert.equal(Firmware.classify({ uefi: true, secureBoot: 0, setupMode: 1 }), "lapsed")
  assert.equal(Firmware.classify({ uefi: true, secureBoot: 1, setupMode: 1 }), "lapsed")
})

test("modeKey matches the firmware's own wording", () => {
  assert.equal(Firmware.modeKey({ secureBoot: 0, setupMode: 1 }), "setup")
  assert.equal(Firmware.modeKey({ secureBoot: 0, setupMode: 0 }), "off")
  assert.equal(Firmware.modeKey({ secureBoot: 1, auditMode: 1, deployedMode: 0 }), "audit")
  assert.equal(Firmware.modeKey({ secureBoot: 1, auditMode: 0, deployedMode: 1 }), "deployed")
  assert.equal(Firmware.modeKey({ secureBoot: 1, auditMode: 0, deployedMode: 0 }), "user")
})

test("known accepts only the states that describe firmware", () => {
  for (const state of ["on", "audit", "lapsed", "off"]) assert.equal(Firmware.known(state), true)
  for (const state of ["unsupported", "unknown", "", "lapsed "]) assert.equal(Firmware.known(state), false)
})

test("cleanLabel flattens control characters and whitespace", () => {
  assert.equal(Firmware.cleanLabel("Dell Inc.\n"), "Dell Inc.")
  assert.equal(Firmware.cleanLabel("  Dell\t\tInc.  "), "Dell Inc.")
  assert.equal(Firmware.cleanLabel("A\u0000B\u001fC\u007fD\u009fE"), "A B C D E")
  assert.equal(Firmware.cleanLabel(null), "")
  assert.equal(Firmware.cleanLabel(undefined), "")
})

test("cleanLabel caps length and never exceeds the limit", () => {
  const long = "x".repeat(200)
  const label = Firmware.cleanLabel(long, 40)
  assert.equal(label.length, 40)
  assert.ok(label.endsWith("…"))
  assert.equal(Firmware.cleanLabel("12345", 40), "12345")
  assert.equal(Firmware.cleanLabel(long, 40).length <= 40, true)
})

test("markup-shaped firmware text stays literal, since it is drawn as plain text", () => {
  for (const hostile of ["<img src=x>", "<b>Dell</b>", "&lt;b&gt;", "<a href='x'>y</a>"])
    assert.equal(Firmware.cleanLabel(hostile), hostile)
  // A long hostile label is capped, never interpreted.
  assert.equal(Firmware.cleanLabel('<img src="https://example.invalid">', 20).length, 20)
})

test("lastLine reports the last useful line of a failure", () => {
  assert.equal(Firmware.lastLine("first\n\n  last  \n\n"), "last")
  assert.equal(Firmware.lastLine("one\r\ntwo\r\n"), "two")
  assert.equal(Firmware.lastLine(""), "")
  assert.equal(Firmware.lastLine(null), "")
  assert.equal(Firmware.lastLine("a\nb\nc", 3), "c")
})
