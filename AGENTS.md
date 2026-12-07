# Project notes

Notes for any coding agent working in this repository. Keep them about the
project's domain and process — not about particular models, tools, or who runs
the harness.

## Notes

- **Every change lands on `next`; `main` moves only at release time** (2026-12-06). `next` is the working branch and all commits — fixes, docs, tests — go there. `main` is the release branch, and its release process is onerous, so never merge `next` → `main` on your own to "keep it current"; merge only when the user says a release is ready.

- **The version bump is the last change on `next` before the merge, never a commit on `main`** (2026-12-07). Nothing is committed directly to `main`, so the bump is part of the release step: decide the SemVer increment from the accumulated `next` changes (breaking → MAJOR, feature → MINOR, fix → PATCH), bump `manifest.json` as the final commit on `next`, then merge. Do not bump per-change while work is still accumulating, and do not revert a version already released on `main`. Name that version in the marketplace update-verification request.

- **No tag or release without an explicit ask** (2026-12-07). Creating, moving, deleting or re-creating an annotated tag, and publishing or deleting a GitHub release, each need the user's explicit instruction for that action. A merged version bump is not permission: ask first, every time.

- **After submitting a listing or verification request, watch for comments and change requests** (2026-12-06). Marketplace and registry submissions (e.g. omacom/omarchy-plugin-marketplace `submission`/`verify-plugin` issues) are not fire-and-forget: the bot posts validation and security-baseline comments bound to the exact commit, and maintainers post real review findings. Read them promptly and treat each finding as a work item: fix the code, keep the tests in line with the fix (regression cases for what the reviewer found), and reference the fix when resubmitting or reopening. The first review of this plugin caught a real UEFI conformance bug (Audit Mode must be classified before Setup Mode) that the existing tests had missed.

- **Activation comes from Omarchy's boot store, and a fresh install is not an off** (2026-12-07). `/var/lib/omarchy/boot/state` is world-readable and records `secure_boot=enabled` (written by `omarchy-boot-sync secure-enable`) or `secure_boot=off` (written only by a deliberate `secure-disable`). The key is absent on a fresh install. Treat `enabled` and `off` as an opt-in, and an absent key as "not set up": show the muted lock-with-plus, read no platform key, SetupMode, AuditMode or DeployedMode, and send no alert. Do not "correct" the absent key into `off` or use the firmware's SecureBoot bit as a fallback; this plugin supports only Omarchy's own Secure Boot management. A deliberate `off` suppresses the critical alert but keeps monitoring.

- **Audit Mode is a repairable missing-key state, not a refusal** (2026-12-07). UEFI spec 32.3.3: entering Audit Mode sets `SetupMode=1`, clears the platform key and leaves `SecureBoot=0`. Some firmware (Dell after a BIOS setting change, for one) lands a machine there, so the card must offer re-enrollment and say plainly that enrolling the platform key leaves Audit Mode for Deployed Mode. Do not restore the earlier blanket refusal: it assumed every audit was intentional and left the real key-drop case with no action. `classify` still returns `audit` before `lapsed` so the copy can name the mode accurately.
