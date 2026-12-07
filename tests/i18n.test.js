// Integrity of the translation catalog: it must parse, its keys must be
// well-formed and unique, and every key the widget can ask for must exist --
// and nothing may sit in en.json unused. The consumers are scanned once:
// BarWidget.qml calls strings.t("...") both literally and with a dynamic
// suffix, Firmware.js returns catalog keys as plain strings (bodyKey, modeKey)
// and Status.qml only feeds it values.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")

const root = path.join(__dirname, "..")
const raw = fs.readFileSync(path.join(root, "i18n", "en.json"), "utf8")
const catalog = JSON.parse(raw)
const keys = Object.keys(catalog)
const keySet = new Set(keys)

const CONSUMERS = ["BarWidget.qml", "Firmware.js", "Status.qml"]
const sourceText = CONSUMERS
  .map((file) => fs.readFileSync(path.join(root, file), "utf8"))
  .join("\n")

// The states the widget can show, the modes the firmware reports, and the
// families the card assembles from a prefix plus a suffix.
const STATES = ["on", "audit", "lapsed", "off", "pending", "unknown", "unsupported", "unconfigured"]
const MODES = ["setup", "audit", "off", "deployed", "user"]

const TOOLTIP = STATES.map((state) => "tooltip." + state)
const TITLE = STATES.map((state) => "title." + state)
// bodyKey can add a noKeys variant when the platform key is gone: off, or the
// Audit Mode state that also clears it.
const BODY = STATES.map((state) => "body." + state).concat("body.off.noKeys", "body.audit.noKeys")
const MODE = MODES.map((mode) => "mode." + mode)
// repair.busy/done from bodyKey; dismissed/denied/failed from the outcome;
// hint/action/reason/failedHint from the card and the polkit prompt, with the
// Audit Mode variants saying the enrollment leaves Audit Mode.
const REPAIR = [
  "repair.busy", "repair.done", "repair.dismissed", "repair.denied",
  "repair.failed", "repair.failedHint", "repair.hint", "repair.reason", "repair.action",
  "repair.hint.audit", "repair.reason.audit", "repair.action.audit"
]
// notifyState is only armed for lapsed and off; the outcome alerts cover a
// finished or failed repair.
const NOTIFY = [
  "notify.lapsed.title", "notify.lapsed.body", "notify.off.title", "notify.off.body",
  "notify.fixed", "notify.fixedBody", "notify.repairFailed"
]
const LABELS = [
  "detail.mode", "detail.platformKey", "detail.firmware",
  "key.present", "key.absent", "setup.action", "check.action", "reboot.action"
]

// strings.t("...") literals across the consumers. A trailing dot means the call
// concatenates a dynamic suffix (strings.t("mode." + shownModeKey)); those are
// covered by the families above, not as catalog keys of their own.
function scanLiterals(text) {
  const found = new Set()
  const prefixes = new Set()
  const re = /strings\.t\(\s*"([^"]+)"/g
  let match
  while ((match = re.exec(text)) !== null) {
    if (match[1].endsWith(".")) prefixes.add(match[1])
    else found.add(match[1])
  }
  return { found, prefixes }
}

const { found: LITERAL, prefixes: PREFIXES } = scanLiterals(sourceText)
const DYNAMIC_PREFIXES = new Set(["tooltip.", "title.", "body.", "mode.", "repair.", "notify."])

// Everything the source can ask the catalog for.
const ACCOUNTED = new Set([
  ...LITERAL, ...TOOLTIP, ...TITLE, ...BODY, ...MODE, ...REPAIR, ...NOTIFY, ...LABELS
])

// JSON.parse resolves duplicate members before any reviver runs (last wins), so
// the reviver only records what the parser exposes -- it cannot see duplicates.
// It still proves the map is flat: a nested object would add names the flat key
// scan would miss.
const revived = new Set()
JSON.parse(raw, (name, value) => {
  if (name !== "") revived.add(name)
  return value
})

// Count member names in the raw text at brace depth 1, which is where a flat
// catalog keeps them. This is the only way to see a key that was written twice.
function rawMemberNames(text) {
  const names = []
  let depth = 0
  for (let i = 0; i < text.length; i++) {
    const char = text[i]
    if (char === '"') {
      let end = i + 1
      while (end < text.length && text[end] !== '"') end += text[end] === "\\" ? 2 : 1
      if (depth === 1) {
        let next = end + 1
        while (next < text.length && /\s/.test(text[next])) next++
        if (text[next] === ":") names.push(JSON.parse(text.slice(i, end + 1)))
      }
      i = end
      continue
    }
    if (char === "{" || char === "[") depth++
    else if (char === "}" || char === "]") depth--
  }
  return names
}

function family(prefix) {
  return keys.filter((key) => key.startsWith(prefix + "."))
}

function sameSet(actual, expected, label) {
  assert.deepEqual([...actual].sort(), [...expected].sort(), label)
}

