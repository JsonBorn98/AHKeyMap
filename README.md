<p align="center">
  <img src="assets/icon.ico" alt="AHKeyMap icon" width="96">
</p>

# AHKeyMap

**English** | [简体中文](README.zh-CN.md)

AHKeyMap is an AutoHotkey v2–based keyboard and mouse remapping tool. It supports multiple configs active at the same time and process-scoped hotkeys, making it easy to build your own shortcut workflows.

## What It’s For

AHKeyMap is useful if you:

- Want to map mouse buttons or wheel actions to keyboard shortcuts.
- Need the same hotkey to behave differently in different applications.
- Use multiple hotkey “profiles” and want to quickly enable/disable them.

Typical scenarios include:

- Browser tab navigation with mouse gestures.
- App-specific shortcuts for editors, design tools, or games.
- Quickly toggling between work and gaming configs.

## Features

- Multiple configs stored as simple `.ini` files in `configs/`.
- Per-process scopes:
  - Global: active in all apps.
  - Include: active only in selected processes.
  - Exclude: active everywhere except selected processes.
- Three hotkey paths for modifier behavior:
  - Path A: simple remap without a modifier key.
  - Path B: intercepting combos (modifier blocks its original behavior).
  - Path C: passthrough combos. Right-button mappings distinguish clicks, drags, and shortcuts before sending input.
- Long-press repeat with configurable delay and interval.
- Conflict detection across configs with a clickable status bar summary.
- Bilingual UI (English + Simplified Chinese), with language preference stored in `_state.ini`.

## Installation

### Option 1: Script mode

1. Install AutoHotkey v2 (64-bit).
2. Clone or download this repository.
3. Run `src\AHKeyMap.ahk` (double-click or run via `AutoHotkey64.exe src\AHKeyMap.ahk`).

### Option 2: Prebuilt EXE

