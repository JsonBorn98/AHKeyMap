# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

> See `AGENTS.md` for the full development spec and `docs/architecture.md` for in-depth design details.
> See `docs/bug-backlog.md` before bug-fix work — it tracks known issues with severity and fix direction.

## Commands

### Run (script mode)
```
AutoHotkey64.exe src\AHKeyMap.ahk
```
AutoHotkey v2 must be installed. Path to `AutoHotkey64.exe` depends on installation location.

### Build (compile to EXE)
```
build.bat
```
Without arguments, `build.bat` opens a 3-option menu for local Windows users:
- `Safe build` — run `unit,integration`, then build
- `Full build` — run `all`, then build
- `Quick build` — skip tests and build immediately

CLI modes (non-interactive): `build.bat full`, `build.bat skiptests`.

All menu/CLI paths write artifacts to `dist/`.

For scripted builds, call `scripts/build.ps1` directly. It uses the verified toolchain pinned in `scripts/toolchain.json` by default. Pass `-Ahk2ExePath` and `-BaseFilePath` together to use local tools.

### Lint / Tests
No lint tooling is configured. Do not invent lint/build tooling unless asked.

Automated tests:
```
pwsh ./scripts/test.ps1 -Suite all
```

Fast non-GUI loop:
```
pwsh ./scripts/test.ps1 -Suite unit,integration
```

Run a single test file directly:
```
AutoHotkey64.exe /ErrorStdOut=UTF-8 tests\unit\scope_logic.test.ahk
```
Set `AHKM_TEST_LOG_FILE=path.log` before launch for runner-style per-file logs.

Current suites:
- `unit` — pure helpers, formatting, scope logic
- `integration` — config I/O, conflict detection, hotkey-engine state
- `gui` — in-process GUI smoke flow

Runner options: `-Ci` (keep running after failures), `-OutputDir <dir>` (custom output), `-AutoHotkeyPath <exe>` (override runtime).

Test artifacts land in `test-results/`: `logs/` (one per test file), `summary.json` (machine-readable), `screenshots/` (GUI failures only). The runner deletes `test-results/` on start.

### CI
`.github/workflows/ci.yml` runs on push/PR to `master`: validates version, then runs unit/gui test suites in **parallel jobs**, then builds. The **integration suite runs locally, not in CI** — a runner that completes it wedges its next node process below the timeout machinery (12/12 branch runs force-cancelled at 15m, logs purged); run `pwsh ./scripts/test.ps1 -Suite unit,integration` before pushing. Toolchain is cached via `actions/cache@v5`; each job has `timeout-minutes: 10`. A `test-summary` job posts a Markdown results table to GitHub Step Summary. Tag-driven releases via `.github/workflows/release.yml`. The release workflow validates that the tagged commit is reachable from `origin/master`.

## Architecture

Single-entry AHK v2 app. Runtime data (`configs/*.ini`, `configs/_state.ini`) is created on first run and gitignored.

`src/AHKeyMap.ahk` initializes globals and owns the ordered `#Include` list for all 12 modules.

```
src/shared/Schema.ahk → src/core/Config.ahk → src/core/ConfigStore.ahk
  → src/shared/Utils.ahk → src/core/Localization.ahk → src/core/RButtonHook.ahk
  → src/core/PathCEngine.ahk → src/core/HotkeyEngine.ahk → src/core/KeyCapture.ahk
  → src/ui/GuiMain.ahk → src/ui/MappingEditor.ahk → src/ui/GuiEvents.ahk
```

**Module responsibilities:**
- `Config.ahk` — pure INI I/O: load/save configs (atomic write via `.tmp`), enabled-state persistence (also atomic)
- `ConfigStore.ahk` — owns `AllConfigs`, the current selection, and every mutation; each runs one chokepoint (persist → reload hotkeys → notify) via the lazy singleton `ConfigStore.Instance`
- `Localization.ahk` — in-memory language packs and `L(key, args*)`
- `Schema.ahk` — mapping/config record schema: construction, normalization, path classification
- `RButtonHook.ahk` handles the right-button state machine, Win32 mouse and foreground hooks, and ordered replay.
- `PathCEngine.ahk` owns Path C sessions, routing, repeat timers and hotkey registration.
- `HotkeyEngine.ahk` — hotkey register/unregister, Path A/B registration, cross-path B/C conflict detection
- `KeyCapture.ahk` — key capture (polling + mouse hook), 200ms startup delay, auto-cancel on focus loss
- `GuiMain.ahk` — window construction, tray menu, modal helpers, render-from-state layer
- `GuiEvents.ahk` — all GUI event handlers (CRUD, scope editing)
- `MappingEditor.ahk` — mapping edit dialog
- `Utils.ahk` — key display conversion, process picker, auto-start

**Hotkey engine paths** (`HotkeyEngine.ahk`):
- **Path A** (`RegisterPathA`): no modifier → direct `Hotkey(source, callback)`
- **Path B** (`RegisterPathB`): modifier + `PassthroughMod=0` → `modKey & sourceKey` (intercepts modifier)
- **Path C** uses `PathCEngine.Instance.AddMapping()` for modifiers with `PassthroughMod=1`. Ordinary modifiers use `~modKey`. `RButton` defers the press to distinguish clicks, drags and mapped combos.

**Process scope priority:** `include > exclude > global`

**Test isolation:** Tests set `__AHKM_TEST_MODE := true` (skips `StartApp()`) and `__AHKM_CONFIG_DIR` (redirects config to temp dir). `tests/support/TestBase.ahk` provides assertions (`AssertTrue`, `AssertFalse`, `AssertEq`, `AssertMapHas`, `AssertFileExists`), sandbox helpers (`MakeMapping`, `BuildConfigRecord`, `SeedConfigFile`, `ResetTestSandbox`), and `EnableSendCapture()` for intercepting `Send()` calls via `DispatchSendHook`.

