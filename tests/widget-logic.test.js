// Regression coverage for the widget's decision functions: the glyph, the
// preview's variables, the card's body key and buttons, and the repair
// guards. Firmware.js is a QML library, so the pragma is dropped and the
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

// Nerd Font glyphs live in the private use area, one code point each.
function glyph(codePoint) {
  return String.fromCodePoint(codePoint)
}

test("iconFor gives each known state its own glyph", () => {
  assert.equal(Firmware.iconFor("on"), glyph(0xf033e))
  assert.equal(Firmware.iconFor("audit"), glyph(0xf08ee))
  assert.equal(Firmware.iconFor("pending"), glyph(0xf097f))
  assert.equal(Firmware.iconFor("lapsed"), glyph(0xf033f))
  assert.equal(Firmware.iconFor("off"), glyph(0xf1671))
  // A lock with a plus: Secure Boot is not set up through Omarchy yet.
  assert.equal(Firmware.iconFor("unconfigured"), glyph(0xf16b2))
})

test("iconFor falls back to the question mark for anything else", () => {
  assert.equal(Firmware.iconFor("unknown"), glyph(0xf08ef))
  assert.equal(Firmware.iconFor("unsupported"), glyph(0xf08ef))
  assert.equal(Firmware.iconFor(""), glyph(0xf08ef))
  assert.equal(Firmware.iconFor(undefined), glyph(0xf08ef))
})

test("iconFor never repeats a glyph and always returns one code point", () => {
  const states = ["on", "audit", "pending", "lapsed", "off", "unconfigured"]
  const glyphs = states.map((state) => Firmware.iconFor(state))
  assert.equal(new Set(glyphs).size, states.length)
  for (const value of [...glyphs, Firmware.iconFor("unknown")]) {
    assert.equal(value.length, 2) // one astral code point: a surrogate pair
    assert.equal([...value].length, 1)
    assert.notEqual(value, "")
  }
})

test("previewValues round-trips through classify for the real states", () => {
  for (const state of ["on", "audit", "lapsed", "off"])
    assert.equal(Firmware.classify(Firmware.previewValues(state)), state)
})

test("previewValues pins pending as the on-state preview", () => {
  // A pending reboot is an on firmware, merely waiting to reboot, so its
  // preview shows on values; the pending body line carries the difference.
  assert.deepEqual(Firmware.previewValues("pending"), Firmware.previewValues("on"))
  assert.equal(Firmware.classify(Firmware.previewValues("pending")), "on")
})

test("previewValues pins audit as the spec's Setup Mode with no key", () => {
  // Entering Audit Mode sets SetupMode=1, clears PK and leaves SecureBoot=0
  // (UEFI spec 32.3.3), so the preview must match what a real audit firmware
  // reports rather than showing an enrolled key and enforcing state.
  assert.deepEqual(Firmware.previewValues("audit"), {
    uefi: true, secureBoot: 0, setupMode: 1, auditMode: 1, deployedMode: 0
  })
})

test("previewValues reports unsupported and unknown as such", () => {
  assert.equal(Firmware.classify(Firmware.previewValues("unsupported")), "unsupported")
  assert.equal(Firmware.classify(Firmware.previewValues("unknown")), "unknown")
  // Unconfigured has no firmware values of its own; the state string is what
  // the card shows, so the neutral unknown values only keep the preview safe.
  assert.equal(Firmware.classify(Firmware.previewValues("unconfigured")), "unknown")
})

test("previewValues sets every variable classify reads", () => {
  for (const state of ["on", "audit", "lapsed", "off", "pending", "unsupported", "unknown", "unconfigured"]) {
    const values = Firmware.previewValues(state)
    for (const key of ["uefi", "secureBoot", "setupMode", "auditMode", "deployedMode"])
      assert.ok(Object.prototype.hasOwnProperty.call(values, key), "missing " + key + " for " + state)
  }
})

