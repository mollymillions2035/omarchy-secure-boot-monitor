.pragma library

// EFI global variable namespace (EFI_GLOBAL_VARIABLE).
var GUID = "8be4df61-93ca-11d2-aa0d-00e098032b8c"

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

// One of: unsupported, unknown, lapsed, on, audit, off.
//
// "lapsed" is the state a firmware visit leaves behind: the platform key is
// gone, so the firmware sits in Setup Mode and verifies nothing.
function classify(v) {
  var values = v || {}
  if (!values.uefi) return "unsupported"
  if (values.secureBoot !== 0 && values.secureBoot !== 1) return "unknown"
  if (values.setupMode !== 0 && values.setupMode !== 1) return "unknown"
  if (values.setupMode === 1) return "lapsed"
  if (values.secureBoot === 1) return values.auditMode === 1 ? "audit" : "on"
  return "off"
}

// Whether the state says anything about the firmware's own mode.
function known(state) {
  return state === "on" || state === "audit" || state === "lapsed" || state === "off"
}

// The firmware's mode, as a catalog suffix under "mode.".
function modeKey(v) {
  var values = v || {}
  if (values.setupMode === 1) return "setup"
  if (values.secureBoot !== 1) return "off"
  if (values.auditMode === 1) return "audit"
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

if (typeof module !== "undefined") {
  module.exports = { GUID, LABEL_LIMIT, efivarPath, efiBool, classify, known, modeKey, cleanLabel, lastLine }
}
