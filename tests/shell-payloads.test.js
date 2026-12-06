// Covers the bash payloads BarWidget.qml hands to Quickshell's Process
// elements. Each command array is lifted out of the QML source and run under
// real bash with fake omarchy binaries on PATH, so what is tested is the shell
// the widget ships rather than a hand-copied approximation. The extractor only
// evaluates plain string literals joined with `+`; any other shape fails the
// test with a message pointing at the element, so a QML edit that changes the
// shape is caught instead of silently skipped.
const test = require("node:test")
const { before } = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const os = require("node:os")
const path = require("node:path")
const { spawn, spawnSync } = require("node:child_process")

const root = path.join(__dirname, "..")
const widget = fs.readFileSync(path.join(root, "BarWidget.qml"), "utf8")

// A JS string expression made only of quoted literals joined by `+`. This is
// the only thing the extractor will hand to `new Function`.
const STRING_LITERAL = /^(?:'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*")(?:\s*\+\s*(?:'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"))*$/

const isLiteral = (expr) => STRING_LITERAL.test(expr.trim())

function snippet(text, limit = 160) {
  const flat = text.replace(/\s+/g, " ").trim()
  return flat.length > limit ? flat.slice(0, limit) + "…" : flat
}

function fail(message) {
  throw new Error("BarWidget.qml payload extraction: " + message)
}

function escapeRegExp(text) {
  return text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
}

// The body of `function name(...)`, up to the next function declaration. Every
// handler here is a small top-level function, so this is enough to keep a
// search from wandering into the next handler that uses the same Process id.
function functionText(source, name) {
  const start = new RegExp("function\\s+" + escapeRegExp(name) + "\\s*\\(").exec(source)
  if (!start) fail("no function " + name + "() in the file")
  const rest = source.slice(start.index + start[0].length)
  const next = /\n\s*function\s+[A-Za-z_$][\w$]*\s*\(/.exec(rest)
  return next ? rest.slice(0, next.index) : rest
}

// The text between `name = [` and its matching `]`, respecting quoted strings
// and nesting, so a `]` or `,` inside a string or a call cannot end the array.
function arrayText(source, name, where) {
  const open = new RegExp(escapeRegExp(name) + "\\s*=\\s*\\[").exec(source)
  if (!open) fail("no " + name + " = [ ... ] inside " + where)
  const from = open.index + open[0].length
  let depth = 1
  let quote = null
  for (let i = from; i < source.length; i++) {
    const c = source[i]
    if (quote) {
      if (c === "\\") i++
      else if (c === quote) quote = null
      continue
    }
    if (c === "'" || c === '"') quote = c
    else if (c === "[") depth++
    else if (c === "]" && --depth === 0) return source.slice(from, i)
  }
  fail("unterminated " + name + " array inside " + where)
}

// Split an array body on top-level commas, keeping each element's source text.
function splitElements(text) {
  const parts = []
  let depth = 0
  let quote = null
  let start = 0
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (quote) {
      if (c === "\\") i++
      else if (c === quote) quote = null
      continue
    }
    if (c === "'" || c === '"') quote = c
    else if (c === "(" || c === "[") depth++
    else if (c === ")" || c === "]") depth--
    else if (c === "," && depth === 0) {
      parts.push(text.slice(start, i))
      start = i + 1
    }
  }
  const tail = text.slice(start)
  if (tail.trim() !== "") parts.push(tail)
  return parts.map((part) => part.trim())
}

function evalLiteral(expr) {
  const text = expr.trim()
  if (!isLiteral(text)) fail("refusing to evaluate a non-literal expression: " + snippet(text))
  // Safe by construction: the regex above admits only quoted strings and `+`.
  return new Function("return (" + text + ")")()
}

// Pull `arrayName = [ ... ]` out of `functionName()` and return the pieces,
// with `value` set for elements that are plain string literals.
function extractCommand(source, functionName, arrayName) {
  const body = functionText(source, functionName)
  const elements = splitElements(arrayText(body, arrayName, functionName + "()")).map((raw, index) => ({
    index,
    raw,
    value: isLiteral(raw) ? evalLiteral(raw) : null
  }))
  if (elements.length < 4)
    fail("expected at least four elements in " + arrayName + ", found " + elements.length)
  for (const [index, expected] of [[0, "bash"], [1, "-c"]])
    if (elements[index].value !== expected)
      fail(arrayName + "[" + index + "] should be \"" + expected + "\", found " + snippet(elements[index].raw))
  if (elements[2].value === null)
    fail("the script in " + arrayName + " is not a plain string literal expression, so its shell cannot be extracted: " + snippet(elements[2].raw))
  return {
    function: functionName,
    array: arrayName,
    elements,
    script: elements[2].value,
    name: elements[3].value
  }
}

// A quoted JS string literal's value, for scraping icons out of a ternary.
function quotedStrings(expr) {
  return (expr.match(/"(?:\\.|[^"\\])*"/g) || []).map(evalLiteral)
}

const NOTIFY = extractCommand(widget, "notifyState", "notify.command")
const PENDING = extractCommand(widget, "markRebootPending", "markPending.command")
const DISMISS = extractCommand(widget, "dismissStaleAlerts", "dismiss.command")
const REPAIR = extractCommand(widget, "repairKeys", "repair.command")

// The icons at the end of the state check. Its comparison value ("lapsed") is
// quoted too, so take the last two strings: the true and false branches.
const NOTIFY_ICONS = quotedStrings(NOTIFY.elements[NOTIFY.elements.length - 1].raw).slice(-2)

// Per test: temp dir, bin/ for fakes, env that keeps all state inside it.
function workspace(t) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "secure-boot-payload-"))
  t.after(() => fs.rmSync(tmp, { recursive: true, force: true }))
  const bin = path.join(tmp, "bin")
  fs.mkdirSync(bin)
  const env = {
    ...process.env,
    PATH: bin + path.delimiter + (process.env.PATH || ""),
    HOME: tmp,
    XDG_STATE_HOME: tmp,
    FAKE_LOG: path.join(tmp, "calls.log")
  }
  return { tmp, bin, env, log: env.FAKE_LOG, stateDir: path.join(tmp, "omarchy") }
}