test("stateColorName maps states to the theme's color roles", () => {
  assert.equal(Firmware.stateColorName("on"), "accent")
  assert.equal(Firmware.stateColorName("audit"), "warning")
  assert.equal(Firmware.stateColorName("pending"), "warning")
  assert.equal(Firmware.stateColorName("lapsed"), "urgent")
  assert.equal(Firmware.stateColorName("off"), "urgent")
  assert.equal(Firmware.stateColorName("unknown"), "muted")
  assert.equal(Firmware.stateColorName("unsupported"), "muted")
  assert.equal(Firmware.stateColorName("unconfigured"), "muted")
  assert.equal(Firmware.stateColorName(""), "muted")
})

test("bodyKey lets a repair in flight outrank everything", () => {
  assert.equal(Firmware.bodyKey(true, "on", "", true), "repair.busy")
  assert.equal(Firmware.bodyKey(true, "pending", "done", false), "repair.busy")
  assert.equal(Firmware.bodyKey(true, "lapsed", "failed", true), "repair.busy")
})

test("bodyKey prefers pending over a finished outcome", () => {
  assert.equal(Firmware.bodyKey(false, "pending", "", false), "body.pending")
  assert.equal(Firmware.bodyKey(false, "pending", "failed", false), "body.pending")
  // Pinned precedence: a waiting reboot wins over "done".
  assert.equal(Firmware.bodyKey(false, "pending", "done", true), "body.pending")
})

test("bodyKey prefers a finished outcome over the off body", () => {
  assert.equal(Firmware.bodyKey(false, "lapsed", "done", true), "repair.done")
  assert.equal(Firmware.bodyKey(false, "on", "done", false), "repair.done")
  // Pinned precedence: "done" wins over the off state.
  assert.equal(Firmware.bodyKey(false, "off", "done", true), "repair.done")
})

test("bodyKey splits the off body on whether a platform key exists", () => {
  assert.equal(Firmware.bodyKey(false, "off", "", true), "body.off")
  assert.equal(Firmware.bodyKey(false, "off", "", false), "body.off.noKeys")
  assert.equal(Firmware.bodyKey(false, "off", "failed", false), "body.off.noKeys")
})

test("bodyKey splits the audit body on whether a platform key exists", () => {
  assert.equal(Firmware.bodyKey(false, "audit", "", true), "body.audit")
  assert.equal(Firmware.bodyKey(false, "audit", "", false), "body.audit.noKeys")
  assert.equal(Firmware.bodyKey(false, "audit", "failed", false), "body.audit.noKeys")
})

test("bodyKey names the state for the remaining modes", () => {
  for (const state of ["on", "lapsed", "unknown", "unsupported", "unconfigured"])
    assert.equal(Firmware.bodyKey(false, state, "", false), "body." + state)
})

test("actionsFor offers repair while the keys are missing and unrepaired", () => {
  assert.deepEqual(Firmware.actionsFor("lapsed", false, ""), { repair: true, setup: false, reboot: false })
  // Audit Mode clears the platform key too, so it offers the same repair.
  assert.deepEqual(Firmware.actionsFor("audit", false, ""), { repair: true, setup: false, reboot: false })
  // Running and finished states offer no repair.
  assert.equal(Firmware.actionsFor("lapsed", true, "").repair, false)
  assert.equal(Firmware.actionsFor("lapsed", false, "done").repair, false)
  assert.equal(Firmware.actionsFor("audit", true, "").repair, false)
  assert.equal(Firmware.actionsFor("audit", false, "done").repair, false)
})

test("actionsFor offers repair and setup together after a failed repair", () => {
  // Pinned oddity: a failure still allows a retry, and setup is the fallback.
  assert.deepEqual(Firmware.actionsFor("lapsed", false, "failed"), { repair: true, setup: true, reboot: false })
  assert.deepEqual(Firmware.actionsFor("audit", false, "failed"), { repair: true, setup: true, reboot: false })
})

