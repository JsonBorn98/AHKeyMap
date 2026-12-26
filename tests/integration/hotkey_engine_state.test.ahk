#Requires AutoHotkey v2.0
#SingleInstance Force

global __AHKM_TEST_MODE := true
global __AHKM_CONFIG_DIR := A_Temp "\AHKeyMapTests\" A_ScriptName "-" A_TickCount "\configs"

#Include "..\..\src\AHKeyMap.ahk"
#Include "..\support\TestBase.ahk"

CurrentLangCode := "en-US"

RegisterTest("DetectHotkeyConflicts reports scope overlap and Path B/C modifier conflicts", Test_DetectHotkeyConflicts_ReportsScopeAndModifierIssues)
RegisterTest("ReloadAllHotkeys registers Path A/B hotkeys and delegates Path C to the engine", Test_ReloadAllHotkeys_DelegatesPathCToEngineAndCleansUp)
RegisterTest("Reload reuses scoped variants in priority order and replaces their predicates", Test_ReloadReusesScopedConditions)
RegisterTest("A foreground refresh resolves scoped right-button mappings once per configuration", Test_DeferredScopeRefresh)
RegisterTest("Path C wheel routing stays disabled without an active modifier session", Test_PathCEngine_ShouldRouteWheel_FalseWithoutSession)
RegisterTest("Path C wheel routing stays disabled when the active session does not match scope", Test_PathCEngine_ShouldRouteWheel_FalseWhenScopeDoesNotMatch)
RegisterTest("Path C wheel routing enables when an active session and scope-matching mapping exist", Test_PathCEngine_ShouldRouteWheel_TrueWhenSessionAndScopeMatch)
RegisterTest("Path C falls back to the raw source key when no session matches", Test_PathCEngine_SourceDown_FallsBackToRawSourceKey)
RegisterTest("Path C AddMapping ignores mappings that are not passthrough combos", Test_PathCEngine_AddMapping_IgnoresNonPathCMappings)
RegisterTest("Path C routed mappings dispatch target keys and mark the session as a gesture", Test_PathCEngine_SourceDown_DispatchesMappedTarget)
RegisterTest("Path C wheel mappings dispatch target keys and mark the session as a gesture", Test_PathCEngine_WheelSourceDown_DispatchesMappedTarget)
RegisterTest("Path C source key up stops repeat timers for matching mappings", Test_PathCEngine_SourceUp_StopsActiveRepeats)
RegisterTest("Path C deferred RButton completion never sends Escape", Test_PathCEngine_ModUp_DoesNotSendEscapeAfterDeferredGesture)
RegisterTest("Path C deferred RButton wheel pipeline dispatches target keys without Click or Escape", Test_PathCEngine_DeferredRButton_WheelAndClickPipeline)
RegisterTest("Path C deferred RButton keyboard combo transitions state machine and keeps IsModHeld true", Test_PathCEngine_DeferredRButton_KeyboardComboAndRepeat)
RegisterTest("Late mouse actions send once without reviving a released RButton", Test_DeferredReleaseBeforeDispatch)
RegisterTest("Queued actions cannot attach to a later RButton press", Test_DeferredNewPressBeforeDispatch)
RegisterTest("RButton wheel repeat is tied to the active press", Test_DeferredWheelRepeat)
RegisterTest("Foreground changes immediately cancel keyboard combos and repeats", Test_DeferredFocusChange)
RegisterTest("A release during drag replay sends exactly one matching up", Test_DragReleaseDuringReplay)
RegisterTest("A partial drag replay releases only buttons that were inserted", Test_DragPartialReplay)
RegisterTest("Failed drag replay cancels the press and lets unrelated input through", Test_DragFailedReplay)
RegisterTest("Path C RButtonWin32Hook installs and uninstalls Win32 hooks cleanly", Test_RButtonWin32Hook_InstallAndUninstallSmoke)
RegisterTest("Path C ModDown resets stale session before starting new one", Test_PathCEngine_ModDown_ResetsStaleSession)
RegisterTest("Path C Commit registers routing hotkeys and Reset disables them again", Test_PathCEngine_CommitAndReset_RoundTrip)
RegisterTest("Path C Commit reports registration failures through its return value", Test_PathCEngine_Commit_ReportsRegErrors)
RegisterTest("DetectHotkeyConflicts reports no conflict for disabled configs", Test_DetectHotkeyConflicts_NoConflictForDisabledConfigs)
RegisterTest("DetectHotkeyConflicts reports no conflict for disjoint scopes", Test_DetectHotkeyConflicts_NoConflictForDisjointScopes)