Download the Windows x64 ZIP from [GitHub Releases](https://github.com/JsonBorn98/AHKeyMap/releases), extract it to a writable folder, and run `AHKeyMap.exe`. To try an update with your existing mappings, exit the old instance from the tray and copy its `configs/` folder next to the new EXE before starting it.

### Verify a GitHub release

Starting with v2.10.2, the release workflow generates a GitHub build provenance attestation for the EXE, ZIP, and `SHA256SUMS.txt`. Run the commands for the files you downloaded with [GitHub CLI](https://cli.github.com/). Set `$tag` to the release you want to verify.

```powershell
$tag = "v2.10.2"
$repo = "JsonBorn98/AHKeyMap"
$workflow = "$repo/.github/workflows/release.yml"
gh attestation verify AHKeyMap.exe --repo $repo --signer-workflow $workflow --source-ref "refs/tags/$tag"
gh attestation verify "AHKeyMap-$tag-windows-x64.zip" --repo $repo --signer-workflow $workflow --source-ref "refs/tags/$tag"
gh attestation verify SHA256SUMS.txt --repo $repo --signer-workflow $workflow --source-ref "refs/tags/$tag"
```

For a local integrity check, compare `Get-FileHash .\AHKeyMap.exe -Algorithm SHA256` with the matching line in the verified `SHA256SUMS.txt`. GitHub verifies the build's origin. Windows uses a separate Authenticode certificate to display a verified publisher.

### Build your own EXE

If you want to build the executable yourself:

```bat
build.bat
```

When launched without arguments, `build.bat` shows a small interactive menu:

- `Safe build`: run `unit,integration`, then build
- `Full build`: run `all`, then build
- `Quick build`: skip tests and build immediately

All three modes recreate `dist/` with the EXE, a Windows x64 ZIP, and `SHA256SUMS.txt`. Extract the ZIP outside `dist/` to keep your runtime settings across builds.

By default, the first build or test run downloads the versions pinned in `scripts/toolchain.json`, checks the archive SHA-256 hashes, and caches the tools in `.ahk-toolchain/`. To use local tools, pass both `-Ahk2ExePath` and `-BaseFilePath` to `scripts/build.ps1`. Tests accept `-AutoHotkeyPath`.

## Automated Tests

AHKeyMap now includes an automated regression suite for config logic, hotkey-engine behavior, and a lightweight GUI smoke flow.

Run the full suite locally:

```powershell
pwsh ./scripts/test.ps1 -Suite all
```

Run only the fast non-GUI suites:

```powershell
pwsh ./scripts/test.ps1 -Suite unit,integration
```

Current suites:

- `unit`: formatting, process scopes, and the right-button state machine
- `integration`: config I/O, conflict detection, hotkey routing, hook setup and teardown, replay order, and repeat timers
- `gui`: in-process GUI smoke test for the main config workflow

Each `*.test.ahk` file runs in its own AutoHotkey process. Test runs use an isolated temporary config directory and do not modify your real `configs/` folder.
Artifacts are written to `test-results/`:

- `logs/`: one detailed log per test file, including suite metadata, per-test `START` / `PASS` / `FAIL` lines, and failure details when a case breaks
- `screenshots/`: desktop screenshots captured only when a GUI test fails
- `summary.json`: machine-readable run summary with suite / status / exit-code information

Real desktop input scenarios such as browser gestures, true global hotkeys, and timing-sensitive mouse/keyboard behavior are still tracked as manual end-to-end checks under `tests/manual/`.

## Quick Start

1. Launch AHKeyMap (script or EXE).
2. In the main window:
   - Click “New” to create a config.
   - Choose a name and set the process scope (global / include / exclude).
3. Add a mapping:
   - Click “Add mapping”.
   - Capture a modifier (optional), source key, and target key.
   - Optionally enable repeat and adjust delay/interval.
4. Save the mapping and make sure “On” is checked for the config.
5. Switch to your target application and test the new hotkey.

### Switch browser tabs with the right button and wheel

Create two mappings with `RButton` as the modifier. Check **Keep modifier's original behavior (gestures/drag, etc.)** and leave **Repeated while held** off for both. Wheel up sends Ctrl+Shift+Tab for the previous tab. Wheel down sends Ctrl+Tab for the next tab.

Alternatively, exit AHKeyMap, save the following as `configs/Browser tabs.ini`, and restart the app.

```ini
[Meta]
Name=Browser tabs
ProcessMode=include
Process=msedge.exe|chrome.exe|firefox.exe
ExcludeProcess=

[Mapping1]
ModifierKey=RButton
SourceKey=WheelUp
TargetKey=^+Tab
HoldRepeat=0
RepeatDelay=300
RepeatInterval=50
PassthroughMod=1

[Mapping2]
ModifierKey=RButton
SourceKey=WheelDown
TargetKey=^Tab
HoldRepeat=0
RepeatDelay=300
RepeatInterval=50
PassthroughMod=1
```

### Check right-clicks and gestures

Open several tabs and point at the active browser window. Start each right-button test with the other mouse buttons and keyboard modifiers released. The first action determines what happens during that press.

| Try | Expected result |
| --- | --- |
| Click and release with minimal movement | The browser receives one right-click on release. |
| Roll the wheel before dragging, then release | Tabs switch once per full notch. The shortcut consumes the right-click, so AHKeyMap sends no menu-dismissal key. |
| Drag past the Windows drag threshold before scrolling | AHKeyMap replays right-button down at the current pointer position. The browser or canvas handles the rest of the drag. |
| Hold Ctrl and scroll with the right button released | Browser zoom works normally. |

High-resolution wheels accumulate 120 units per notch. A smaller initial delta selects the shortcut path even if you release before a full notch. Changing direction or axis clears the remainder.

If one notch keeps switching tabs, check **Repeated while held**. With repeat enabled, a wheel mapping repeats after the configured delay until you release the right button or switch windows.

Gesture tools that need the exact starting position may miss the first few pixels. If an app requires the original press, exclude it from the right-button config or restrict the config to the browsers you use.

## Config Files Overview

- In a source checkout, configs live in the repo-root `configs/` directory. In the packaged EXE build, the app uses a sibling `configs/` directory next to `AHKeyMap.exe`.
- All configs live as separate `.ini` files.
- Each config has:
  - `[Meta]` section: name and process scope.
  - `[MappingN]` sections: individual hotkey mappings.
- `_state.ini` stores:
  - Last selected config name.
  - Enabled/disabled flags per config.
  - UI language (`UILanguage`), currently `en-US` or `zh-CN`.

Basic fields:

- `ProcessMode`: `global`, `include`, or `exclude`.
- `Process` / `ExcludeProcess`: `|`-separated process names.
- `MappingN`:
  - `ModifierKey`, `SourceKey`, `TargetKey`
  - `HoldRepeat` (0/1)
  - `RepeatDelay`, `RepeatInterval` (ms)
  - `PassthroughMod` (0 = intercept, 1 = passthrough)

See [docs/architecture.md](docs/architecture.md) for a deeper description of the hotkey engine and config format.

## Bilingual UI

The AHKeyMap GUI currently supports:

- English (`en-US`)
- Simplified Chinese (`zh-CN`)

On first run (when `_state.ini` has no `UILanguage`), the app defaults to English and then persists your choice in `_state.ini`:

- `UILanguage=en-US` or `UILanguage=zh-CN`

You can change the UI language from the tray menu:

- Right-click the tray icon → `Language` → choose `English` or `简体中文`.
- The main window and tray menu are rebuilt immediately; a full process restart is not required.

The config file format itself is language-agnostic; only the UI strings are localized.

## Documentation

- Chinese user guide: [README.zh-CN.md](README.zh-CN.md)
- Architecture and implementation notes: [docs/architecture.md](docs/architecture.md)
- Agent/automation guidelines: [AGENTS.md](AGENTS.md)
- Automated test suites: `tests/`
- Deferred bug backlog: [docs/bug-backlog.md](docs/bug-backlog.md)

## License

AHKeyMap is released under the [MIT License](LICENSE).