test("en.json parses as a flat map of non-empty strings", () => {
  assert.equal(typeof catalog, "object")
  assert.ok(keys.length > 0, "the catalog is empty")
  for (const key of keys) {
    assert.equal(typeof catalog[key], "string", key + " must map to a string")
    assert.ok(catalog[key].trim() !== "", key + " must not be empty")
  }
})

test("every key is a dotted, lowercase-ish identifier", () => {
  const bad = keys.filter((key) => !/^[a-z][a-zA-Z0-9.]*\.[a-zA-Z0-9.]+$/.test(key))
  assert.deepEqual(bad, [], "keys that do not look like family.member")
})

test("en.json has no duplicate keys", () => {
  const names = rawMemberNames(raw)
  assert.equal(revived.size, keys.length, "en.json is not flat: " + revived.size + " members for " + keys.length + " keys")
  assert.equal(names.length, keys.length, "the raw scan found " + names.length + " members for " + keys.length + " keys")
  const duplicates = names.filter((name, index) => names.indexOf(name) !== index)
  assert.deepEqual(duplicates, [], "keys written more than once")
})

test("every literal strings.t key exists in the catalog", () => {
  assert.ok(LITERAL.size > 0, "the scan found no strings.t literals")
  const missing = [...LITERAL].filter((key) => !keySet.has(key)).sort()
  assert.deepEqual(missing, [], "referenced but absent")
})

test("every dynamic prefix is a known family", () => {
  assert.ok(PREFIXES.size > 0, "the scan found no dynamic strings.t prefixes")
  const unknown = [...PREFIXES].filter((prefix) => !DYNAMIC_PREFIXES.has(prefix)).sort()
  assert.deepEqual(unknown, [], "unexpected concatenated family")
})

test("tooltip, title and body cover every state", () => {
  for (const state of STATES) {
    assert.ok(keySet.has("tooltip." + state), "tooltip." + state)
    assert.ok(keySet.has("title." + state), "title." + state)
    assert.ok(keySet.has("body." + state), "body." + state)
  }
  sameSet(family("tooltip"), TOOLTIP, "tooltip family")
  sameSet(family("title"), TITLE, "title family")
  // body.off has a no-keys variant; nothing else in these families is extra.
  sameSet(family("body"), BODY, "body family")
})

test("mode covers every modeKey result", () => {
  for (const mode of MODES) assert.ok(keySet.has("mode." + mode), "mode." + mode)
  sameSet(family("mode"), MODE, "mode family")
})

test("repair covers every outcome, hint and action the card shows", () => {
  for (const key of REPAIR) assert.ok(keySet.has(key), key)
  sameSet(family("repair"), REPAIR, "repair family")
})

test("notify covers the alerted states and repair outcomes", () => {
  for (const key of NOTIFY) assert.ok(keySet.has(key), key)
  sameSet(family("notify"), NOTIFY, "notify family")
})

test("detail, key and action labels are present", () => {
  for (const key of LABELS) assert.ok(keySet.has(key), key)
  sameSet(family("detail"), ["detail.mode", "detail.platformKey", "detail.firmware"], "detail family")
  sameSet(family("key"), ["key.present", "key.absent"], "key family")
})

test("Firmware's key builders only produce keys the catalog has", () => {
  // Firmware.js is a QML library: drop the pragma and evaluate it with a
  // CommonJS module in scope, the same way firmware.test.js does.
  const module = { exports: {} }
  new Function("module", "exports",
    fs.readFileSync(path.join(root, "Firmware.js"), "utf8").replace(/^\.pragma library\n/, "")
  )(module, module.exports)
  const Firmware = module.exports

  for (const state of STATES) {
    for (const repairing of [false, true]) {
      for (const outcome of ["", "done", "dismissed", "denied", "failed"]) {
        for (const hasPlatformKey of [false, true]) {
          const key = Firmware.bodyKey(repairing, state, outcome, hasPlatformKey)
          assert.ok(keySet.has(key), "bodyKey(" + [repairing, state, outcome, hasPlatformKey].join(", ") + ") -> " + key)
        }
      }
    }
  }

  for (const setupMode of [0, 1]) {
    for (const secureBoot of [0, 1]) {
      for (const auditMode of [0, 1]) {
        for (const deployedMode of [0, 1]) {
          const key = "mode." + Firmware.modeKey({ setupMode, secureBoot, auditMode, deployedMode })
          assert.ok(keySet.has(key), "modeKey -> " + key)
        }
      }
    }
  }

  // The repair action, hint and polkit reason for both missing-key states.
  for (const state of ["lapsed", "audit"]) {
    for (const part of ["action", "hint", "reason"]) {
      const key = Firmware.repairKey(state, part)
      assert.ok(keySet.has(key), "repairKey(" + state + ", " + part + ") -> " + key)
    }
  }
})

test("every catalog key is accounted for by the source", () => {
  const orphans = keys.filter((key) => !ACCOUNTED.has(key)).sort()
  assert.deepEqual(orphans, [], "catalog keys nothing references")
})
