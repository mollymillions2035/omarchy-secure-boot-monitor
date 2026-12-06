# Omarchy Secure Boot Monitor

A bar widget for the Omarchy shell that shows UEFI Secure Boot state from
efivarfs, alerts when the firmware stops enforcing it, and re-enrols the
Omarchy keys when a firmware setting change drops them.

## States

| State | Glyph | Meaning |
| --- | --- | --- |
| `on` | lock | Secure Boot is enforcing. |
| `audit` | lock-alert | Signatures are checked but unsigned images are not blocked. |
| `lapsed` | open lock (red) | Platform key is gone; the firmware is in Setup Mode. |
| `off` | lock-off (red) | Secure Boot is disabled. |
| `pending` | lock-clock (yellow) | Keys were just enrolled; a reboot is needed to finish. |
| `unknown` | lock-question (dim) | The firmware variables could not be read. |
| `unsupported` | lock-question (dim) | This boot did not come through UEFI. |

Clicking the widget opens a card with the firmware mode, platform key and
firmware version. In Setup Mode it offers **Re-enroll Omarchy keys**, which
runs the same command as Omarchy's tooling:

```sh
pkexec omarchy-boot-secure enable --yes
```

with a polkit prompt labelled for the firmware-change case. In the `pending`
state it offers **Reboot now**, which runs `omarchy-system reboot` — the same
action as System → Reboot in the Omarchy menu.

## Alerts

- One critical notification per boot when Secure Boot is dropped or off.
- A normal notification when keys are enrolled, a critical one if the repair
  fails.
- Alerts are sent as transient notifications: Omarchy does not persist them, so
  they are never restored after a reboot and are not recorded in history. The
  bar icon is the durable indicator.
- When the firmware is healthy at startup, any alert left by an older build is
  dismissed, so a fixed problem does not keep reappearing.
- In Omarchy, left-clicking a notification activates it; right-click dismisses
  it.

## Layout

```
BarWidget.qml   bar widget, card, repair and notification flow
Status.qml      efivarfs reader (SecureBoot, SetupMode, AuditMode, DeployedMode, PK)
Firmware.js     pure parsing/classifying helpers
i18n/en.json    strings
tests/          node --test coverage for Firmware.js
```

## Install

The repository is source only; the shell runs a copy under
`~/.config/omarchy/plugins`, so nothing here is read at runtime. Install or
update with:

```sh
./install.sh
omarchy restart shell
```

First-time placement, if the widget is not on the bar yet:

```sh
omarchy plugin enable user.secure-boot-monitor
omarchy bar put user.secure-boot-monitor --section right   # or wherever it should sit
```

Check and test after changes:

```sh
omarchy plugin validate ~/Work/omarchy-secure-boot-monitor
node --test ~/Work/omarchy-secure-boot-monitor/tests/
omarchy agent look plugin ~/Work/omarchy-secure-boot-monitor --set previewState=lapsed
```

Edits in this repository do not affect the running widget until `./install.sh`
copies them over and the shell restarts.

## Notes

- The `pending` marker is written to `~/.local/state/omarchy/secure-boot-repair-pending`
  for the current boot ID only; the next boot ignores it. It is set for repairs
  made through the widget. A repair run in a terminal leaves only
  `omarchy-boot-secure`'s own root-only marker, which the widget cannot read.
- Omarchy bar widgets can be dragged off the bar (4 px starts a drag, releasing
  past the edge removes it). If the icon disappears, put it back with
  `omarchy bar put user.secure-boot-monitor --section right`.
