# File Deletion Safety Rules

**English** | [简体中文](README.zh-CN.md)

**1.3.2** manages a shared Windows deletion policy, Recycle Bin helper and quarantine tool for Codex, Claude Code, OpenCode, DeepSeek Harness, Antigravity and Qoder International.

**Ordinary cleanup defaults to the Recycle Bin (Mode B).** Quarantine (Mode A) requires an explicit request. The helper checks the longest source and projected Recycle Bin paths before making a request and leaves oversized targets in place.

## Check the profile first

Open PowerShell 7 at the package root. The default command only reads the six client configurations, the shared files and the installation receipt.

```powershell
.\safety.ps1
```

| Task | Read-only command |
|---|---|
| Check Antigravity and its suggested next step | `.\safety.ps1 Status -Tool Antigravity` |
| Preview installing or upgrading Antigravity | `.\safety.ps1 Install -Tool Antigravity` |
| Preview adding Qoder International | `.\safety.ps1 Install -Tool Qoder` |
| Verify Qoder International | `.\safety.ps1 Verify -Tool Qoder` |
| Select two clients | `.\safety.ps1 Install -Tool 'Codex,Claude'` |
| Preview installing all clients | `.\safety.ps1 Install -Tool All` |
| Check Antigravity against this exact package | `.\safety.ps1 Verify -Tool Antigravity` |
| Preview removing only the Codex block | `.\safety.ps1 Uninstall -Tool Codex` |
| Preview removing all blocks and moving shared files to backup | `.\safety.ps1 Uninstall -Tool All -RemoveSharedFiles` |
| Get machine-readable status | `.\safety.ps1 Status -Json` |

**Every command above is read-only.** Review the paths, affected clients, proposed blocks and backup directory. After confirmation, run the line printed at the end of Preview with `-Apply` and the exact `PlanSha256`. Unchanged plans need no apply step. After installation, verify with the same tool selection and start a new conversation to load the rules.

- Tool names are case-insensitive and can be comma-separated. Use `All` alone. The new Install and Uninstall commands require an explicit selection. Verify defaults to all six clients. For a partial installation, pass `-Tool` or use Status.
- To work in another existing profile on a fixed local volume, use `-UserProfileRoot` consistently. Use `-Language en` or `-Language zh-CN` for console output. Use `-Json` for scripts.
- An upgrade for one client can change the policy and helpers shared with other clients. Preview lists the resulting client set. Uninstall retains shared files by default. `-RemoveSharedFiles` moves them to a transaction backup only when ownership is verified and no blocks will remain.
- No accounts, credentials, client settings or services are configured. Verification checks file contents. Model behavior and Recycle Bin availability require separate checks.

### Client locations and personal rules

| Tool | File relative to the user profile |
|---|---|
| `Codex` | `.codex/AGENTS.md` |
| `Claude` | `.claude/CLAUDE.md` |
| `OpenCode` | `.config/opencode/AGENTS.md` |
| `DeepSeekHarness` | `.dsh/AGENTS.md` |
| `Antigravity` | `.gemini/GEMINI.md` |
| `Qoder` (International) | `.qoder/AGENTS.md` |