RunRegisteredTests()

Test_DetectHotkeyConflicts_ReportsScopeAndModifierIssues() {
    cfg1 := BuildConfigRecord("GlobalCfg", "global", "", "", true, [MakeMapping("", "F13", "^c")])
    cfg2 := BuildConfigRecord("IncludeCfg", "include", "notepad.exe", "", true, [MakeMapping("", "F13", "^v")])
    cfg3 := BuildConfigRecord("PathBCfg", "include", "notepad.exe", "", true, [MakeMapping("CapsLock", "F14", "^x", 0, 300, 50, 0)])
    cfg4 := BuildConfigRecord("PathCCfg", "include", "notepad.exe", "", true, [MakeMapping("CapsLock", "F15", "^z", 0, 300, 50, 1)])

    AllConfigs.Push(cfg1)
    AllConfigs.Push(cfg2)
    AllConfigs.Push(cfg3)
    AllConfigs.Push(cfg4)

    conflicts := DetectHotkeyConflicts()

    AssertEq(2, conflicts.Length)
    AssertEq("F13", conflicts[1].hotkey)
    AssertEq("CapsLock (Path B/C conflict)", conflicts[2].hotkey)
}

Test_ReloadAllHotkeys_DelegatesPathCToEngineAndCleansUp() {
    mappings := [
        MakeMapping("", "F21", "^c"),
        MakeMapping("CapsLock", "F22", "^v", 0, 300, 50, 0),
        MakeMapping("RAlt", "F23", "^x", 0, 300, 50, 1),
        MakeMapping("RButton", "WheelUp", "^Tab", 0, 300, 50, 1)
    ]
    AllConfigs.Push(BuildConfigRecord("DispatchCfg", "global", "", "", true, mappings))

    result := ReloadAllHotkeys()

    ; Path A/B registration bookkeeping stays in the shared globals
    AssertTrue(ActiveHotkeys.Length >= 3)
    AssertEq(1, InterceptModKeys.Count)

    ; Engine output arrives through the return value, not globals
    AssertEq(0, result.conflicts.Length)
    AssertEq(0, result.regErrors.Length)

    ; Path C behavior is reachable through the engine's public interface
    engine := PathCEngine.Instance
    AssertEq("Idle", engine.GetSessionState("RAlt"))
    AssertEq("Idle", engine.GetSessionState("RButton"))
    AssertFalse(engine.ShouldRouteWheel("WheelUp"))

    ; RAlt session: hold modifier, press source -> mapped target fires
    engine.OnModDown("RAlt")
    AssertEq("HeldNoCombo", engine.GetSessionState("RAlt"))
    EnableSendCapture()
    engine.OnSourceDown("F23")
    AssertEq(1, CapturedSendKeys.Length)
    AssertEq("^x", CapturedSendKeys[1])
    AssertEq("GestureActive", engine.GetSessionState("RAlt"))

    ; RButton wheel session: active session plus mapping enables wheel routing
    engine.OnModDown("RButton")
    AssertTrue(engine.ShouldRouteWheel("WheelUp"))
    engine.OnSourceDown("WheelUp")
    AssertEq("^{Tab}", CapturedSendKeys[2])
    AssertEq("GestureActive", engine.GetSessionState("RButton"))

    UnregisterAllHotkeys()

    ; Engine reset ends sessions and forgets all mappings
    AssertEq(0, ActiveHotkeys.Length)
    AssertEq(0, InterceptModKeys.Count)
    AssertEq(0, HoldTimers.Count)
    AssertEq("Idle", engine.GetSessionState("RAlt"))
    AssertEq("Idle", engine.GetSessionState("RButton"))
    AssertFalse(engine.ShouldRouteWheel("WheelUp"))
    DisableSendCapture()
}