test("actionsFor offers setup for the modes firmware will not repair", () => {
  assert.deepEqual(Firmware.actionsFor("off", false, ""), { repair: false, setup: true, reboot: false })
  assert.deepEqual(Firmware.actionsFor("unknown", false, ""), { repair: false, setup: true, reboot: false })
  // Not set up through Omarchy: the card points at Omarchy's own setup.
  assert.deepEqual(Firmware.actionsFor("unconfigured", false, ""), { repair: false, setup: true, reboot: false })
  assert.equal(Firmware.actionsFor("lapsed", false, "done").setup, false)
  assert.equal(Firmware.actionsFor("audit", false, "done").setup, false)
})

test("actionsFor offers reboot only while one is pending", () => {
  assert.deepEqual(Firmware.actionsFor("pending", false, ""), { repair: false, setup: false, reboot: true })
  for (const state of ["on", "audit", "off", "unknown", "unsupported"])
    assert.equal(Firmware.actionsFor(state, false, "").reboot, false)
})

test("actionsFor offers nothing for a healthy or unsupported firmware", () => {
  assert.deepEqual(Firmware.actionsFor("on", false, ""), { repair: false, setup: false, reboot: false })
  assert.deepEqual(Firmware.actionsFor("unsupported", false, ""), { repair: false, setup: false, reboot: false })
})

test("repairKey gives Audit Mode its own action, hint and reason copy", () => {
  assert.equal(Firmware.repairKey("lapsed", "action"), "repair.action")
  assert.equal(Firmware.repairKey("lapsed", "hint"), "repair.hint")
  assert.equal(Firmware.repairKey("lapsed", "reason"), "repair.reason")
  // The Audit Mode enrollment leaves Audit Mode for Deployed Mode, so the
  // card says that instead of reusing the plain Setup Mode copy.
  assert.equal(Firmware.repairKey("audit", "action"), "repair.action.audit")
  assert.equal(Firmware.repairKey("audit", "hint"), "repair.hint.audit")
  assert.equal(Firmware.repairKey("audit", "reason"), "repair.reason.audit")
})

// The repair decision works from the raw firmware values and the read outcome
// of each variable, never from a state string: the state can be a preview, and
// Audit Mode also sits in Setup Mode by design. A value only authorizes a write
// when it is affirmative (parsed and in the wanted state), or - for older
// firmware without an AuditMode variable - when the read verified its absence.
// An unreadable variable never authorizes anything.
const lapsedValues = { uefi: true, secureBoot: 0, setupMode: 1, auditMode: 0 }
const okEfi = { secureBoot: "ok", setupMode: "ok", auditMode: "ok", deployedMode: "ok" }

test("mayRepair allows a plain Setup Mode firmware with the key verified gone", () => {
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, "absent", false, false), true)
})

test("mayRepair trusts a parsed AuditMode=0 over the recorded read outcome", () => {
  // Pinned: AuditMode=0 is itself the affirmative reading, so the repair does
  // not consult efiState at all on this row, not even a contradictory one.
  assert.equal(Firmware.mayRepair(lapsedValues, { auditMode: "unreadable" }, "absent", false, false), true)
  assert.equal(Firmware.mayRepair(lapsedValues, undefined, "absent", false, false), true)
})

test("mayRepair allows a firmware that provably has no AuditMode variable", () => {
  // Compatibility path: older firmware ships no AuditMode. Only a read that
  // failed with FileNotFound ("notfound") proves the variable is not there.
  const values = { ...lapsedValues, auditMode: -1 }
  const efiState = { ...okEfi, auditMode: "notfound" }
  assert.equal(Firmware.mayRepair(values, efiState, "absent", false, false), true)
})