`Qoder` targets the default [user-level instructions file](https://docs.qoder.com/cli/memory) for the international edition. Starting with 1.3.0, `-Tool All` includes Qoder. To upgrade only the original five clients, use `-Tool 'Codex,Claude,OpenCode,DeepSeekHarness,Antigravity'`. The installer leaves `.qoder-cn`, project rules and client settings alone. `-UserProfileRoot` also rejects `.qoder-cn`, `com.qodercn.app.stable` and their descendants. If you customized the configuration directory or `context.fileName`, check that the client loads the default file. File verification cannot establish what a particular conversation loaded.

This package owns the `FILE-DELETION-SAFETY-RULES` block. A separate personal rules template owns `PERSONAL-AGENT-RULES`. Either can be installed first. Status reports the presence of personal markers without validating their content, origin or use by a client. Check custom configuration roots and overrides to make sure both tools target the same file. Installation refuses to nest a safety block inside personal or MALTS instructions.

Antigravity uses `~/.gemini/GEMINI.md`. See the [rules documentation](https://antigravity.google/docs/rules/). A Gemini CLI installation that reads this file can also see the rule. Preview checks the combined file against a 24,000-byte limit and stops the entire install if it would exceed the limit. Existing text, UTF-8 BOM state and newline style are preserved.

## Everyday use

| Request | Mode | Recovery and space |
|---|---|---|
| Delete, clean or remove | B (default), check identity, capacity and paths before requesting the current user's Recycle Bin | Verify recovery evidence before reporting success. No space freed |
| Explicit quarantine | A, move to a same-volume `.deletion-quarantine` batch | Recoverable, no space freed |
| Delete permanently or free disk space | C, review the exact selection and irreversible impact before confirming | Bypasses the Recycle Bin, no recovery by the agent |

New conversations start with protection on. Direct commands include “Query file deletion safety rules status”, “Disable file deletion safety rules” and “Enable file deletion safety rules”. Questions, quotations, negatives and ambiguous language do not switch the state. A change only affects operations that have not started. It remains local to the conversation and is never stored on disk. New sessions and uncertain restored sessions default to on. Other permissions and project rules still apply.

### Find, verify and restore quarantined items

Ask your agent to list batches across drives, verify one batch or preview recovery of a specific item. Each local fixed NTFS volume has one private `.deletion-quarantine` at its root. Two files named `old.log` from different folders can share a batch as `0001__old.log` and `0002__old.log`. Each batch holds a private `manifest.json` with original paths, counts and content fingerprints. Existing project-local batches stay in place. The tool never scans projects for old batches.

These read-only examples require PowerShell 7.2 or later on Windows. Substitute the actual paths, drive and batch ID.

```powershell
$q = Join-Path $HOME '.agents\Quarantine.ps1'
& $q
& $q List -Drive D -Json
& $q Inspect -Drive D -BatchId 20260805T130000Z-a1b2c3d4 -Json
& $q Restore -Drive D -BatchId 20260805T130000Z-a1b2c3d4 -Index 2 -Json
& $q Isolate -LiteralPath 'D:\Build\old.log','D:\Logs\old.log' -ProtectedRoot 'D:\Build' -Json
```

| Task | What to check |
|---|---|
| Find a batch | List reports recorded bytes and payload presence. `PRESENT`, `PARTIAL` and `RECORD_ONLY` indicate all, some or no payloads present. Use `Inspect` for content verification. Missing data alone proves no recovery |
| Apply a reviewed preview | First review the cleanup card or restore list and confirm authorization. Repeat the same parameters with the preview's `-BatchId` and `-Apply <PlanSha256>`. Supply the ID once. Restore defaults to the whole batch unless you specify `-Index` |
| Verify results | Require exit code 0 and `QUARANTINED_VERIFIED` or `RESTORED_VERIFIED`. After an interruption check both locations by index before proceeding |
| Handle exceptions | Select one volume per move. Different drives can share a batch ID. Use `-AllowInternalJunction` only for reviewed junctions inside the selected directory with targets in that directory. Absolute links may temporarily break. The helper rejects conflicts, unsafe roots and escaping links |

A selected parent containing old quarantine directories is blocked by default. Review every nested store and its recovery needs first. Only the exact approved absolute paths may be passed to `-ReviewedNestedQuarantine`. Extra or missing paths, substitutes and direct store selection are rejected. `Inspect` reports payload `State` separately from destination `OriginState`. `BLOCKED` signals an occupied or unsafe restore location.

Quarantine frees no space. Keep the manifest private. It remains available for recovery review after a restore. Disposal of data or records needs separate authorization. No automatic expiration, purge or permanent deletion is provided.

### Cleanup confirmation

Use a fixed ten-row, two-column Markdown table for every cleanup confirmation. This example illustrates 200 sequential log files. It does not authorize any action or certify a particular environment.

| Item | Content |
|---|---|
| Cleanup item | Temporary logs from the completed build |
| Location | `D:\Build\Logs` with consecutive names `run-0001.log` through `run-0200.log` |
| Scope | Only these 200 direct children in the reviewed snapshot. Keep the parent |
| Contents | 200 files, 0 directories |
| Disk usage | 204,800 bytes (200 KiB), no space freed |
| Reason | The build has finished and the logs are reproducible |
| Method | Mode B, recoverable via the current user's Recycle Bin. Do not empty it |
| Safety boundary | Keep other files and subdirectories. A real card must document links, protected paths, Git state, identity, capacity and compatibility |
| Cleanup result | Only the listed logs are expected to disappear from their original locations |
| Recovery method | Restore from the Recycle Bin |

Write a shared absolute parent once. Use relative names or uninterrupted numeric ranges and split at gaps. For recoverable modes only, a verified complete inventory can support a shorter “all direct children except …” summary. The formatter can also summarize one extension in a mixed directory and name all exceptions, including hidden entries, directories and mixed-case variants. Selecting children never selects their parent. Irreversible actions require individually reconstructable exact paths. Execution remains bound to the reviewed snapshot. Never execute wildcards or extend scope by searching again. Summarize successful groups and identify failures, skipped items and residue precisely.

Optional machine snapshots help with verification and recovery. They do not confer authorization. The optional `scripts/Format-CleanupLocation.ps1` formats a Location cell from normalized paths without reading targets or performing cleanup.

```powershell
# Use reviewed top-level paths only.
$reviewedPaths | .\scripts\Format-CleanupLocation.ps1
# For recoverable modes only, with a complete sibling inventory including hidden entries.
.\scripts\Format-CleanupLocation.ps1 -LiteralPath $reviewedPaths -Mode RecycleBin -SiblingInventory $allSiblings
```

Resolve every Junction before confirmation. Keep shared real targets when only removing a link. Include separately selected external targets and count covered targets once. Stop on unknown ownership. Mode B is unavailable if a target, its ancestors or its contents include a Junction or another reparse point.

Routine recoverable edits within scope need no separate approval. The limited temporary-file exception applies only to files meeting every condition in [policy section 0](policy/file-deletion-safety.md) and covered by explicit user authorization. Installing or reading this package does not grant that exception. Nonempty directories, user data, code, deliverables, credentials and recovery materials are excluded. The card is still required.

### Current user Temp and Recycle Bin checks

`AppData\Local` is protected. For an explicitly reviewed child of the current user's `AppData\Local\Temp`, establish its origin and check use, exclusions and authorization before using `-AllowUserTemp`. **Keep the Temp directory itself.** Exclude other users, adjacent app data, system Temp, links, protected content and files in use. Location, age and extension alone cannot establish eligibility. The switch ignores caller-supplied `TEMP` and `TMP` variables and grants no permanent deletion right.

After verifying the installed helper against its adjacent policy pin, use a separate process and check its exit code, stderr and JSON. See section 4 of the policy.

| Arguments | Success | Meaning |
|---|---|---|
| `-CheckSession` | `SESSION_VERIFIED` | Check the interactive Windows identity and Explorer session without reading any target |
| `-InspectOnly -LiteralPath <one absolute path>` | `INSPECTED` | Read counts, sizes, metadata fingerprint and volume capacity without verifying an authorization snapshot |
| `-ValidateOnly` with expected type, counts, size and protected roots | `VALIDATED` | Validate the snapshot and environment, returning a fingerprint for the reviewed request |

Inspection and validation report `SourcePathChars` and `ProjectedRecyclePathChars` in `Evidence`. Both count UTF-16 code units for the longest path across all descendants, including empty directories. The helper conservatively applies the [traditional Windows path limit](https://learn.microsoft.com/en-us/windows/win32/fileio/maximum-file-path-limitation) and reserves one unit for the terminator, leaving 259 available. Passing this check cannot guarantee recovery.

For user Temp children use the same path and `-AllowUserTemp` for inspection, validation and execution. Check `Evidence.UserTempScope`. Actual recycling still requires the card, proper authorization, a compatible same-volume fixture and the exact fingerprint. Only `RECYCLED_VERIFIED` with complete recovery evidence counts as success. A changed helper hash requires a fresh compatibility check. Metadata fingerprints do not hash file contents.

### Troubleshooting

| Result | Next step |
|---|---|
| `NOT_INSTALLED` / `SHARED_ONLY` | No client block is installed, or only the shared files remain |
| `UPGRADE_AVAILABLE` / `LEGACY_MIGRATION` | Inspect the installed version and preview an install including the old blocks |
| `RECEIPT_NOT_CANONICAL` | The tool set is correct but the encoding or order differs. Review a reinstall preview |
| `ATTENTION` / `FAILED` | Check markers, receipt, shared files, encoding and linked paths. Preserve user modifications |
| `PLAN_REQUIRED` / `PLAN_MISMATCH` | No writes occurred. Review a fresh preview |
| `ROLLED_BACK` / `ROLLBACK_FAILED` | Inspect `BackupRoot`, the error and any unresolved paths. Concurrent edits are preserved |
| `PROTECTED_TARGET` / `TEMP_SCOPE_MISMATCH` | Check the protected root or the selected user Temp child |
| `NON_INTERACTIVE_SESSION` / `EXPLORER_NOT_FOUND` / `SESSION_MISMATCH` / `IDENTITY_MISMATCH` / `IDENTITY_UNVERIFIABLE` | This environment cannot automate recycling. No files were moved. Use File Explorer manually or explicitly choose quarantine |
| `TEMP_ITEM_UNAVAILABLE` | Keep the open or inaccessible file. The short exclusive read-only probe cannot prove a file is no longer needed |
| `RECYCLE_PATH_TOO_LONG` | At least one length reached 260. Keep the original and report both lengths. Never switch automatically to quarantine or permanent deletion |
| `SAFETY_INCIDENT` | The original disappeared without sufficient recovery evidence. Stop cleanup and check recovery options |

## Getting the package and using earlier scripts

```powershell
git clone https://github.com/SssoGin/file-deletion-safety-rules.git
Set-Location .\file-deletion-safety-rules
```

You can also extract the complete source ZIP. Preserve relative paths for `safety.ps1`, `scripts/lib`, the original entry points, adapters, policy, both helpers and `manifest.json`. Check `manifest.json` for the package version.

Automation can continue using `scripts/Install-FileDeletionSafetyRules.ps1`, `scripts/Verify-FileDeletionSafetyRules.ps1` and `scripts/Uninstall-FileDeletionSafetyRules.ps1`. They keep JSON output and the `All` default. Install and Uninstall default to `-Mode Preview`. After review use `-Mode Apply -ExpectedPlanSha256 <reviewed hash>`. The new command uses `-Apply <reviewed hash>` for the same operation. Both interfaces accept the same plan for the same package and arguments. Management exit codes are 0 for success, 1 for errors, 2 for refused plans or completed rollback, and 3 for incomplete rollback.

### Ownership and recovery

- `.agents/file-deletion-safety-rules.install.json` binds the version, shared file hashes and client set. Verification reconstructs the receipt and blocks. Unselected clients participate in ownership checks. Install and Uninstall share snapshot, plan hash, concurrency and rollback logic.
- Only known policy/helper combinations are recognized. A receiptless v1.0.0 migration needs the exact shared files and a recognized block. The v1.0.1 template is identified by hash. An unsupported unmanaged deletion-safety heading, mixed markers, missing files, unknown legacy content or a modified block stops the change. Preserve originals and reconcile ownership before retrying.
- Every changing transaction records `plan.json` and recovery files under `.file-deletion-safety-rules-backups` in the profile. Match the operation `Index` with `before-0000.bin` or `removed-0000-original-name`. Failures trigger reverse-order recovery with target and backup checks. Backups can contain private configuration. Keep them out of shared repositories. Unchanged plans create no backups.

## Maintenance map

| Behavior | Starting point |
|---|---|
| Command arguments and human output | `safety.ps1` and `scripts/lib/Console.ps1` |
| Client catalog, package integrity and paths | `Package.ps1` and `Files.ps1` |
| Managed blocks, encoding, receipts and migrations | `Profile.ps1` and `Receipt.ps1` |
| Reviewed operations, writes, backups and recovery | `Plan.ps1` and `Transaction.ps1` |
| Status and strict verification results | `Commands.ps1` |
| Cleanup confirmation and recycling constraints | `policy/file-deletion-safety.md` and `helpers/Recycle-Bin-Only.ps1` |
| Centralized quarantine, batch inventory and restore | `helpers/Quarantine.ps1` and `tests/Test-Quarantine.ps1` |

Shared scripts live in `scripts/lib`. The earlier entry points forward arguments. Both installed helpers are standalone. When changing either helper, verify its behavior, update its hash in the policy and version notes, then refresh the runtime digests in `manifest.json`.

## Local tests

```powershell
pwsh -NoProfile -File .\tests\Test-Package.ps1
```

Fixtures default to `.test-profile`. Pass `-FixtureParent` for a separate test location. Tests exercise PowerShell 7 and check syntax with Windows PowerShell 5.1. They do not send anything to a real Recycle Bin or permanently delete fixtures. Hash agreement in `manifest.json` verifies internal consistency and does not prove release provenance. Check a trusted commit or tag separately.

[Bilingual version notes](RELEASE_NOTES.md) · [GitHub Releases](https://github.com/SssoGin/file-deletion-safety-rules/releases) · [MIT license](LICENSE)