Test_ReloadReusesScopedConditions() {
    shared := MakeMapping("", "F20", "^v")
    combo := MakeMapping("F21", "F22", "^x")
    wheel := MakeMapping("F23", "WheelDown", "^Tab", 0, 300, 50, 1)
    excluded := BuildConfigRecord("Excluded", "exclude", "", "other.exe", true, [shared])
    included := BuildConfigRecord("Included", "include", "first.exe", "", true, [shared, combo, wheel])
    AllConfigs.Push(excluded, included)
    SetForegroundProcess("first.exe")
    AssertEq(0, ReloadAllHotkeys().regErrors.Length)
    original := ActiveHotkeys.Clone()
    route := PathCEngine.Instance.wheelPredicates["WheelDown"]
    AssertEq(4, original.Length)
    AssertEq("Included", original[1].configName)
    AssertTrue(original[1].checker.Call())

    included["processList"] := ["next.exe"]
    AssertEq(0, ReloadAllHotkeys().regErrors.Length)
    for index, info in ActiveHotkeys {
        AssertTrue(info.checker = original[index].checker)
        AssertEq(info.configName = "Excluded", info.checker.Call())
    }
    AssertTrue(route = PathCEngine.Instance.wheelPredicates["WheelDown"])
    included["enabled"] := false
    AssertEq(0, ReloadAllHotkeys().regErrors.Length)
    AssertEq(1, ActiveHotkeys.Length)
    AssertTrue(ActiveHotkeys[1].checker = original[1].checker)
    AssertTrue(ActiveHotkeys[1].checker.Call())
    AssertFalse(original[4].checker.Call())
    UnregisterAllHotkeys()
    AssertFalse(original[1].checker.Call())
}

Test_DeferredScopeRefresh() {
    global ForegroundProcessHook
    engine := PathCEngine.Instance
    calls := 0
    ForegroundProcessHook := (*) => (calls++, "first.exe")
    checker := MakeProcessChecker(BuildConfigRecord("Scoped", "include", "first.exe"))
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^x", 0, 300, 50, 1), "Scoped|1", "Scoped", checker)
    engine.AddMapping(MakeMapping("RButton", "WheelDown", "^y", 0, 300, 50, 1), "Scoped|2", "Scoped", checker)
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^z", 0, 300, 50, 1), "Global|1", "Global", "")
    hook := engine.rButtonHook
    hook.Activate(false)
    EnableSendCapture()
    hook.machine.OnMouseEvent("RightDown")
    engine.OnDeferredRButtonDown()
    hook.machine.OnMouseEvent("Wheel", 0, 0, 240)
    hook.machine.OnMouseEvent("Wheel", 0, 0, -120)
    hook.DrainActions()
    AssertEq(["^x", "^x", "^y"], CapturedSendKeys)
    AssertEq(1, calls)

    SetForegroundProcess("other.exe")
    hook.RefreshForegroundScopeOnly()
    AssertTrue(hook.machine.OnMouseEvent("RightUp"))
    AssertFalse(hook.machine.IsSourceEligible("WheelDown"))
    hook.machine.OnMouseEvent("RightDown")
    engine.OnDeferredRButtonDown()
    hook.machine.OnMouseEvent("Wheel", 0, 0, 120)
    hook.DrainActions()
    AssertEq("^z", CapturedSendKeys[4])
}

Test_PathCEngine_ShouldRouteWheel_FalseWithoutSession() {
    engine := PathCEngine()
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^Tab", 0, 300, 50, 1), "Cfg|1", "Cfg", "")

    AssertTrue(IsWheelSourceKey("WheelUp"))
    AssertTrue(IsWheelSourceKey("^WheelDown"))
    AssertFalse(IsWheelSourceKey("F13"))
    AssertFalse(engine.ShouldRouteWheel("WheelUp"))
    AssertFalse(engine.ShouldRouteWheel("WheelUp", "*WheelUp"))
}

