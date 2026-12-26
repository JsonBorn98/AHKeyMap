# Manual Phase-2 End-to-End Checks

These scenarios stay outside the blocking CI lane for now because they depend on real desktop input timing and application-specific behavior.

Run them locally after hotkey-engine changes that affect real input routing:

1. Global hotkey behavior against a simple target app such as Notepad.
2. Path B mouse-modifier restore behavior for `MButton` / `XButton1` / `XButton2`.
3. Path C `RButton` gesture plus wheel behavior in browsers and canvas-style web apps, including native `Ctrl+Wheel` zoom when no eligible Path C combo is active.
4. Focus-switch timing and include/exclude scope behavior while changing the active window quickly.

When one of these scenarios becomes stable enough to automate reliably, add a new `*.test.ahk` case under `tests/gui/` or move it to a dedicated self-hosted runner lane.

## Right-button checks for 2.10.1

Exit other AHKeyMap instances. Use the two browser mappings in the [quick start](../../README.md#switch-browser-tabs-with-the-right-button-and-wheel) with repeat off. Open three tabs and start over the active page. For gesture and canvas checks, use an application where the action works with the mapping disabled.

| Action | Expected behavior |
| --- | --- |
| Right-click with slight pointer jitter | One context menu opens on release. |
| Hold right, scroll both ways, release immediately, then right-click again | Each full notch changes tabs in the selected direction. Only the final click opens a menu. |
| Start a right-drag before scrolling | The gesture or canvas drag continues after the system drag threshold. Check short strokes separately for lost initial movement. |
| Hold right, press an unmapped left button, then release in either order | The browser receives the rocker gesture in order. Both buttons work on the next click. |
| Use Ctrl+wheel with right released, then try the mapping outside its process scope | The browser zooms normally. The excluded app receives native input. |
| Enable repeat, scroll once while holding right, then release or switch windows | Repetition stops and the new window receives no queued click. Restore repeat to off. |
| Hold a repeating keyboard mapping and reload its config | Repetition stops. Pressing the key again uses the current mapping. |

Record the app, mouse or driver, gesture extension, display scaling, and input order for any failure. Automated tests simulate input and replay batches. These checks cover the receiving application's behavior.