// Fake binary that records argv one element per line, 1-based like `$1`, with
// a bare -- ending each call. Test arguments never contain newlines or --.
const RECORD_CALL = [
  "{",
  "  i=1",
  '  for arg in "$@"; do printf \'%s=%s\\n\' "$i" "$arg"; i=$((i + 1)); done',
  '  printf \'%s\\n\' "--"',
  '} >> "$FAKE_LOG"',
  'exit "${FAKE_EXIT:-0}"'
].join("\n")

function fakeBinary(bin, name, body = RECORD_CALL) {
  const file = path.join(bin, name)
  fs.writeFileSync(file, "#!/usr/bin/env bash\n" + body + "\n")
  fs.chmodSync(file, 0o755)
  return file
}

function parseCalls(log) {
  if (!fs.existsSync(log)) return []
  const calls = []
  let current = null
  for (const line of fs.readFileSync(log, "utf8").split("\n")) {
    if (line === "") continue
    if (line === "--") {
      if (current) calls.push(current)
      current = null
      continue
    }
    const eq = line.indexOf("=")
    if (eq < 0) continue
    if (!current) current = []
    current.push(line.slice(eq + 1))
  }
  if (current) calls.push(current)
  return calls
}

// Run a payload the way Quickshell does: bash -c <script> <name> <args...>.
function run(payload, args, env) {
  const result = spawnSync("bash", ["-c", payload.script, payload.name || "payload", ...args], {
    env,
    encoding: "utf8",
    timeout: 15000
  })
  assert.equal(result.error, undefined, result.error && result.error.message)
  return result
}

let bootId = ""
try {
  bootId = fs.readFileSync("/proc/sys/kernel/random/boot_id", "utf8").trim()
} catch {
  bootId = ""
}

let hasFlock = false
before(() => {
  hasFlock = spawnSync("bash", ["-c", "command -v flock"], { encoding: "utf8" }).status === 0
})

