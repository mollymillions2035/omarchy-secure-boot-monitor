# Project notes

Notes for any coding agent working in this repository. Keep them about the
project's domain and process — not about particular models, tools, or who runs
the harness.

## Notes

- **Every change lands on `next`; `main` moves only at release time** (2026-12-06). `next` is the working branch and all commits — fixes, docs, version bumps — go there. `main` is the release branch, and its release process is onerous, so never merge `next` → `main` on your own to "keep it current"; merge only when the user says a release is ready.

- **All post-1.0.0 updates must follow SemVer** (2026-12-06). Every change published after the initial 1.0.0 listing bumps `manifest.json`'s `version` following SemVer: breaking changes → MAJOR, new features → MINOR, fixes → PATCH. The bug-fix commits that preceded this rule (a9a77b3, d5b1831/5469c02) shipped as 1.0.0; from now on a fix like those is a 1.0.1, a new widget capability a 1.1.0, and so on. Bundle the version bump with the change's commit, and note it when requesting marketplace update verification.

- **After submitting a listing or verification request, watch for comments and change requests** (2026-12-06). Marketplace and registry submissions (e.g. omacom/omarchy-plugin-marketplace `submission`/`verify-plugin` issues) are not fire-and-forget: the bot posts validation and security-baseline comments bound to the exact commit, and maintainers post real review findings. Read them promptly and treat each finding as a work item: fix the code, keep the tests in line with the fix (regression cases for what the reviewer found), and reference the fix when resubmitting or reopening. The first review of this plugin caught a real UEFI conformance bug (Audit Mode must be classified before Setup Mode) that the existing tests had missed.

- **Audit Mode is a repairable missing-key state, not a refusal** (2026-12-07). UEFI spec 32.3.3: entering Audit Mode sets `SetupMode=1`, clears the platform key and leaves `SecureBoot=0`. Some firmware (Dell after a BIOS setting change, for one) lands a machine there, so the card must offer re-enrollment and say plainly that enrolling the platform key leaves Audit Mode for Deployed Mode. Do not restore the earlier blanket refusal: it assumed every audit was intentional and left the real key-drop case with no action. `classify` still returns `audit` before `lapsed` so the copy can name the mode accurately.