Test_PathCEngine_ShouldRouteWheel_FalseWhenScopeDoesNotMatch() {
    engine := PathCEngine()
    cfg := BuildConfigRecord("Cfg", "include", "notepad.exe")
    checker := MakeProcessChecker(cfg)
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^Tab", 0, 300, 50, 1), "Cfg|1", "Cfg", checker)
    engine.OnModDown("RButton")
    SetForegroundProcess("msedge.exe")

    AssertFalse(engine.ShouldRouteWheel("WheelUp"))
    AssertFalse(engine.ShouldRouteWheel("WheelUp", "*WheelUp"))
    engine.OnModUp("RButton")
}

Test_PathCEngine_ShouldRouteWheel_TrueWhenSessionAndScopeMatch() {
    engine := PathCEngine()
    cfg := BuildConfigRecord("Cfg", "include", "notepad.exe")
    checker := MakeProcessChecker(cfg)
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^Tab", 0, 300, 50, 1), "Cfg|1", "Cfg", checker)
    engine.OnModDown("RButton")
    SetForegroundProcess("notepad.exe")

    AssertTrue(engine.ShouldRouteWheel("WheelUp"))
    AssertTrue(engine.ShouldRouteWheel("WheelUp", "*WheelUp"))
    engine.OnModUp("RButton")
}

Test_PathCEngine_SourceDown_FallsBackToRawSourceKey() {
    engine := PathCEngine()
    EnableSendCapture()

    engine.OnSourceDown("F13")

    AssertEq(1, CapturedSendKeys.Length)
    AssertEq("{F13}", CapturedSendKeys[1])
}

Test_PathCEngine_AddMapping_IgnoresNonPathCMappings() {
    engine := PathCEngine()
    EnableSendCapture()

    ; Path A (no modifier) and Path B (no passthrough) shapes must be ignored
    engine.AddMapping(MakeMapping("", "F13", "^c", 0, 300, 50, 1), "Cfg|1", "Cfg", "")
    engine.AddMapping(MakeMapping("RButton", "F14", "^v", 0, 300, 50, 0), "Cfg|2", "Cfg", "")

    engine.OnModDown("RButton")
    engine.OnSourceDown("F13")
    engine.OnSourceDown("F14")

    ; Neither mapping is registered, so both presses fall back to their raw keys
    AssertEq(2, CapturedSendKeys.Length)
    AssertEq("{F13}", CapturedSendKeys[1])
    AssertEq("{F14}", CapturedSendKeys[2])
    AssertEq("HeldNoCombo", engine.GetSessionState("RButton"))
    engine.OnModUp("RButton")
}

Test_PathCEngine_SourceDown_DispatchesMappedTarget() {
    engine := PathCEngine()
    engine.AddMapping(MakeMapping("RButton", "F13", "^c", 0, 300, 50, 1), "Cfg|1", "Cfg", "")
    engine.OnModDown("RButton")
    EnableSendCapture()

    engine.OnSourceDown("F13")

    AssertEq(1, CapturedSendKeys.Length)
    AssertEq("^c", CapturedSendKeys[1])
    AssertEq("GestureActive", engine.GetSessionState("RButton"))
    engine.OnModUp("RButton")
}

Test_PathCEngine_WheelSourceDown_DispatchesMappedTarget() {
    engine := PathCEngine()
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^Tab", 0, 300, 50, 1), "Cfg|1", "Cfg", "")
    engine.OnModDown("RButton")
    EnableSendCapture()

    engine.OnSourceDown("WheelUp")

    AssertEq(1, CapturedSendKeys.Length)
    AssertEq("^{Tab}", CapturedSendKeys[1])
    AssertEq("GestureActive", engine.GetSessionState("RButton"))
    engine.OnModUp("RButton")
}

Test_PathCEngine_SourceUp_StopsActiveRepeats() {
    engine := PathCEngine()
    ; Hold-repeat mapping: immediate send on press, then repeats after the delay
    engine.AddMapping(MakeMapping("RButton", "F14", "^v", 1, 200, 50, 1), "Cfg|1", "Cfg", "")
    engine.OnModDown("RButton")
    EnableSendCapture()

    engine.OnSourceDown("F14")
    AssertEq(1, CapturedSendKeys.Length)
    AssertEq("^v", CapturedSendKeys[1])
    AssertEq("GestureActive", engine.GetSessionState("RButton"))

    ; Release the source key: no further sends may occur within the repeat window
    engine.OnSourceUp("F14")
    Sleep 400
    AssertEq(1, CapturedSendKeys.Length)

    ; Re-pressing the source still triggers the mapping (nothing got stuck)
    engine.OnSourceDown("F14")
    AssertEq(2, CapturedSendKeys.Length)
    AssertEq("^v", CapturedSendKeys[2])

    engine.OnSourceUp("F14")
    engine.OnModUp("RButton")
    AssertEq("Idle", engine.GetSessionState("RButton"))
}

