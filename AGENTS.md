# Project notes

Notes for any coding agent working in this repository. Keep them about the
project's domain and process — not about particular models, tools, or who runs
the harness.

## Notes

- **After submitting a listing or verification request, watch for comments and change requests** (2026-12-06). Marketplace and registry submissions (e.g. omacom/omarchy-plugin-marketplace `submission`/`verify-plugin` issues) are not fire-and-forget: the bot posts validation and security-baseline comments bound to the exact commit, and maintainers post real review findings. Read them promptly and treat each finding as a work item: fix the code, keep the tests in line with the fix (regression cases for what the reviewer found), and reference the fix when resubmitting or reopening. The first review of this plugin caught a real UEFI conformance bug (Audit Mode must be classified before Setup Mode) that the existing tests had missed.
