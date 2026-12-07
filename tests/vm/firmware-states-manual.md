# Manual firmware-state checks

`tests/vm/firmware-states.sh` covers every state it can reach without a GUI:
ON, LAPSED, OFF (all from real firmware variables), the one-alert-per-boot
marker, the pending marker's self-clearing reboot, and the boot-store
activation cases (no `secure_boot` line renders the muted not-set-up state
with no alert; `secure_boot=off` keeps the lapsed render but suppresses the
alert). Two things stay manual.

Run the script first; it leaves the VM running, enforcing, with the plugin
installed.

## 1. Re-enroll button (the real polkit + pkexec flow)

This is the one action the test cannot fake: a real polkit prompt, the real
`omarchy-boot-secure enable`, and a real firmware key write.

Get the VM into Setup Mode (LAPSED). With the host tool the script uses:

```sh
cd "/home/user/Virtual Machines/omarchy_testing"
./vm.sh stop
/tmp/omarchy-testing-virt-fw/bin/virt-fw-vars --inplace nvram/OVMF_VARS.4m.fd -d PK
./vm.sh start && ./vm.sh wait-ssh
```

(`/tmp/omarchy-testing-virt-fw` is the script's private venv; use
`command -v virt-fw-vars` if you have it on PATH.)

In the guest, the idle lock is already disabled (`idle.lock=0`, enforced by the
script and the harness provisioning), so you should land on the desktop; if the
session is locked for some other reason, unlock it by hand. Then:

1. Confirm the bar shows the red broken-lock icon and the card says Secure Boot
   is not enforcing, with a **Re-enroll keys** button.
2. Click **Re-enroll keys**. A real polkit dialog appears from the shell's
   polkit agent. Authenticate as `omarchy` / `omarchy`.
3. Expect the card to report the keys were re-enrolled and a reboot is needed;
   the icon becomes the amber pending lock-and-clock, and
   `~/.local/state/omarchy/secure-boot-repair-pending` contains the current
   `cat /proc/sys/kernel/random/boot_id`.
4. Reboot (`sudo systemctl reboot`). After the boot:
   - the icon is back to the blue lock,
   - `omarchy-boot-secure status` is all PASS (including
     `firmware secure boot SecureBoot=1 SetupMode=0`),
   - `bootctl status` says `Secure Boot: enabled (user)`,
   - the marker still holds the previous boot id and no longer matches,
   - the live render matches `tests/golden/on.png`.
5. Optional negative check: click **Re-enroll keys** again from a fresh Setup
   Mode guest and dismiss the polkit prompt. Nothing changes; the card says the
   prompt was dismissed and no marker is written.

Some vendor firmware (Dell after a BIOS settings change, for one) lands in
Audit Mode rather than plain Setup Mode: `SecureBoot=0 SetupMode=1
AuditMode=1`, platform key absent. The card then says **Secure Boot is in audit
mode** and the button reads **Leave Audit Mode and re-enroll keys**; the polkit
and reboot flow is identical. `firmware-states.sh` produces this state
synthetically — OVMF ignores `AuditMode`, so it bind-mounts a fake efivarfs for
one render and checks the audit icon. The card itself still needs the manual
pass below, and a real Dell-class firmware is worth exercising when available.

## 2. LAPSED / OFF when the host editor is unavailable

The script uses `virt-fw-vars` on the stopped UEFI store. If it cannot be
installed (no network, no python venv), the script prints these rows as
`SKIP (manual)` and here is the by-hand equivalent. All of it is inside the
disposable VM.

Stop the VM between edits; each step starts from `secureboot-on`:

```sh
./vm.sh stop && ./vm.sh restore secureboot-on
```

- LAPSED: boot to the firmware UI (`sudo systemctl reboot --firmware-setup`
  from the guest), then Device Manager > Secure Boot Configuration > set
  Secure Boot Mode to **Custom Mode** > Custom Secure Boot Options > PK Options
  > tick **Delete PK** > `Y`. Continue/reset. Expect `SecureBoot=0 SetupMode=1`,
  `PK` absent, and `bootctl` reporting `Secure Boot: disabled (setup)`.
- OFF: same firmware UI, Secure Boot Configuration > clear **Attempt Secure
  Boot** with Space. Continue/reset. Expect `SecureBoot=0 SetupMode=0`, `PK`
  present, and `bootctl` reporting `Secure Boot: disabled` (not `(setup)`).

Then render and compare as the script does:

```sh
./vm.sh ssh -- "bash -lc 'export XDG_STATE_HOME=\$HOME/.local/state; omarchy agent look plugin ~/.config/omarchy/plugins/io.github.mollymillions2035.secure-boot-monitor --out /tmp/s.png'"
```

and compare `tests/golden/lapsed.png` or `off.png` with
`tests/vm/compare-image.sh`.

After either manual state, restore the VM the same way the script ends:

```sh
./vm.sh stop && ./vm.sh restore secureboot-on && ./vm.sh start
tests/vm/install-plugin.sh
```

## Notes

- `XDG_STATE_HOME` matters for previews: the live session sets it, an SSH login
  shell does not. Without it, `omarchy agent look plugin` resolves the pending
  marker to a different directory and silently renders `on`.
- Do not run the script and these manual steps at the same time; both stop and
  restore the VM.