Test_PathCEngine_ModUp_DoesNotSendEscapeAfterDeferredGesture() {
    engine := PathCEngine()
    engine.AddMapping(MakeMapping("RButton", "F13", "^c", 0, 300, 50, 1), "Cfg|1", "Cfg", "")
    engine.OnModDown("RButton")
    EnableSendCapture()

    ; Trigger a gesture so the session is marked as a gesture session
    engine.OnSourceDown("F13")
    AssertEq("GestureActive", engine.GetSessionState("RButton"))

    engine.OnModUp("RButton")
    Sleep 60

    AssertEq("Idle", engine.GetSessionState("RButton"))
    AssertFalse(HasCapturedSend("{Escape}"))
    AssertEq(1, CapturedSendKeys.Length)
}

Test_PathCEngine_DeferredRButton_WheelAndClickPipeline() {
    engine := PathCEngine()
    cfg := BuildConfigRecord("BrowserCfg", "include", "msedge.exe")
    checker := MakeProcessChecker(cfg)
    engine.AddMapping(MakeMapping("RButton", "WheelDown", "^Tab", 0, 300, 50, 1), "BrowserCfg|1", "BrowserCfg", checker)
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^+Tab", 0, 300, 50, 1), "BrowserCfg|2", "BrowserCfg", checker)

    SetForegroundProcess("msedge.exe")
    regErrors := engine.Commit()
    AssertEq(0, regErrors.Length)
    AssertTrue(engine.rButtonHook.IsDeferredActive())

    ; Capture replayed SendInput batches without touching the host desktop
    sentBatches := []
    engine.rButtonHook.sendMouseHook := (items) => sentBatches.Push(items)
    EnableSendCapture()

    ; 1) RButton + WheelDown -> Ctrl+Tab, zero Click replay, zero Escape
    m := engine.rButtonHook.machine
    AssertTrue(m.OnMouseEvent("RightDown", 100, 100))
    AssertTrue(m.OnMouseEvent("Wheel", 100, 100, -120))
    engine.rButtonHook.DrainActions()
    AssertTrue(m.OnMouseEvent("RightUp", 100, 100))
    engine.rButtonHook.DrainActions()

    AssertEq(1, CapturedSendKeys.Length)
    AssertEq("^{Tab}", CapturedSendKeys[1])
    AssertEq(0, sentBatches.Length)
    AssertFalse(HasCapturedSend("{Escape}"))

    ; 2) Pure right-click -> atomic Click batch [RIGHTDOWN, RIGHTUP]
    AssertTrue(m.OnMouseEvent("RightDown", 100, 100))
    AssertTrue(m.OnMouseEvent("RightUp", 101, 101))
    engine.rButtonHook.DrainActions()

    AssertEq(1, sentBatches.Length)
    AssertEq(2, sentBatches[1].Length)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTDOWN, sentBatches[1][1].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, sentBatches[1][2].flags)

    ; 3) Out-of-scope foreground process -> RightDown passes through untouched
    SetForegroundProcess("notepad.exe")
    engine.rButtonHook.RefreshForegroundScopeOnly()
    AssertFalse(m.OnMouseEvent("RightDown", 100, 100))
    AssertEq("Idle", m.state)

    engine.Reset()
    DisableSendCapture()
}