**Test authoring pattern:**
```ahk
#Requires AutoHotkey v2.0
#SingleInstance Force
global __AHKM_TEST_MODE := true
global __AHKM_CONFIG_DIR := A_Temp "\AHKeyMapTests\" A_ScriptName "-" A_TickCount "\configs"
#Include "..\..\src\AHKeyMap.ahk"
#Include "..\support\TestBase.ahk"
RegisterTest("description", Test_FunctionName)
RunRegisteredTests()
Test_FunctionName() {
    AssertEq(expected, actual)
}
```

## Critical Rules

### Versioning — MUST update both on every change
- `src/AHKeyMap.ahk`: `;@Ahk2Exe-SetVersion x.y.z`
- `src/AHKeyMap.ahk`: `global APP_VERSION := "x.y.z"`

Rules: new features bump **minor**, bug fixes bump **patch**. Both values must match.

### Global variable pattern
- **Only `src/AHKeyMap.ahk`** initializes globals (`:=`).
- All modules declare with `global VarName` only — no re-initialization. Re-assigning in a module silently overwrites the main entry value at `#Include` time.

### Commit & release conventions
- Only commit when the user explicitly asks.
- Commit messages must be **English-first**, to keep Git history and GitHub Releases readable for a wider audience:
  - Use subjects like `feat: add bilingual UI`, `fix: prevent stale state keys`, `docs: rewrite README in English`.
  - If the user explicitly wants Chinese context, append it after the English subject instead of replacing it.
- Release titles and notes should be written in English. When editing release bodies manually, keep the primary description in English; optional Chinese notes can follow if needed.
- The repository has a tag-driven release workflow (`.github/workflows/release.yml`) that runs on `push` tags matching `v*.*.*`. After bumping the version in `src/AHKeyMap.ahk` and committing, you should:
  - Create an annotated tag `vX.Y.Z` that matches the `APP_VERSION` and `;@Ahk2Exe-SetVersion` values.
  - Push the tag so that GitHub Actions can build and publish the release artifacts.

### Config name restrictions
Config names must not contain `\ / : * ? " < > | = [ ]` — these break INI key names or filesystem paths.

## Common Pitfalls

- **Global reinit**: `global Foo := value` in a module silently overwrites the main entry value at `#Include` time. Use `global Foo` (declare only).
- **HotIf leak**: Forgetting to call `HotIf()` after `HotIf(callback)` scopes all subsequent hotkeys to that callback.
- **Map reference**: `newMap := oldMap` copies the reference. Clone with `for k, v in old → new[k] := v`.
- **Atomic write skip**: Always write to `.tmp` then `FileMove`; direct overwrite can corrupt on crash.
- **Closure lifetime**: Keep `AllProcessCheckers` references alive for Path B/C closure lifetime.

## Test Execution Constraints

- Never run `test.ps1` concurrently in the same worktree.
- `gui` tests must run exclusively (desktop session conflict).

## Code Style

- **Language**: AutoHotkey v2.0+ only. No v1 syntax.
- **Naming**: `PascalCase` functions/globals, `camelCase` locals, `UPPER_SNAKE` constants.
- **Indent**: 4 spaces, no tabs.
- **Data**: `Map()` for key/value, arrays for ordered lists. Prefer in-place mutation (`.Length := 0`, `.Push(...)`) over replacing shared arrays/maps.
- **Strings**: double quotes only. Concatenation via space or `.=`; positional format args `{1}`, `{2}`.
- **File writes**: always use atomic pattern (write `.tmp` then `FileMove`); see `SaveConfig` and `SaveEnabledStates`.
- **HotIf**: always reset `HotIf()` after temporary use.
- **GUI**: use `CreateModalGui`/`DestroyModalGui` helpers; UI strings must be localized via `L(key, args*)` with entries in `BuildEnPack()` and `BuildZhPack()`. English is the default UI language on first run; Simplified Chinese is available via the tray language selector.
- **Error handling**: wrap `IniRead`, `IniWrite`, `Hotkey` in `try`; guard filesystem ops with `FileExist`/`DirExist`. Defensive checks: `Type(x)`, `Has()`, `HasOwnProp()`.
- **Test functions**: `Test_DescriptiveName` (e.g. `Test_ScopesOverlap_CoversPriorityCases`).
- **Comments**: English only in source. File headers use banner-style `; ==== ... ====` blocks.
- **Callback suffixes**: `OnConfigSelect`, `SendKeyCallback`, `HoldDownCallback`.

## Config / State File Format

Config INI files (`configs/*.ini`): `[Meta]` section (`Name`, `ProcessMode`, `Process`, `ExcludeProcess`) + `[Mapping1]`, `[Mapping2]`, ... sections. Process lists use `|` as delimiter.

State file (`configs/_state.ini`): `[State]` section (`LastConfig`, `UILanguage`) + `[EnabledConfigs]` section (per-config `1`/`0` flags).

## Agent Workflow

- Keep edits minimal and scoped. Do not touch unrelated files.
- Do not add new tooling unless requested.
- If you encounter unexpected local changes, stop and ask.
- After feature/fix work, ask whether docs should be updated and whether a commit is desired.

## Agent skills

### Issue tracker

Issues live as local markdown files under `.scratch/<feature>/` in this repo. See `docs/agents/issue-tracker.md`.

### Triage labels

Default label vocabulary (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `CONTEXT.md` + `docs/adr/` at the repo root (created lazily). See `docs/agents/domain.md`.