test("mayRepair refuses a missing AuditMode that could not be read", () => {
  // The maintainer's case: auditMode -1 with a PermissionDenied/Unknown read is
  // not an absent variable, so it must never authorize key enrollment.
  const values = { ...lapsedValues, auditMode: -1 }
  assert.equal(Firmware.mayRepair(values, { ...okEfi, auditMode: "unreadable" }, "absent", false, false), false)
})

test("mayRepair refuses a missing AuditMode whose outcome was never captured", () => {
  const values = { ...lapsedValues, auditMode: -1 }
  assert.equal(Firmware.mayRepair(values, { ...okEfi, auditMode: "unknown" }, "absent", false, false), false)
})

test("mayRepair refuses a missing AuditMode when there is no read state", () => {
  const values = { ...lapsedValues, auditMode: -1 }
  // No efiState at all, and one with no auditMode entry: both fail closed.
  assert.equal(Firmware.mayRepair(values, undefined, "absent", false, false), false)
  assert.equal(Firmware.mayRepair(values, null, "absent", false, false), false)
  assert.equal(Firmware.mayRepair(values, {}, "absent", false, false), false)
})

test("mayRepair allows an audited firmware with the key verified gone", () => {
  // Audit Mode sets SetupMode=1 and clears the platform key, so it is the same
  // missing-key state a firmware change can leave behind. Enrolling a key from
  // Audit Mode transitions to Deployed Mode, which the card says plainly; the
  // repair is still the only way to restore keys.
  assert.equal(Firmware.mayRepair({ ...lapsedValues, auditMode: 1 }, okEfi, "absent", false, false), true)
})

test("mayRepair refuses an AuditMode value that is neither 0 nor 1", () => {
  // A reserved value is not a verified audit state, so it fails closed.
  assert.equal(Firmware.mayRepair({ ...lapsedValues, auditMode: 2 }, okEfi, "absent", false, false), false)
})

test("mayRepair refuses a firmware that is not in Setup Mode", () => {
  assert.equal(Firmware.mayRepair({ ...lapsedValues, setupMode: 0 }, okEfi, "absent", false, false), false)
  assert.equal(Firmware.mayRepair({ ...lapsedValues, setupMode: -1 }, okEfi, "absent", false, false), false)
})

test("mayRepair refuses values it cannot trust", () => {
  for (const values of [null, undefined, {}])
    assert.equal(Firmware.mayRepair(values, okEfi, "absent", false, false), false)
  assert.equal(Firmware.mayRepair({ ...lapsedValues, uefi: false }, okEfi, "absent", false, false), false)
})

test("mayRepair refuses while a platform key is present", () => {
  // A Setup Mode system whose platform key has reappeared wants no new key.
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, "present", false, false), false)
})

test("mayRepair refuses a platform key that could not be read", () => {
  // "The key is gone" needs a FileNotFound read; any other failure is unknown.
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, "unreadable", false, false), false)
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, "unknown", false, false), false)
})

test("mayRepair refuses a platform key state that is empty or missing", () => {
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, "", false, false), false)
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, undefined, false, false), false)
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, null, false, false), false)
})

test("mayRepair refuses while a repair runs or a reboot waits", () => {
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, "absent", false, true), false)
  assert.equal(Firmware.mayRepair(lapsedValues, okEfi, "absent", true, false), false)
})

test("mayRepair ignores a stale SecureBoot value in Setup Mode", () => {
  // Pinned: Setup Mode, audit off and no platform key is repair-eligible even
  // when SecureBoot still reports 1, the same stale value classify tolerates.
  assert.equal(Firmware.mayRepair({ ...lapsedValues, secureBoot: 1 }, okEfi, "absent", false, false), true)
})

test("the reported audit values stay audit and are repairable", () => {
  // The firmware state a Dell leaves after a BIOS setting change: AuditMode=1
  // also sets SetupMode=1 and clears PK. classify must still call it audit, and
  // the raw layer must let the owner re-enroll the key from there.
  const values = { uefi: true, secureBoot: 0, setupMode: 1, auditMode: 1 }
  assert.equal(Firmware.classify(values), "audit")
  assert.equal(Firmware.mayRepair(values, okEfi, "absent", false, false), true)
})