Test_PathCEngine_DeferredRButton_KeyboardComboAndRepeat() {
    engine := PathCEngine()
    engine.AddMapping(MakeMapping("RButton", "F14", "^v", 1, 150, 50, 1), "Cfg|1", "Cfg", "")
    regErrors := engine.Commit()
    AssertEq(0, regErrors.Length)

    sentBatches := []
    engine.rButtonHook.sendMouseHook := (items) => sentBatches.Push(items)
    EnableSendCapture()

    ; Simulate deferred RButtonDown via state machine + PathCEngine bridge
    m := engine.rButtonHook.machine
    AssertTrue(m.OnMouseEvent("RightDown", 50, 50))
    engine.OnDeferredRButtonDown()
    AssertEq("HeldNoCombo", engine.GetSessionState("RButton"))
    AssertTrue(engine.IsModHeld("RButton"))

    ; Press mapped keyboard key while RButton is held -> switches machine to Switching
    engine.OnSourceDown("F14")
    AssertEq("Switching", m.state)
    AssertEq("GestureActive", engine.GetSessionState("RButton"))
    AssertEq(1, CapturedSendKeys.Length)
    AssertEq("^v", CapturedSendKeys[1])

    ; Release RButton -> swallows Up, ends session & repeat timers, zero Click/Escape
    AssertTrue(m.OnMouseEvent("RightUp", 50, 50))
    engine.OnDeferredRButtonEnd()
    engine.rButtonHook.DrainActions()

    AssertEq("Idle", m.state)
    AssertEq("Idle", engine.GetSessionState("RButton"))
    AssertFalse(engine.IsModHeld("RButton"))
    AssertEq(0, sentBatches.Length)
    AssertFalse(HasCapturedSend("{Escape}"))

    engine.Reset()
    DisableSendCapture()
}

Test_DeferredReleaseBeforeDispatch() {
    engine := PathCEngine.Instance
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^Tab", 0, 300, 50, 1), "Cfg|1", "Cfg", "")
    engine.AddMapping(MakeMapping("RButton", "MButton", "^v", 1, 300, 50, 1), "Cfg|2", "Cfg", "")
    engine.AddMapping(MakeMapping("RButton", "F14", "^c", 0, 300, 50, 1), "Cfg|3", "Cfg", "")
    engine.rButtonHook.Activate(false)
    EnableSendCapture()
    machine := engine.rButtonHook.machine
    AssertTrue(machine.OnMouseEvent("RightDown"))
    engine.OnDeferredRButtonDown()
    AssertTrue(machine.OnMouseEvent("Wheel", 0, 0, 120))
    AssertTrue(machine.OnMouseEvent("OtherDown", 0, 0, 0, "MButton"))
    AssertTrue(machine.OnMouseEvent("RightUp"))
    engine.OnDeferredRButtonEnd()
    engine.rButtonHook.DrainActions()

    AssertEq(["^{Tab}", "^v"], CapturedSendKeys)
    AssertEq("Idle", engine.GetSessionState("RButton"))
    AssertEq(0, engine.repeatTimers.Count)
    AssertTrue(machine.OnMouseEvent("OtherUp", 0, 0, 0, "MButton"))
    engine.rButtonHook.DrainActions()
    engine.OnSourceDown("F14")
    AssertEq("{F14}", CapturedSendKeys[3])
}

Test_DeferredNewPressBeforeDispatch() {
    engine := PathCEngine.Instance
    engine.AddMapping(MakeMapping("RButton", "WheelDown", "^Tab", 1, 300, 50, 1), "Cfg|1", "Cfg", "")
    engine.rButtonHook.Activate(false)
    EnableSendCapture()
    machine := engine.rButtonHook.machine
    machine.OnMouseEvent("RightDown")
    engine.OnDeferredRButtonDown()
    machine.OnMouseEvent("Wheel", 0, 0, -240)
    machine.OnMouseEvent("RightUp")
    engine.OnDeferredRButtonEnd()
    machine.OnMouseEvent("RightDown")
    engine.OnDeferredRButtonDown()
    engine.rButtonHook.DrainActions()

    AssertEq(["^{Tab}", "^{Tab}"], CapturedSendKeys)
    AssertEq("HeldNoCombo", engine.GetSessionState("RButton"))
    AssertEq(0, engine.repeatTimers.Count)
}

