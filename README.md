# Secure Boot Monitor

A bar widget for the Omarchy shell that watches UEFI Secure Boot, alerts when
the firmware stops enforcing it, and re-enrolls the Omarchy keys when a BIOS
update or settings change drops the platform key.

<p align="center"><img src="preview.png" width="440" alt="The Secure Boot Monitor card when the platform key is missing"></p>

## Requirements

- Omarchy 4.6 or newer, running the Omarchy shell on a UEFI system. This
  plugin uses Omarchy's Secure Boot management — `omarchy-boot-sync`,
  `omarchy-boot-secure`, and the boot store — which arrived in 4.6.
- `efivarfs` mounted at `/sys/firmware/efi/efivars` (the default on UEFI
  boots). On a legacy BIOS boot the widget shows an unsupported state instead
  of failing.
- `omarchy-boot-secure` and `pkexec` with Omarchy's polkit agent, both part of
  a normal Omarchy install. They are used only when you press **Re-enroll**.
- Omarchy's boot store at `/var/lib/omarchy/boot/state`, world-readable, which
  records whether Secure Boot was enabled through Omarchy. Without that
  record the widget stays in its muted "not set up" state.

No extra packages, background service, network access, or telemetry.

## Install

```sh
omarchy plugin add https://github.com/mollymillions2035/omarchy-secure-boot-monitor.git --enable
```

If the widget does not appear on the bar, place it yourself:

```sh
omarchy bar put io.github.mollymillions2035.secure-boot-monitor --section right
```

## Usage

The bar icon shows the current state:

| State | Icon | Meaning |
| --- | --- | --- |
| `on` | closed lock | Secure Boot is enforcing. |
| `audit` | lock with alert | Signatures are checked, but unsigned images are not blocked. If the platform key is missing, the card offers to re-enroll it. |
| `lapsed` | open lock, red | The platform key is gone and the firmware is in Setup Mode. |
| `off` | lock off, red | Secure Boot is disabled. |
| `pending` | lock with clock, yellow | Keys were just enrolled; reboot to finish. |
| `unknown` | lock with question | The firmware variables could not be read. |
| `unsupported` | lock with question | This boot did not come through UEFI. |
| `unconfigured` | lock with plus, muted | Secure Boot has not been set up through Omarchy. |

Click the icon for a card with the firmware mode, platform key, and firmware
version. Right-click checks the firmware again.

The widget only monitors a machine Omarchy has opted in to. It reads
`/var/lib/omarchy/boot/state`, where Omarchy records `secure_boot=enabled`
when its setup runs and `secure_boot=off` after a deliberate disable. A fresh
install has no `secure_boot` line: the widget shows the muted lock-with-plus,
its card offers **Open Secure Boot setup**, and it reads neither the platform
key nor Setup Mode until the line appears. Enabling Secure Boot later wakes it
without a shell restart.

When the platform key is gone, the card offers **Re-enroll Omarchy keys**,
which runs the same command as Omarchy's own tooling behind a polkit prompt:

```sh
pkexec omarchy-boot-secure enable --yes
```

Audit Mode also clears the platform key and sets Setup Mode, and some firmware
(such as Dell's after a settings change) leaves a machine there. The card then
offers **Leave Audit Mode and re-enroll keys**, which does the same enrollment
and says plainly that entering a platform key moves the firmware to Deployed
Mode.

The icon then turns into the yellow lock-with-clock and the card offers
**Reboot now**, which runs `omarchy-system reboot` — the same action as
System → Reboot in the Omarchy menu.

Repair is manual by design. The widget alerts when Secure Boot lapses, but
it never re-enrolls keys or reboots on its own: writing firmware keys only
happens when you press **Re-enroll**, behind an explicit password prompt,
and the reboot only happens when you press **Reboot now**.

Enabling Secure Boot on a fresh install is Omarchy's own process, not this
plugin's: run `omarchy-boot-secure enable` (see Omarchy's documentation), or
use **Open Secure Boot setup** from the unconfigured card. The widget watches
the result and re-enrolls the keys if a later firmware change drops them; it
does not set Secure Boot up from scratch.

## Alerts

- One critical notification per boot when Secure Boot lapses or is off while
  Omarchy records it as enabled.
- No critical notification after a deliberate disable through Omarchy
  (`secure_boot=off`): the bar and card still show it is off, but the choice
  was yours.
- A normal notification when a repair succeeds, a critical one if it fails.
- Alerts are transient, so Omarchy never restores them after a reboot or adds
  them to notification history. The bar icon remains the durable indicator.
- Left-clicking a notification activates it; right-click dismisses it.

## Removal

```sh
omarchy plugin remove io.github.mollymillions2035.secure-boot-monitor
```

That removes the plugin and its bar entry. The three tiny state files under
`~/.local/state/omarchy/` (`secure-boot-notified`, `secure-boot-notify.lock`,
and `secure-boot-repair-pending`) can be deleted afterwards; they are recreated
only if the plugin is installed again.

## Development

The repository is the source of truth. The installed plugin is a separate git
clone under `~/.config/omarchy/plugins/`, so it never reads a working checkout.

### Fork and branch

Fork the repository on GitHub and clone your fork:

