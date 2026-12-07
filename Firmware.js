.pragma library

// EFI global variable namespace (EFI_GLOBAL_VARIABLE).
var GUID = "8be4df61-93ca-11d2-aa0d-00e098032b8c"

// Omarchy's boot-store state file. It is root-owned and world-readable, and
// records whether Secure Boot was enabled through Omarchy's own tooling. A
// fresh install has no secure_boot line; enable writes "enabled", a deliberate
// disable writes "off".
var BOOT_STATE_PATH = "/var/lib/omarchy/boot/state"

// Longest firmware string kept for display; anything past this is elided.
var LABEL_LIMIT = 40

function efivarPath(name) {
  return "/sys/firmware/efi/efivars/" + name + "-" + GUID
}

// An EFI boolean variable (SecureBoot, SetupMode, ...) is a four-byte
// attributes prefix and then one value byte. FileView hands the file over as
// text, and these bytes are all ASCII, so the value survives as one code unit
// at index 4. Returns -1 when the file is missing or not a boolean variable,
// which is how a restricted efivarfs shows itself.
function efiBool(raw) {
  var text = raw === null || raw === undefined ? "" : String(raw)
  if (text.length !== 5) return -1
  var value = text.charCodeAt(4)
  return value === 0 || value === 1 ? value : -1
}

// The value of one KEY=value line in Omarchy's boot-store state file. The file
// keeps one key per line, and its readers take the last occurrence (see
// omarchy-boot-sync's kv_get), so a rewritten file can never make an older
// line win. Returns "" when the key is absent, which is the fresh-install
// state: Omarchy has never enabled Secure Boot there.
function bootStateValue(raw, key) {
  var name = String(key || "")
  if (name === "") return ""
  var text = raw === null || raw === undefined ? "" : String(raw)
  var lines = text.split("\n")
  var value = ""
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line.slice(0, name.length + 1) !== name + "=") continue
    value = line.slice(name.length + 1)
  }
  return value.trim().slice(0, 32)
}

// Whether Omarchy has opted this machine into Secure Boot. Both "enabled" and
// "off" mean the user ran Omarchy's setup at least once: "off" is only written
// by a deliberate disable, so a later lapse must still be watched. An absent
// key (a fresh install) is not an opt-in.
function optedIn(value) {
  return value === "enabled" || value === "off"
}

// Whether a state is worth a critical alert. A deliberate disable is shown in
// the bar and card but not announced: the user just chose it. A lapse while
// Omarchy still records Secure Boot as enabled is announced.
function shouldNotify(omarchyValue, secureState) {
  if (omarchyValue !== "enabled") return false
  return secureState === "lapsed" || secureState === "off"
}

// One of: unsupported, unknown, lapsed, on, audit, off, pending.
//
// "lapsed" is the state where the platform key is gone: the firmware sits in
// Setup Mode and verifies nothing. The cause is not knowable from the
// variables, so nothing here may claim one.
//
// Audit Mode is checked before Setup Mode on purpose: the UEFI spec says
// entering Audit Mode sets SetupMode=1 and clears the platform key, so an
// audited firmware is in Setup Mode by design. Reading Setup Mode first would
// lose that fact and call it "lapsed". The card keeps the distinction so its
// repair copy can say plainly that enrolling the platform key leaves Audit
// Mode for Deployed Mode.
function classify(v) {
  var values = v || {}
  if (!values.uefi) return "unsupported"
  if (values.secureBoot !== 0 && values.secureBoot !== 1) return "unknown"
  if (values.setupMode !== 0 && values.setupMode !== 1) return "unknown"
  if (values.auditMode === 1) return "audit"
  if (values.setupMode === 1) return "lapsed"
  if (values.secureBoot === 1) return "on"
  return "off"
}

// The state after the platform key is taken into account. Setup Mode with a
// key still present means this boot just enrolled it and the firmware leaves
// Setup Mode at the next boot (HP and ASUS firmware do this); it is not a
// dropped-key lapse. Some firmware reports the key until that boot, so the
// distinction has to come from the key, not from a marker the plugin cannot
// read. Audit Mode still wins, since entering it clears the key by design.
function stateFor(values, hasPlatformKey) {
  var state = classify(values)
  if (state === "lapsed" && hasPlatformKey === true) return "pending"
  return state
}

