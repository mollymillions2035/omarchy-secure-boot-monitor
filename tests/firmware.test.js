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

test("BOOT_STATE_PATH names Omarchy's boot-store state file", () => {
  // The shell reads this as the normal user; Omarchy owns and writes it.
  assert.equal(Firmware.BOOT_STATE_PATH, "/var/lib/omarchy/boot/state")
})

test("bootStateValue reads the last KEY=value line", () => {
  const text = "backend=systemd-boot\nsecure_boot=enabled\nlast_signed_linux-omarchy=x\n"
  assert.equal(Firmware.bootStateValue(text, "secure_boot"), "enabled")
  assert.equal(Firmware.bootStateValue("secure_boot=enabled\nsecure_boot=off\n", "secure_boot"), "off")
  assert.equal(Firmware.bootStateValue("secure_boot=off\r\n", "secure_boot"), "off")
  assert.equal(Firmware.bootStateValue("secure_boot=\n", "secure_boot"), "")
  assert.equal(Firmware.bootStateValue("", "secure_boot"), "")
  assert.equal(Firmware.bootStateValue(null, "secure_boot"), "")
  assert.equal(Firmware.bootStateValue(undefined, "secure_boot"), "")
})

test("bootStateValue matches whole keys only", () => {
  assert.equal(Firmware.bootStateValue("xsecure_boot=enabled\n", "secure_boot"), "")
  assert.equal(Firmware.bootStateValue("secure_boot = enabled\n", "secure_boot"), "")
  assert.equal(Firmware.bootStateValue("secure_boot=enabled extra\n", "secure_boot"), "enabled extra")
  assert.equal(Firmware.bootStateValue("secure_boot=enabled", ""), "")
  // The value is only compared, never displayed, but keep it bounded anyway.
  assert.equal(Firmware.bootStateValue("secure_boot=" + "x".repeat(100), "secure_boot").length, 32)
})

test("optedIn accepts only Omarchy's two recorded opt-ins", () => {
  assert.equal(Firmware.optedIn("enabled"), true)
  assert.equal(Firmware.optedIn("off"), true)
  for (const value of ["", "ENABLED", "Off", "disabled", "1", null, undefined])
    assert.equal(Firmware.optedIn(value), false, String(value))
})