test("an unreadable AuditMode shows lapsed but never offers the repair", () => {
  // Display and action are deliberately different: with SetupMode=1 and a
  // verified absent key, classify says "lapsed" and the card explains it, but
  // the privileged write is refused because Audit Mode could not be read. The
  // card hides Repair in exactly this case.
  const values = { uefi: true, secureBoot: 0, setupMode: 1, auditMode: -1 }
  assert.equal(Firmware.classify(values), "lapsed")
  assert.equal(Firmware.mayRepair(values, { ...okEfi, auditMode: "unreadable" }, "absent", false, false), false)
})

// The guard is only as good as the state it receives, so the widget's wiring is
// pinned too: a click must re-read before it verifies, and the offer must not
// appear unless the real firmware is eligible (a preview may still draw it).
const widgetSource = fs.readFileSync(path.join(__dirname, "..", "BarWidget.qml"), "utf8")

test("repairKeys refreshes the firmware before it re-verifies the guard", () => {
  const body = widgetSource.slice(
    widgetSource.indexOf("function repairKeys()"),
    widgetSource.indexOf("function rebootNow()")
  )
  const refreshAt = body.indexOf("firmware.refresh()")
  const guardAt = body.indexOf("Firmware.mayRepair(firmware.values, firmware.efiState, firmware.pkState")
  assert.ok(refreshAt !== -1, "repairKeys never re-reads the firmware")
  assert.ok(guardAt !== -1, "repairKeys does not verify the fresh read state")
  assert.ok(refreshAt < guardAt, "repairKeys must refresh before it verifies, or it checks cached properties")
})

test("the repair offer is gated on fresh eligibility, with preview as the only exception", () => {
  assert.match(
    widgetSource,
    /readonly property bool repairEligible: monitored && Firmware\.mayRepair\(firmware\.values, firmware\.efiState, firmware\.pkState, rebootPending, false\)/
  )
  assert.match(widgetSource, /readonly property bool showRepair: actionFlags\.repair && \(previewing \|\| repairEligible\)/)
})

test("the card uses the Audit Mode repair copy and previews its missing key", () => {
  // The button, hint and polkit reason all come from repairKey, so Audit Mode
  // gets copy that says the enrollment leaves Audit Mode.
  assert.match(widgetSource, /Firmware\.repairKey\(root\.secureState, "action"\)/)
  assert.match(widgetSource, /Firmware\.repairKey\(root\.secureState, "hint"\)/)
  assert.match(widgetSource, /Firmware\.repairKey\(root\.secureState, "reason"\)/)
  // Audit Mode clears the platform key, so its preview shows the key missing.
  assert.match(widgetSource, /previewState !== "lapsed" && previewState !== "audit"/)
})

test("Status captures each efivar read failure instead of trusting empty text", () => {
  const statusSource = fs.readFileSync(path.join(__dirname, "..", "Status.qml"), "utf8")
  for (const name of ["secureBootVar", "setupModeVar", "auditModeVar", "deployedModeVar", "platformKeyVar"])
    assert.match(statusSource, new RegExp("target: root\\." + name + "\\.reader"), "no read-failure listener for " + name)
  // Only FileNotFound is a verified absence; every other error is unreadable.
  assert.match(statusSource, /error === FileViewError\.Enum\.FileNotFound \? "notfound" : "unreadable"/)
})

