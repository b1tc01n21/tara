# TARA for Umbrel

## 1.0.4 · 2026-12-10

- Hiding amounts keeps the latest transaction visible in the total balance card. The card stays the same height when switching between hidden and visible amounts.
- The Umbrel download now includes the release version in its filename. The existing download link also remains available.

## 1.0.3 · 2026-12-10

- The Umbrel app catalog now links directly to the original TARA icon over HTTPS. The new URL lets clients refresh their cached artwork.

## 1.0.2 · 2026-12-10

- The Umbrel manifest now supplies the version shown in TARA and in the built web package. A catalog update helper detects and moves aside an old local test listing that can hide the published update.
- Restoring an older backup applies defaults for missing optional preferences and ignores retired providers. Available providers retain their order and choices. New external providers stay disabled. If every restored blockchain provider is unavailable, TARA uses the built-in local node.
- Password protection, encrypted wallet records and wallet identities still have to pass validation before the restore can replace existing data.

## 1.0.1 · 2026-12-10

- Fixed backup file selection in the browser. The restore dialog shows when TARA is reading the file and then asks for the backup password.
- The password prompt explains which data will be replaced. TARA confirms a successful restore. Cancelling, entering an incorrect password or selecting an invalid backup leaves existing wallets and settings intact.

## 1.0.0 · 2026-12-10

- First public release. Watch Bitcoin wallets on Umbrel, track balances and transactions, configure data sources, and export or restore an encrypted backup.