test("shouldNotify announces an unexpected lapse, never a deliberate disable", () => {
  assert.equal(Firmware.shouldNotify("enabled", "lapsed"), true)
  assert.equal(Firmware.shouldNotify("enabled", "off"), true)
  // `off` is only written by Omarchy's own disable, so the user chose it.
  assert.equal(Firmware.shouldNotify("off", "off"), false)
  assert.equal(Firmware.shouldNotify("off", "lapsed"), false)
  // A fresh install is not monitoring, and healthy states never alert.
  assert.equal(Firmware.shouldNotify("", "lapsed"), false)
  for (const state of ["on", "audit", "pending", "unknown", "unsupported", ""])
    assert.equal(Firmware.shouldNotify("enabled", state), false, state)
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

// An audited firmware is in Setup Mode by design (the UEFI spec sets
// SetupMode=1 and clears the platform key when Audit Mode is entered), so
// audit wins over the lapsed reading. Reported by the marketplace's
// maintainer review; the regression cases pin it.
test("classify reads an audited firmware as audit, never lapsed", () => {
  assert.equal(Firmware.classify({ uefi: true, secureBoot: 0, setupMode: 1, auditMode: 1 }), "audit")
  assert.equal(Firmware.classify({ uefi: true, secureBoot: 1, setupMode: 1, auditMode: 1 }), "audit")
  assert.equal(Firmware.modeKey({ secureBoot: 0, setupMode: 1, auditMode: 1 }), "audit")
})

test("classify still reads a plain Setup Mode firmware as lapsed", () => {
  assert.equal(Firmware.classify({ uefi: true, secureBoot: 0, setupMode: 1, auditMode: 0 }), "lapsed")
  assert.equal(Firmware.classify({ uefi: true, secureBoot: 1, setupMode: 1, auditMode: 0 }), "lapsed")
})

test("stateFor calls Setup Mode with a key a pending reboot, not a lapse", () => {
  const lapsed = { uefi: true, secureBoot: 0, setupMode: 1, auditMode: 0 }
  // Some firmware keeps reporting Setup Mode until the boot after enrollment
  // but already has the platform key. That is the HP/ASUS enrollment case,
  // not a dropped key, so the card waits for a reboot instead of alerting.
  assert.equal(Firmware.stateFor(lapsed, true), "pending")
  assert.equal(Firmware.stateFor(lapsed, false), "lapsed")
  assert.equal(Firmware.stateFor(lapsed, undefined), "lapsed")
  assert.equal(Firmware.stateFor({ ...lapsed, secureBoot: 1 }, true), "pending")
})

test("stateFor leaves Audit Mode and the other states alone", () => {
  const audit = { uefi: true, secureBoot: 0, setupMode: 1, auditMode: 1 }
  assert.equal(Firmware.stateFor(audit, true), "audit")
  for (const [values, expected] of [
    [{ uefi: true, secureBoot: 1, setupMode: 0, auditMode: 0 }, "on"],
    [{ uefi: true, secureBoot: 0, setupMode: 0, auditMode: 0 }, "off"],
    [{ uefi: true, secureBoot: -1, setupMode: 0, auditMode: 0 }, "unknown"],
    [{ uefi: false, secureBoot: -1, setupMode: -1, auditMode: -1 }, "unsupported"],
    [{}, "unsupported"],
    [null, "unsupported"]
  ])
    assert.equal(Firmware.stateFor(values, true), expected)
})

test("known accepts only the states that describe firmware", () => {
  for (const state of ["on", "audit", "lapsed", "off"]) assert.equal(Firmware.known(state), true)
  for (const state of ["unsupported", "unknown", "unconfigured", "", "lapsed "])
    assert.equal(Firmware.known(state), false, state)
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

test("efivarPath builds the efivarfs path from the global GUID", () => {
  assert.equal(
    Firmware.efivarPath("SecureBoot"),
    "/sys/firmware/efi/efivars/SecureBoot-" + Firmware.GUID
  )
  assert.equal(
    Firmware.efivarPath("PK"),
    "/sys/firmware/efi/efivars/PK-" + Firmware.GUID
  )
  // The GUID is EFI_GLOBAL_VARIABLE; a change here breaks every efivar lookup.
  assert.equal(Firmware.GUID, "8be4df61-93ca-11d2-aa0d-00e098032b8c")
  assert.equal(Firmware.LABEL_LIMIT, 40)
})

test("module exports the whole Firmware surface and nothing else", () => {
  const expected = {
    GUID: "string",
    BOOT_STATE_PATH: "string",
    LABEL_LIMIT: "number",
    efivarPath: "function",
    efiBool: "function",
    bootStateValue: "function",
    optedIn: "function",
    shouldNotify: "function",
    classify: "function",
    stateFor: "function",
    known: "function",
    modeKey: "function",
    cleanLabel: "function",
    lastLine: "function",
    iconFor: "function",
    previewValues: "function",
    stateColorName: "function",
    bodyKey: "function",
    actionsFor: "function",
    repairKey: "function",
    mayRepair: "function",
    outcomeFor: "function",
    isMarkerPending: "function"
  }
  const names = Object.keys(Firmware).sort()
  assert.deepEqual(names, Object.keys(expected).sort(), "exported names drifted")
  for (const [name, type] of Object.entries(expected))
    assert.equal(typeof Firmware[name], type, name + " should be a " + type)
  // A set comparison, so Object.keys order never matters.
  assert.equal(
    names.length,
    Object.keys(expected).length,
    "export count drifted: " + names.join(", ")
  )
})

test("classify follows the spec for every combination of the raw values", () => {
  const values = [-1, 0, 1, 2, undefined]
  // Audit Mode is decided before Setup Mode: the UEFI spec says entering
  // Audit Mode sets SetupMode=1 and clears the platform key, so an audited
  // firmware sits in Setup Mode by design and must not read as lapsed.
  const expected = (uefi, secureBoot, setupMode, auditMode) => {
    if (!uefi) return "unsupported"
    if (secureBoot !== 0 && secureBoot !== 1) return "unknown"
    if (setupMode !== 0 && setupMode !== 1) return "unknown"
    if (auditMode === 1) return "audit"
    if (setupMode === 1) return "lapsed"
    if (secureBoot === 1) return "on"
    return "off"
  }
  for (const uefi of [true, false])
    for (const secureBoot of values)
      for (const setupMode of values)
        for (const auditMode of values) {
          const v = { uefi, secureBoot, setupMode, auditMode, deployedMode: 0 }
          assert.equal(
            Firmware.classify(v),
            expected(uefi, secureBoot, setupMode, auditMode),
            JSON.stringify(v)
          )
        }
})

test("classify ignores deployedMode", () => {
  const base = { uefi: true, secureBoot: 1, setupMode: 0, auditMode: 0 }
  assert.equal(
    Firmware.classify({ ...base, deployedMode: 0 }),
    Firmware.classify({ ...base, deployedMode: 1 })
  )
})

test("cleanLabel only honours a positive number as a limit", () => {
  const long = "x".repeat(100)
  // 0, negatives, NaN and non-numbers all fall back to LABEL_LIMIT.
  for (const limit of [0, -1, -0.5, NaN, "10", "40", null, undefined])
    assert.equal(Firmware.cleanLabel(long, limit).length, Firmware.LABEL_LIMIT, String(limit))
  // Pinned: max 1 elides to a lone ellipsis, since slice(0, 0) drops the char.
  assert.equal(Firmware.cleanLabel("abc", 1), "…")
  assert.equal(Firmware.cleanLabel("   \n\t ", 40), "")
  assert.equal(Firmware.cleanLabel("a\u0007b\u001bc"), "a b c")
  // A trailing space is trimmed before the cap, so "abcd " is already "abcd".
  assert.equal(Firmware.cleanLabel("abcd ", 3), "ab…")
  assert.equal(Firmware.cleanLabel("ab  ", 4), "ab")
  // The default limit is LABEL_LIMIT.
  const label = Firmware.cleanLabel("x".repeat(100))
  assert.equal(label.length, 40)
  assert.ok(label.endsWith("…"))
})

test("lastLine ignores whitespace-only output and passes the limit down", () => {
  assert.equal(Firmware.lastLine(" \n \t \n "), "")
  // Pinned: "c" fits on its own at limit 1, so it comes back whole, not elided.
  assert.equal(Firmware.lastLine("a\nb\nc", 1), "c")
  // A zero limit falls back to LABEL_LIMIT inside cleanLabel.
  assert.equal(Firmware.lastLine("ok", 0), "ok")
  assert.equal(Firmware.lastLine("\r\n\r\nend\r\n"), "end")
  // "short" is exactly the limit, so it is returned as-is.
  assert.equal(Firmware.lastLine("toolongline\nshort", 5), "short")
  // An over-long final line is elided, but still counts as the last useful line.
  assert.equal(Firmware.lastLine("short\ntoolongline", 5), "tool…")
})

test("efiBool accepts only the byte values 0 and 1", () => {
  assert.equal(Firmware.efiBool(efivar(0)), 0)
  assert.equal(Firmware.efiBool(efivar(1)), 1)
  assert.equal(Firmware.efiBool(efivar(2)), -1)
  assert.equal(Firmware.efiBool(efivar(255)), -1)
  // A sixth byte makes it stop being a boolean variable.
  assert.equal(Firmware.efiBool(efivar(1) + "x"), -1)
})