test("all four command arrays are bash -c with a real script", () => {
  for (const payload of [NOTIFY, PENDING, DISMISS, REPAIR]) {
    assert.equal(payload.elements[0].value, "bash", payload.array)
    assert.equal(payload.elements[1].value, "-c", payload.array)
    assert.ok(payload.script.length > 20, payload.array + " script looks empty")
    assert.equal(payload.name, payload.name.trim(), payload.array + " argv[3] must not be padded")
  }
})

test("the extractor refuses elements that are not plain string concatenation", () => {
  const hostile = [
    "function broken() {",
    "  cmd.command = [",
    '    "bash", "-c",',
    "    'echo hello' + process.exit(1),",
    '    "broken"',
    "  ]",
    "}"
  ].join("\n")
  assert.throws(
    () => extractCommand(hostile, "broken", "cmd.command"),
    /is not a plain string literal expression/
  )
  // A template literal is not a single-quoted concatenation either.
  const ticked = hostile.replace("'echo hello' + process.exit(1)", "`echo hello`")
  assert.throws(() => extractCommand(ticked, "broken", "cmd.command"), /is not a plain string literal expression/)
})

// --- notifyState ---------------------------------------------------------

test("notify payload sends one alert per boot and dedupes on the marker", (t) => {
  if (bootId === "") return t.skip("no /proc/sys/kernel/random/boot_id on this host")
  const w = workspace(t)
  fakeBinary(w.bin, "omarchy-notification-send")
  const args = ["Secure Boot", "Keys are gone", NOTIFY_ICONS[0]]
  const marker = path.join(w.stateDir, "secure-boot-notified")

  let result = run(NOTIFY, args, w.env)
  assert.equal(result.status, 0, result.stderr)
  assert.equal(parseCalls(w.log).length, 1)
  assert.equal(fs.readFileSync(marker, "utf8"), bootId)

  // Same marker, same boot: the second widget on a second monitor stays quiet.
  result = run(NOTIFY, args, w.env)
  assert.equal(result.status, 0, result.stderr)
  assert.equal(parseCalls(w.log).length, 1)
  assert.equal(fs.readFileSync(marker, "utf8"), bootId)

  // A marker for an older boot is stale, so the alert is allowed again.
  fs.rmSync(marker)
  result = run(NOTIFY, args, w.env)
  assert.equal(result.status, 0, result.stderr)
  assert.equal(parseCalls(w.log).length, 2)
  assert.equal(fs.readFileSync(marker, "utf8"), bootId)
})

test("notify payload passes the array's title, body and icon to the sender", (t) => {
  const w = workspace(t)
  fakeBinary(w.bin, "omarchy-notification-send")
  const title = "Secure Boot lapsed"
  const body = "Platform keys are missing"
  const icon = NOTIFY_ICONS[0]
  const result = run(NOTIFY, [title, body, icon], w.env)
  assert.equal(result.status, 0, result.stderr)
  const calls = parseCalls(w.log)
  assert.equal(calls.length, 1)
  // $1 and $2 are the last two arguments; $3 is the icon.
  assert.deepEqual(calls[0], [
    "--app-name", "Secure Boot Monitor", "-g", icon,
    "-u", "critical", "--transient", title, body
  ])
})