test("the widget reads Omarchy's boot store to decide whether to monitor", () => {
  assert.match(widgetSource, /readonly property bool monitored: previewing \|\| \(firmware\.optedIn && firmware\.uefi\)/)
  assert.match(widgetSource, /Status \{ id: firmware; monitoring: root\.monitored \}/)
  const statusSource = fs.readFileSync(path.join(__dirname, "..", "Status.qml"), "utf8")
  assert.match(statusSource, /path: Firmware\.BOOT_STATE_PATH/)
  assert.match(statusSource, /Firmware\.bootStateValue\(omarchyBootState\.text, "secure_boot"\)/)
  assert.match(statusSource, /readonly property bool optedIn: Firmware\.optedIn\(omarchySecureBoot\)/)
})

test("Status does not read the platform key before Omarchy opts in", () => {
  const statusSource = fs.readFileSync(path.join(__dirname, "..", "Status.qml"), "utf8")
  for (const name of ["setupModeVar", "auditModeVar", "deployedModeVar", "platformKeyVar"])
    assert.match(
      statusSource,
      new RegExp(name + ": Commons\\.WatchedFile \\{\\n\\s+path: root\\.monitoring \\?"),
      name + " is read before monitoring starts"
    )
  assert.match(statusSource, /biosVendorFile: Commons\.WatchedFile \{\n\s+path: root\.monitoring \?/)
  assert.match(statusSource, /biosVersionFile: Commons\.WatchedFile \{\n\s+path: root\.monitoring \?/)
  assert.match(statusSource, /function refresh\(\) \{\n\s+if \(!root\.monitoring\) return/)
  assert.match(statusSource, /Component\.onCompleted: if \(root\.monitoring\) root\.refresh\(\)/)
})

test("an unconfigured machine is muted and offers only Omarchy's setup", () => {
  assert.match(widgetSource, /if \(secureState === "unconfigured"\) return strings\.t\("body\.unconfigured"\)/)
  assert.match(widgetSource, /if \(!monitored\) return rows/)
  assert.match(widgetSource, /readonly property bool repairEligible: monitored && Firmware\.mayRepair/)
  assert.match(widgetSource, /function repairKeys\(\) \{\n\s+\/\/ Nothing may write firmware keys[\s\S]*?if \(!monitored\) return/)
  assert.match(widgetSource, /dimmed: root\.secureState === "unknown" \|\| root\.secureState === "unsupported" \|\| root\.secureState === "unconfigured"/)
})

test("notifications are gated on Omarchy's opt-in and a real lapse", () => {
  assert.match(widgetSource, /if \(previewing \|\| !monitored\) return/)
  assert.match(widgetSource, /Firmware\.shouldNotify\(firmware\.omarchySecureBoot, firmware\.state\)/)
  assert.match(widgetSource, /onMonitoredChanged: \{/)
  assert.match(widgetSource, /onSecureStateChanged: armNotification\(\)/)
  // off -> enabled with the same firmware state must still re-arm.
  assert.match(widgetSource, /onBootStoreSecureBootChanged: armNotification\(\)/)
})

test("outcomeFor names the polkit exits and calls the rest a failure", () => {
  assert.equal(Firmware.outcomeFor(0), "done")
  assert.equal(Firmware.outcomeFor(126), "dismissed")
  assert.equal(Firmware.outcomeFor(127), "denied")
  assert.equal(Firmware.outcomeFor(1), "failed")
  assert.equal(Firmware.outcomeFor(2), "failed")
  assert.equal(Firmware.outcomeFor(-1), "failed")
})

test("isMarkerPending matches this boot's marker, trimming the text", () => {
  assert.equal(Firmware.isMarkerPending("id", "id"), true)
  assert.equal(Firmware.isMarkerPending("id", " id \n"), true)
})

test("isMarkerPending rejects other boots, empty ids and empty text", () => {
  assert.equal(Firmware.isMarkerPending("id", "other"), false)
  assert.equal(Firmware.isMarkerPending("id", ""), false)
  assert.equal(Firmware.isMarkerPending("", "id"), false)
  assert.equal(Firmware.isMarkerPending("", ""), false)
  assert.equal(Firmware.isMarkerPending("id", undefined), false)
})