Test_DeferredWheelRepeat() {
    engine := PathCEngine.Instance
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^Tab", 1, 300, 50, 1), "Cfg|1", "Cfg", "")
    engine.rButtonHook.Activate(false)
    EnableSendCapture()
    machine := engine.rButtonHook.machine
    machine.OnMouseEvent("RightDown")
    engine.OnDeferredRButtonDown()
    machine.OnMouseEvent("Wheel", 0, 0, 240)
    engine.rButtonHook.DrainActions()
    AssertEq(["^{Tab}", "^{Tab}"], CapturedSendKeys)
    AssertEq(1, engine.repeatTimers.Count)
    machine.OnMouseEvent("RightUp")
    engine.OnDeferredRButtonEnd()
    AssertEq(0, engine.repeatTimers.Count)
}

Test_DeferredFocusChange() {
    engine := PathCEngine.Instance
    engine.AddMapping(MakeMapping("RButton", "F14", "^v", 1, 300, 50, 1), "Cfg|1", "Cfg", "")
    hook := engine.rButtonHook
    hook.Activate(false)
    EnableSendCapture()
    hook.machine.OnMouseEvent("RightDown")
    engine.OnDeferredRButtonDown()
    engine.OnSourceDown("F14")
    hook.WinEventProc(0, 3, 0, 0, 0, 0, 0)

    AssertEq("Idle", engine.GetSessionState("RButton"))
    AssertEq(0, engine.repeatTimers.Count)
    engine.OnSourceDown("F14")
    AssertEq(["^v", "{F14}"], CapturedSendKeys)
    AssertTrue(hook.machine.OnMouseEvent("RightUp"))
}

Test_DragReleaseDuringReplay() {
    engine := PathCEngine.Instance
    hook := engine.rButtonHook
    hook.machine.SetFocus(true)
    batches := []
    hook.sendMouseHook := RecordBatch
    RecordBatch(items) {
        batches.Push(items)
        if (batches.Length = 1)
            AssertTrue(hook.machine.OnMouseEvent("RightUp", 10, 0))
    }
    hook.machine.OnMouseEvent("RightDown")
    hook.machine.OnMouseEvent("Move", 10, 0)
    try {
        hook.DrainActions()
        AssertEq(2, batches.Length)
        AssertEq(1, batches[2].Length)
        AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, batches[2][1].flags)
        AssertEq("Idle", hook.machine.state)
    } finally {
        hook.sendMouseHook := ""
    }
}

Test_DragPartialReplay() {
    hook := PathCEngine.Instance.rButtonHook
    hook.machine.SetFocus(true)
    batches := []
    hook.sendMouseHook := (items) => (batches.Push(items), { sent: 2 })
    hook.machine.OnMouseEvent("RightDown")
    hook.machine.OnMouseEvent("OtherDown", 0, 0, 0, "LButton")
    hook.machine.OnMouseEvent("OtherDown", 0, 0, 0, "XButton1")
    try {
        hook.DrainActions()
        AssertEq(2, batches.Length)
        AssertEq(2, batches[2].Length)
        flags := [batches[2][1].flags, batches[2][2].flags]
        AssertArrayContains(flags, RButtonWin32Hook.MOUSEEVENTF_LEFTUP)
        AssertArrayContains(flags, RButtonWin32Hook.MOUSEEVENTF_RIGHTUP)
        AssertEq("Canceled", hook.machine.state)
    } finally {
        hook.sendMouseHook := ""
    }
}

Test_DragFailedReplay() {
    hook := PathCEngine.Instance.rButtonHook
    hook.machine.SetFocus(true)
    hook.sendMouseHook := (items) => { sent: 0 }
    hook.machine.OnMouseEvent("RightDown")
    hook.machine.OnMouseEvent("Move", 10, 0)
    try {
        hook.DrainActions()
        AssertEq("Canceled", hook.machine.state)
        AssertFalse(hook.machine.OnMouseEvent("Wheel", 10, 0, 120))
        AssertTrue(hook.machine.OnMouseEvent("RightUp", 10, 0))
    } finally {
        hook.sendMouseHook := ""
    }
}

Test_RButtonWin32Hook_InstallAndUninstallSmoke() {
    engine := PathCEngine()
    engine.AddMapping(MakeMapping("RButton", "WheelDown", "^Tab", 0, 300, 50, 1), "Cfg|1", "Cfg", "")

    AssertTrue(engine.rButtonHook.Activate(true))
    AssertTrue(engine.rButtonHook.osHooksInstalled)
    AssertTrue(engine.rButtonHook.hMouseHook != 0)
    AssertTrue(engine.rButtonHook.hWinEventHook != 0)

    engine.Reset()
    AssertFalse(engine.rButtonHook.osHooksInstalled)
    AssertEq(0, engine.rButtonHook.hMouseHook)
    AssertEq(0, engine.rButtonHook.hWinEventHook)
}