```sh
gh repo fork mollymillions2035/omarchy-secure-boot-monitor --clone
cd omarchy-secure-boot-monitor
git remote add upstream https://github.com/mollymillions2035/omarchy-secure-boot-monitor.git
git switch -c fix/short-description
```

Commit the change, run the checks below, then push the branch and open a pull
request against `main`:

```sh
git push -u origin fix/short-description
gh pr create --repo mollymillions2035/omarchy-secure-boot-monitor --base main
```

If you have write access to the repository, you can push a branch there
instead of to a fork; the pull request is the same. While the repository is
private, only accounts with access can fork it.

Keep a fork current with:

```sh
gh repo sync <your-name>/omarchy-secure-boot-monitor \
  --source mollymillions2035/omarchy-secure-boot-monitor
```

### Test your branch

The plugin id is fixed, so only one copy can be installed at a time. To run
your fork instead of the upstream plugin:

```sh
omarchy plugin remove io.github.mollymillions2035.secure-boot-monitor
omarchy plugin add https://github.com/<your-name>/omarchy-secure-boot-monitor.git --enable
omarchy restart shell
```

`omarchy plugin update io.github.mollymillions2035.secure-boot-monitor` follows
the repository the installed clone came from, so it keeps tracking your fork
until you remove it and add the upstream URL again.

For a quick uncommitted experiment, edit the installed clone directly and
restart the shell. Discard those edits with `git -C <plugin-dir> checkout -- .`
before updating again.

Checks:

```sh
node --test tests/        # parser and state classification tests
omarchy plugin validate .
qmllint -I "$OMARCHY_PATH/shell" ./*.qml
```

`tests/vm/run.sh` runs that local tier, then the VM tier against the Omarchy
test VM; see [Testing](#testing), `tests/vm/`, and the test harness's own README.
Pass `--local` or `--vm` to run one tier only.

Layout:

```
BarWidget.qml   bar widget, card, repair and notification flow
Status.qml      efivarfs, DMI and Omarchy boot-store reader
Firmware.js     pure parsing and classification helpers
i18n/en.json    strings
tests/          node --test suites for Firmware.js, the widget logic, the
                embedded shell payloads, and manifest/i18n integrity, plus
                tests/vm/ scripts that drive an Omarchy test VM
```

## Testing

Three tiers, cheapest first. `tests/vm/run.sh` runs the node tier and then the
VM tier; `--local` and `--vm` run one of them.

### Node tests

`node --test tests/*.test.js`, no dependencies beyond node:

- `tests/firmware.test.js` — efivar byte layout, state classification, and the
  labels that reach the bar and card.
- `tests/widget-logic.test.js` — glyphs, preview variables, the card's body key
  and buttons, and the repair guards.
- `tests/i18n.test.js` — the catalog parses, its keys are unique, every key the
  QML can ask for exists, and nothing in `en.json` goes unused.
- `tests/manifest.test.js` — the manifest is loadable, its id matches
  `BarWidget.qml` and this README, and `omarchy plugin validate` passes when
  omarchy is installed.
- `tests/shell-payloads.test.js` — the bash payloads are lifted out of
  `BarWidget.qml` and run against fake omarchy binaries.

CI runs this tier on Node 26, the major Omarchy ships in
`omarchy-base.packages`; the qmllint job is informational only.

### Render tests

`omarchy agent look plugin` renders the widget offscreen for each state.
`tests/golden/` holds guest-rendered goldens and `tests/vm/preview-states.sh`
compares them pixel-wise with `tests/vm/compare-image.sh`;
`tests/vm/preview-states.sh --update-goldens` regenerates them. The goldens must
be rendered in the guest: fonts, theme, and scale come from there.

### VM tier

`tests/vm/` scripts drive a real Omarchy VM, in this order:

- `install-plugin.sh` — copy the checkout, `plugin add --enable`, restart the
  shell, and verify the widget instantiates normally and with
  `previewState=lapsed`.
- `lifecycle.sh` — remove, re-add, restart, render, check that update tracks the
  checkout, and validate.
- `preview-states.sh` — render all eight states and compare them to the goldens.
- `firmware-states.sh` — flip real Secure Boot states in the guest, and
  drive the boot-store activation cases (no `secure_boot` line, deliberate
  `off`). Destructive and snapshot-protected; `firmware-states-manual.md`
  covers what cannot be scripted, like the firmware's own setup screens.

The scripts expect the `omarchy_testing` harness from its own README and an
already running VM; they never start or stop it. Set `VM_DIR` if the harness is
not at the default path. They share one VM, so run them one at a time —
`run.sh` always does.

## Notes

- The pending-reboot marker records the current boot ID, so it clears itself
  on the next boot. It is set for repairs made through the widget; a repair
  run in a terminal leaves only `omarchy-boot-secure`'s root-only marker,
  which the widget cannot read.
- Omarchy bar widgets can be dragged off the bar. If the icon disappears, put
  it back with `omarchy bar put ...` above.

## Credits

Inspired by [azterisk.boot](https://plugins.omarchy.org/plugin.html?id=azterisk.boot),
but I wanted a simpler plugin: one that just monitors Secure Boot and
re-enrolls the keys when they are dropped.

## License

MIT. See [LICENSE](LICENSE).