// Whether the state says anything about the firmware's own mode.
function known(state) {
  return state === "on" || state === "audit" || state === "lapsed" || state === "off"
}

// The firmware's mode, as a catalog suffix under "mode.".
function modeKey(v) {
  var values = v || {}
  if (values.auditMode === 1) return "audit"
  if (values.setupMode === 1) return "setup"
  if (values.secureBoot !== 1) return "off"
  return values.deployedMode === 1 ? "deployed" : "user"
}

// Firmware and DMI strings are untrusted: drop control characters that would
// break a line, collapse runs of whitespace, and cap the length before it
// reaches a label, a tooltip or a notification.
function cleanLabel(raw, limit) {
  var max = typeof limit === "number" && limit > 0 ? limit : LABEL_LIMIT
  var text = raw === null || raw === undefined ? "" : String(raw)
  text = text
    .replace(/[\u0000-\u001f\u007f-\u009f]/g, " ")
    .replace(/\s+/g, " ")
    .replace(/^\s+|\s+$/g, "")
  if (text.length <= max) return text
  return text.slice(0, max - 1).replace(/\s+$/, "") + "…"
}

// The last non-empty line of a command's output, for a failure message.
function lastLine(raw, limit) {
  var lines = (raw === null || raw === undefined ? "" : String(raw)).split("\n")
  for (var i = lines.length - 1; i >= 0; i--) {
    var line = cleanLabel(lines[i], limit)
    if (line) return line
  }
  return ""
}

// The bar and card glyph for a state; Nerd Font code points, so a preview
// draws the same icon the live state does.
function iconFor(state) {
  switch (state) {
  case "on": return "󰌾"
  case "audit": return "󰣮"
  case "pending": return "󰥿"
  case "lapsed": return "󰌿"
  case "off": return "󱙱"
  case "unconfigured": return "\u{F16B2}"
  default: return "󰣯"
  }
}

// The variables the given state would have, so a preview's details agree
// with the title above them.
function previewValues(state) {
  switch (state) {
  case "on": return ({ uefi: true, secureBoot: 1, setupMode: 0, auditMode: 0, deployedMode: 1 })
  // Audit Mode implies Setup Mode and a missing platform key, and SecureBoot
  // is 0 while the firmware is auditing (UEFI spec 32.3.3).
  case "audit": return ({ uefi: true, secureBoot: 0, setupMode: 1, auditMode: 1, deployedMode: 0 })
  case "lapsed": return ({ uefi: true, secureBoot: 0, setupMode: 1, auditMode: 0, deployedMode: 0 })
  case "off": return ({ uefi: true, secureBoot: 0, setupMode: 0, auditMode: 0, deployedMode: 0 })
  case "pending": return ({ uefi: true, secureBoot: 1, setupMode: 0, auditMode: 0, deployedMode: 1 })
  case "unconfigured": return ({ uefi: true, secureBoot: -1, setupMode: -1, auditMode: -1, deployedMode: -1 })
  case "unsupported": return ({ uefi: false, secureBoot: -1, setupMode: -1, auditMode: -1, deployedMode: -1 })
  default: return ({ uefi: true, secureBoot: -1, setupMode: -1, auditMode: -1, deployedMode: -1 })
  }
}

// The color role a state draws in; QML maps the name to a Commons.Color.
function stateColorName(state) {
  switch (state) {
  case "on": return "accent"
  case "audit":
  case "pending": return "warning"
  case "lapsed":
  case "off": return "urgent"
  case "unconfigured":
  default: return "muted"
  }
}

// The catalog key for the card's body line. A repair in flight and a reboot
// waiting outrank the state, since they describe what is happening now.
function bodyKey(repairing, secureState, outcome, hasPlatformKey) {
  if (repairing) return "repair.busy"
  if (secureState === "pending") return "body.pending"
  if (outcome === "done") return "repair.done"
  if (secureState === "off") return hasPlatformKey ? "body.off" : "body.off.noKeys"
  // Audit Mode clears the platform key, so that variant says the key is gone
  // and that re-enrolling it leaves Audit Mode.
  if (secureState === "audit") return hasPlatformKey ? "body.audit" : "body.audit.noKeys"
  return "body." + secureState
}