test("notify payload yields to another instance holding the lock", (t) => {
  if (!hasFlock) return t.skip("flock is not installed")
  const w = workspace(t)
  fakeBinary(w.bin, "omarchy-notification-send")
  fs.mkdirSync(w.stateDir, { recursive: true })
  const lock = path.join(w.stateDir, "secure-boot-notify.lock")
  fs.writeFileSync(lock, "")

  // Hold fd 9 on the lock file; `read` keeps this bash alive until stdin ends.
  const holder = spawn("bash", [
    "-c",
    'exec 9>"$1" || exit 1\nflock 9 || exit 1\nprintf ready\nread -r _',
    "lock-holder", lock
  ], { stdio: ["pipe", "pipe", "ignore"] })
  t.after(() => {
    holder.stdin.end()
    holder.kill("SIGKILL")
  })

  // Wait until the lock is held: an independent, non-blocking flock must fail.
  const deadline = Date.now() + 3000
  let held = false
  while (Date.now() < deadline) {
    held = spawnSync("flock", ["-n", lock, "-c", "true"]).status !== 0
    if (held) break
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 25)
  }
  assert.ok(held, "the helper never acquired the lock")

  const result = run(NOTIFY, ["Secure Boot", "Body", NOTIFY_ICONS[0]], w.env)
  assert.equal(result.status, 0, result.stderr)
  assert.equal(parseCalls(w.log).length, 0)
  assert.equal(fs.existsSync(path.join(w.stateDir, "secure-boot-notified")), false)
})

test("notify payload maps the array's last element to the script's $3 icon", () => {
  assert.equal(NOTIFY.elements.length, 7)
  assert.equal(NOTIFY.elements[3].value, "secure-boot-notify")
  // Title, body and icon are QML expressions, not literals.
  assert.equal(NOTIFY.elements[4].value, null)
  assert.equal(NOTIFY.elements[5].value, null)
  assert.equal(NOTIFY.elements[6].value, null)
  assert.equal(NOTIFY_ICONS.length, 2)
  assert.match(NOTIFY.script, /-g "\$3"/)
})

// --- markRebootPending ---------------------------------------------------

test("markRebootPending creates the state dir and writes the boot id verbatim", (t) => {
  const w = workspace(t)
  // Nested and absent, to prove `mkdir -p`.
  const dir = path.join(w.tmp, "deep", "state", "omarchy")
  const file = path.join(dir, "secure-boot-repair-pending")
  const first = "11111111-2222-3333-4444-555555555555"
  let result = run(PENDING, [dir, first], w.env)
  assert.equal(result.status, 0, result.stderr)
  assert.equal(fs.readFileSync(file, "utf8"), first, "printf %s must not add a newline")

  // A newer boot id replaces the old marker.
  result = run(PENDING, [dir, "boot-two"], w.env)
  assert.equal(result.status, 0, result.stderr)
  assert.equal(fs.readFileSync(file, "utf8"), "boot-two")
})

// --- dismissStaleAlerts --------------------------------------------------

test("dismissStaleAlerts dismisses both titles and ignores failures", (t) => {
  const w = workspace(t)
  fakeBinary(w.bin, "omarchy")
  const lapsed = "Secure Boot lapsed"
  const off = "Secure Boot off"
  let result = run(DISMISS, [lapsed, off], w.env)
  assert.equal(result.status, 0, result.stderr)

  const calls = parseCalls(w.log)
  assert.equal(calls.length, 2)
  // The fake sees $1=notification, $2=dismiss, $3=<title>.
  assert.deepEqual(calls[0], ["notification", "dismiss", lapsed])
  assert.deepEqual(calls[1], ["notification", "dismiss", off])

  // A daemon that says no must not fail the payload: both calls are || true.
  fs.rmSync(w.log)
  result = run(DISMISS, [lapsed, off], { ...w.env, FAKE_EXIT: "1" })
  assert.equal(result.status, 0, result.stderr)
  assert.equal(parseCalls(w.log).length, 2)
})

// --- repairKeys (static) -------------------------------------------------

test("repairKeys names the polkit prompt and then runs pkexec", () => {
  const expectIndex = REPAIR.script.indexOf('omarchy-shell -q omarchy.polkit expect "omarchy-boot-secure enable --yes"')
  const pkexecIndex = REPAIR.script.indexOf("exec pkexec omarchy-boot-secure enable --yes")
  assert.ok(expectIndex >= 0, "the polkit agent must be told what the prompt is for")
  assert.ok(pkexecIndex >= 0, "pkexec must run the enrollment")
  assert.ok(expectIndex < pkexecIndex, "the prompt must be named before pkexec runs")
  // What pkexec and the polkit agent see as the action name.
  assert.match(REPAIR.elements[3].value, /^secure-boot-repair$/)
})