Test_PathCEngine_ModDown_ResetsStaleSession() {
    engine := PathCEngine()
    engine.AddMapping(MakeMapping("RButton", "F13", "^c", 0, 300, 50, 1), "Cfg|1", "Cfg", "")

    ; Capture sends: OnSourceDown dispatches the mapped target key, and an
    ; uncaptured dispatch ships a real Ctrl+C into the foreground window
    ; (it once killed a running build with a Terminate batch job prompt)
    EnableSendCapture()

    ; Start a session and let it trigger a gesture
    engine.OnModDown("RButton")
    AssertEq("HeldNoCombo", engine.GetSessionState("RButton"))
    engine.OnSourceDown("F13")
    AssertEq("GestureActive", engine.GetSessionState("RButton"))
    AssertEq(1, CapturedSendKeys.Length)
    AssertEq("^c", CapturedSendKeys[1])

    ; Second ModDown without prior Up should cleanly restart the session
    engine.OnModDown("RButton")

    AssertEq("HeldNoCombo", engine.GetSessionState("RButton"))
    engine.OnModUp("RButton")
}

Test_PathCEngine_CommitAndReset_RoundTrip() {
    engine := PathCEngine()
    engine.AddMapping(MakeMapping("RButton", "WheelUp", "^Tab", 0, 300, 50, 1), "Cfg|1", "Cfg", "")
    engine.AddMapping(MakeMapping("RAlt", "F23", "^x", 0, 300, 50, 1), "Cfg|2", "Cfg", "")

    ; Commit registers the routing hotkeys without errors
    regErrors := engine.Commit()
    AssertEq(0, regErrors.Length)

    ; Reset disables them and clears all mapping state
    engine.Reset()
    engine.OnModDown("RButton")
    AssertFalse(engine.ShouldRouteWheel("WheelUp"))
    AssertEq("HeldNoCombo", engine.GetSessionState("RButton"))
    engine.OnModUp("RButton")
    AssertEq("Idle", engine.GetSessionState("RButton"))
}

Test_PathCEngine_Commit_ReportsRegErrors() {
    engine := PathCEngine()
    ; Invalid key names must fail registration and surface in the returned error list
    engine.AddMapping(MakeMapping("RButton", "NotARealKey", "^c", 0, 300, 50, 1), "Cfg|1", "Cfg", "")
    regErrors := engine.Commit()

    AssertEq(2, regErrors.Length)
    AssertArrayContains(regErrors, "*NotARealKey")
    AssertArrayContains(regErrors, "*NotARealKey Up")

    engine.Reset()
}

Test_DetectHotkeyConflicts_NoConflictForDisabledConfigs() {
    ; Two configs with same hotkey, but one is disabled
    cfg1 := BuildConfigRecord("Enabled", "global", "", "", true, [MakeMapping("", "F13", "^c")])
    cfg2 := BuildConfigRecord("Disabled", "global", "", "", false, [MakeMapping("", "F13", "^v")])

    AllConfigs.Push(cfg1)
    AllConfigs.Push(cfg2)

    conflicts := DetectHotkeyConflicts()

    ; Disabled config should not produce a conflict
    AssertEq(0, conflicts.Length)
}

Test_DetectHotkeyConflicts_NoConflictForDisjointScopes() {
    ; Two include configs with non-overlapping process lists
    cfg1 := BuildConfigRecord("BrowserCfg", "include", "chrome.exe", "", true, [MakeMapping("", "F13", "^c")])
    cfg2 := BuildConfigRecord("EditorCfg", "include", "notepad.exe", "", true, [MakeMapping("", "F13", "^v")])

    AllConfigs.Push(cfg1)
    AllConfigs.Push(cfg2)

    conflicts := DetectHotkeyConflicts()

    ; Disjoint process scopes should not conflict
    AssertEq(0, conflicts.Length)
}