// Which buttons a state offers: the repair while the keys are missing and
// before it has succeeded, setup for every mode the firmware refuses to repair,
// and reboot while one is waiting. Audit Mode clears the platform key too, so
// it offers the same repair, labelled with the Audit Mode consequence.
function actionsFor(secureState, repairing, outcome) {
  var keysMissing = secureState === "lapsed" || secureState === "audit"
  var repair = keysMissing && !repairing && outcome !== "done"
  var setup = secureState === "off" || secureState === "unconfigured" || secureState === "unknown" || (keysMissing && outcome === "failed")
  var reboot = secureState === "pending"
  return { repair: repair, setup: setup, reboot: reboot }
}

// The catalog key for the repair action, its hint, or the polkit reason. Audit
// Mode gets its own copy because the enrollment leaves Audit Mode.
function repairKey(secureState, part) {
  return "repair." + part + (secureState === "audit" ? ".audit" : "")
}

// Whether the repair may start. It works from the raw firmware values and the
// per-variable read outcomes, never from a state string: the state can be a
// preview, and Setup Mode alone is not enough to write keys. A repair runs only
// on a UEFI firmware that really is in Setup Mode, whose audit state is
// verified, and whose platform key is verified absent. SecureBoot is
// deliberately not consulted: a lapsed machine can still report a stale 1, as
// classify's "lapsed even if a stale value says on" case pins.
//
// Audit Mode is repairable. Entering it clears the platform key and sets
// SetupMode=1, exactly the state a firmware change leaves behind on some
// machines (a Dell BIOS setting change, for one); refusing it left the owner
// with no way to re-enroll. Enrolling a key from Audit Mode is a spec-defined
// transition to Deployed Mode, so the card says so plainly rather than doing
// it silently.
//
// The audit state check is affirmative or verified: AuditMode=0 is a parsed
// reading that the firmware is not auditing, and AuditMode=1 is a parsed
// reading that it is. Older firmware has no AuditMode variable at all, and that
// is usable only when its read failed with FileNotFound (efiState.auditMode
// "notfound") - a firmware that provably lacks audit support. A missing,
// unreadable or invalid AuditMode is not "not auditing", and an unreadable
// variable must never authorize key enrollment.
//
// The platform key check is verified absence: pkState "absent" means the PK
// read failed with FileNotFound. A key that is present refuses, and so does one
// whose read failed (unreadable, unknown) or was never taken - "the key is not
// there" cannot be concluded from a failed read.
function mayRepair(values, efiState, pkState, rebootPending, repairing) {
  if (repairing || rebootPending) return false
  if (!values || values.uefi !== true) return false
  if (values.setupMode !== 1) return false
  var auditKnown = values.auditMode === 0 || values.auditMode === 1
  var noAuditSupport = values.auditMode === -1 && !!efiState && efiState.auditMode === "notfound"
  if (!auditKnown && !noAuditSupport) return false
  return pkState === "absent"
}

// What a finished repair reports. A dismissed or refused polkit prompt leaves
// exit 126 or 127 behind; anything else is a failure its output explains.
function outcomeFor(exitCode) {
  if (exitCode === 0) return "done"
  if (exitCode === 126) return "dismissed"
  if (exitCode === 127) return "denied"
  return "failed"
}

// Whether the repair marker names this boot, and so is still waiting for one.
function isMarkerPending(bootId, pendingText) {
  return bootId !== "" && String(pendingText || "").trim() === bootId
}

if (typeof module !== "undefined") {
  module.exports = {
    GUID, BOOT_STATE_PATH, LABEL_LIMIT, efivarPath, efiBool, bootStateValue, optedIn, shouldNotify,
    classify, stateFor, known, modeKey, cleanLabel, lastLine, iconFor, previewValues, stateColorName,
    bodyKey, actionsFor, repairKey, mayRepair, outcomeFor, isMarkerPending
  }
}
