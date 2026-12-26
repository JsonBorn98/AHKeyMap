; ============================================================================
; AHKeyMap - Deferred RButton WH_MOUSE_LL engine module
; Replaces passthrough + Escape dismissal for Path C RButton combos with a
; hold-and-decide low-level mouse hook state machine:
;   - RButtonStateMachine: pure, headless, unit-testable state transitions
;   - RButtonWin32Hook: thin Win32 WH_MOUSE_LL / SetWinEventHook / SendInput
;     adapter that never blocks or sends input inside the hook callback
; ============================================================================

; Globals shared across modules (referenced at call time, never re-initialized)
global __AHKM_TEST_MODE
global IsCapturing

; Execute a short Win32 coordinate query under Per-Monitor DPI Awareness V2
; so WindowFromPoint / GetCursorPos always match WH_MOUSE_LL physical pixels
; even though AutoHotkey v2.0's embedded manifest defaults to System DPI aware.
EnterPerMonitorDpiContext() {
    ; DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = (DPI_AWARENESS_CONTEXT)-4
    try return DllCall("User32\SetThreadDpiAwarenessContext", "Ptr", -4, "Ptr")
    return 0
}

LeavePerMonitorDpiContext(prevCtx) {
    if (prevCtx)
        try DllCall("User32\SetThreadDpiAwarenessContext", "Ptr", prevCtx, "Ptr")
}

; ============================================================================
; Pure state machine (zero Win32 dependencies; directly unit-testable)
; ============================================================================

class RButtonStateMachine {
    static STATE_IDLE := "Idle"
    static STATE_WAITING := "Waiting"
    static STATE_SWITCHING := "Switching"
    static STATE_RESTORING := "Restoring"
    static STATE_CANCELED := "Canceled"

    static WHEEL_DELTA := 120

    __New() {
        this.state := RButtonStateMachine.STATE_IDLE
        this.startX := 0
        this.startY := 0
        this.thresholdX := 4
        this.thresholdY := 4
        this.wheelRemainder := 0
        this.wheelAxis := ""
        this.hasAnyBinding := false
        this.eligibleSources := Map()
        this.swallowedOtherButtons := Map()
        this.pendingActions := []
        this.pressId := 0
        this.epoch := 0
        this.pendingDrag := ""
    }

    ; Reset all per-press state on focus change, reload, or deactivation.
    ; If a physical RButtonDown was already consumed and not yet replayed,
    ; transition to Canceled so its matching RButtonUp is still suppressed.
    Reset() {
        this.epoch++
        this.pendingActions.Length := 0
        this.pendingDrag := ""
        ; Discard canceled drag batches but still consume any paired physical ups.
        for button in this.swallowedOtherButtons
            this.swallowedOtherButtons[button] := true
        this.wheelRemainder := 0
        this.wheelAxis := ""
        if (this.state != RButtonStateMachine.STATE_IDLE)
            this.state := RButtonStateMachine.STATE_CANCELED
    }

    ; Full hard reset (used only when tearing down the engine completely)
    HardReset() {
        this.Reset()
        this.state := RButtonStateMachine.STATE_IDLE
        this.hasAnyBinding := false
        this.eligibleSources.Clear()
        this.swallowedOtherButtons.Clear()
    }

    ; Apply foreground-app scope and DPI-scaled drag threshold
    SetFocus(hasAnyBinding, eligibleSources := "", thresholdX := 4, thresholdY := 4) {
        this.Reset()
        this.hasAnyBinding := hasAnyBinding ? true : false
        this.thresholdX := thresholdX > 0 ? Integer(thresholdX) : 4
        this.thresholdY := thresholdY > 0 ? Integer(thresholdY) : 4
        this.eligibleSources.Clear()
        if (IsObject(eligibleSources)) {
            for srcKey, binding in eligibleSources {
                if (binding)
                    this.eligibleSources[srcKey] := binding
            }
        }
    }

    IsTrackingMove() {
        return (this.state = RButtonStateMachine.STATE_WAITING)
    }

    ; Whether physical RButton is currently held inside an active session
    ; (used by PathCEngine repeat timers because swallowed RButtonDown does
    ; not update OS GetKeyState("RButton", "P"))
    IsPhysicallyHeld() {
        return (this.state = RButtonStateMachine.STATE_WAITING
            || this.state = RButtonStateMachine.STATE_SWITCHING
            || this.state = RButtonStateMachine.STATE_RESTORING)
    }

    IsSourceEligible(sourceKey) {
        return this.eligibleSources.Has(sourceKey)
    }

    HasPendingWork() {
        return this.pendingActions.Length > 0
    }

    PopAction() {
        if (this.pendingActions.Length = 0)
            return ""
        return this.pendingActions.RemoveAt(1)
    }

    ; Called by PathCEngine when a keyboard source key (e.g. RButton + Q)
    ; triggers while RButton is held in Waiting or Switching state.
    NotifyExternalCombo() {
        if (this.state = RButtonStateMachine.STATE_WAITING) {
            this.state := RButtonStateMachine.STATE_SWITCHING
            return true
        }
        return (this.state = RButtonStateMachine.STATE_SWITCHING)
    }

    ; Called after SendInput has delivered the deferred RIGHTDOWN for a drag.
    ; From this point on, the target app owns RButton natively and physical Up
    ; must pass through even if focus later changes.
    MarkDragSent(action := "") {
        if (action = "")
            action := this.pendingDrag
        for button, drag in this.swallowedOtherButtons.Clone() {
            if (drag = action)
                this.swallowedOtherButtons.Delete(button)
        }
        if (this.pendingDrag = action) {
            this.pendingDrag := ""
            this.state := RButtonStateMachine.STATE_IDLE
        }
    }

    ; Process one raw mouse event.
    ; Returns true to consume (swallow) the physical event, false to pass through.
    ; Movement itself is never consumed.
    OnMouseEvent(eventType, x := 0, y := 0, delta := 0, buttonName := "", sameTarget := true, plain := true) {
        ; While waiting for the user's intent, exceeding the system drag
        ; threshold immediately transitions to native right-drag / mouse gesture.
        if (this.state = RButtonStateMachine.STATE_WAITING && eventType != "RightDown") {
            moved := (Abs(x - this.startX) >= this.thresholdX) || (Abs(y - this.startY) >= this.thresholdY)
            if (moved) {
                if (sameTarget)
                    this.BeginRestore()
                else
                    this.state := RButtonStateMachine.STATE_CANCELED
            }
        }

        if (eventType = "RightDown") {
            ; Self-heal if a prior RightUp was lost (e.g. UAC / Secure Desktop)
            if (this.state != RButtonStateMachine.STATE_IDLE) {
                this.Reset()
                this.state := RButtonStateMachine.STATE_IDLE
            }

            if (!plain || !sameTarget || !this.hasAnyBinding || this.swallowedOtherButtons.Count > 0)
                return false

            this.wheelRemainder := 0
            this.wheelAxis := ""
            this.startX := x
            this.startY := y
            this.pressId++
            this.state := RButtonStateMachine.STATE_WAITING
            return true
        }

        if (eventType = "RightUp") {
            this.wheelRemainder := 0
            this.wheelAxis := ""
            prevState := this.state
            this.state := RButtonStateMachine.STATE_IDLE

            if (prevState = RButtonStateMachine.STATE_IDLE)
                return false

            if (prevState = RButtonStateMachine.STATE_WAITING) {
                if (sameTarget)
                    this.pendingActions.Push({ type: "Click" })
                return true
            }

            if (prevState = RButtonStateMachine.STATE_RESTORING) {
                this.pendingDrag.events.Push({ button: "RButton", down: false })
                this.pendingDrag := ""
                return true
            }

            ; Switching or Canceled: consume RightUp (zero context menu, zero Escape)
            return true
        }

        if (eventType = "Move") {
            return false
        }

        if (eventType = "Wheel" || eventType = "HWheel") {
            if (delta = 0)
                return false
            return this.HandleWheel(eventType = "HWheel" ? "H" : "V", delta, sameTarget, plain)
        }

        if (eventType = "OtherDown") {
            return this.HandleOtherDown(buttonName, sameTarget, plain)
        }

        if (eventType = "OtherUp") {
            return this.HandleOtherUp(buttonName)
        }

        return false
    }

    HandleWheel(axis, delta, sameTarget, plain) {
        if (this.state = RButtonStateMachine.STATE_IDLE || this.state = RButtonStateMachine.STATE_CANCELED)
            return false

        sourceKey := (axis = "V")
            ? (delta > 0 ? "WheelUp" : "WheelDown")
            : (delta > 0 ? "WheelRight" : "WheelLeft")
        eligible := plain && this.IsSourceEligible(sourceKey)

        if (this.state = RButtonStateMachine.STATE_WAITING) {
            if (!sameTarget) {
                this.state := RButtonStateMachine.STATE_CANCELED
                return false
            }
            if (!eligible)
                this.BeginRestore()
            else
                this.state := RButtonStateMachine.STATE_SWITCHING
        }

        if (this.state = RButtonStateMachine.STATE_RESTORING) {
            this.pendingDrag.events.Push({ axis: axis, delta: delta })
            return true
        }

        ; State is Switching
        if (!eligible) {
            this.wheelRemainder := 0
            this.wheelAxis := ""
            return false
        }

        ; Accumulate high-resolution / free-spin wheel deltas in 120-unit notches;
        ; clear any leftover fraction on direction or axis reversal.
        if ((this.wheelAxis != "" && this.wheelAxis != axis)
            || (this.wheelRemainder != 0 && ((this.wheelRemainder > 0) != (delta > 0)))) {
            this.wheelRemainder := 0
        }
        this.wheelAxis := axis
        this.wheelRemainder += delta

        count := Abs(this.wheelRemainder) // RButtonStateMachine.WHEEL_DELTA
        this.wheelRemainder := Mod(this.wheelRemainder, RButtonStateMachine.WHEEL_DELTA)
        if (count > 0) {
            this.pendingActions.Push({
                type: "WheelTrigger",
                pressId: this.pressId,
                epoch: this.epoch,
                sourceKey: sourceKey,
                count: count
            })
        }
        return true
    }

    HandleOtherDown(buttonName, sameTarget, plain) {
        if (buttonName = "")
            return false
        if (this.swallowedOtherButtons.Has(buttonName))
            return true

        if (this.state = RButtonStateMachine.STATE_WAITING && !sameTarget) {
            this.state := RButtonStateMachine.STATE_CANCELED
            return false
        }

        if ((this.state = RButtonStateMachine.STATE_WAITING || this.state = RButtonStateMachine.STATE_SWITCHING)
            && plain && this.IsSourceEligible(buttonName)) {
            this.state := RButtonStateMachine.STATE_SWITCHING
            this.swallowedOtherButtons[buttonName] := true
            this.pendingActions.Push({ type: "OtherTriggerDown", sourceKey: buttonName, pressId: this.pressId, epoch: this.epoch })
            return true
        }

        ; Keep a rocker gesture in physical order, including an early RightUp.
        if (this.state = RButtonStateMachine.STATE_WAITING)
            this.BeginRestore()
        if (this.state = RButtonStateMachine.STATE_RESTORING) {
            this.pendingDrag.events.Push({ button: buttonName, down: true })
            this.swallowedOtherButtons[buttonName] := this.pendingDrag
            return true
        }

        return false
    }

    HandleOtherUp(buttonName) {
        if !this.swallowedOtherButtons.Has(buttonName)
            return false

        drag := this.swallowedOtherButtons.Delete(buttonName)
        if IsObject(drag)
            drag.events.Push({ button: buttonName, down: false })
        else
            this.pendingActions.Push({ type: "OtherTriggerUp", sourceKey: buttonName })
        return true
    }

    BeginRestore() {
        this.state := RButtonStateMachine.STATE_RESTORING
        this.pendingDrag := { type: "Drag", events: [], epoch: this.epoch }
        this.pendingActions.Push(this.pendingDrag)
    }
}

; ============================================================================
; Win32 WH_MOUSE_LL + SetWinEventHook + SendInput adapter
; ============================================================================

class RButtonWin32Hook {
    static WH_MOUSE_LL := 14
    static WM_MOUSEMOVE := 0x0200
    static WM_LBUTTONDOWN := 0x0201
    static WM_LBUTTONUP := 0x0202
    static WM_RBUTTONDOWN := 0x0204
    static WM_RBUTTONUP := 0x0205
    static WM_MBUTTONDOWN := 0x0207
    static WM_MBUTTONUP := 0x0208
    static WM_MOUSEWHEEL := 0x020A
    static WM_XBUTTONDOWN := 0x020B
    static WM_XBUTTONUP := 0x020C
    static WM_MOUSEHWHEEL := 0x020E

    static EVENT_SYSTEM_FOREGROUND := 0x0003
    static WINEVENT_OUTOFCONTEXT := 0x0000
    static GA_ROOT := 2
    static SM_CXDRAG := 68
    static SM_CYDRAG := 69

    static LLMHF_INJECTED := 0x00000001
    static LLMHF_LOWER_IL_INJECTED := 0x00000002
    ; ASCII "AHKM" tag used in SendInput dwExtraInfo to skip our own replays
    static EXTRA_INFO_MARK := 0x41484B4D
    ; AutoHotkey v2 keyboard_mouse.h: KEY_IGNORE_LEVEL(0) on Send mouse targets.
    static AHK_SEND_LEVEL_ZERO := 0xFFC3D44D
    ; Private app message used to drain queued actions outside WH_MOUSE_LL
    static WM_APP_WAKE := 0x8414

    static MOUSEEVENTF_LEFTDOWN := 0x0002
    static MOUSEEVENTF_LEFTUP := 0x0004
    static MOUSEEVENTF_RIGHTDOWN := 0x0008
    static MOUSEEVENTF_RIGHTUP := 0x0010
    static MOUSEEVENTF_MIDDLEDOWN := 0x0020
    static MOUSEEVENTF_MIDDLEUP := 0x0040
    static MOUSEEVENTF_XDOWN := 0x0080
    static MOUSEEVENTF_XUP := 0x0100
    static MOUSEEVENTF_WHEEL := 0x0800
    static MOUSEEVENTF_HWHEEL := 0x1000

    static _exitRegistered := false
    static _activeHooks := []

    __New(ownerEngine) {
        this.owner := ownerEngine
        this.machine := RButtonStateMachine()
        this.active := false
        this.osHooksInstalled := false
        this.hMouseHook := 0
        this.hWinEventHook := 0
        this.mouseCbPtr := 0
        this.winEventCbPtr := 0
        this.mouseCbObj := ""
        this.winEventCbObj := ""
        this.wakeHandler := ""
        this.wakePosted := false
        this.fgDirty := true
        this.fgHwnd := 0
        this.isOwn := false
        this.isSendingTarget := false
        this.ownPid := DllCall("Kernel32\GetCurrentProcessId", "UInt")
        ; Optional test seam for observing SendInput batches without injecting OS input
        this.sendMouseHook := ""
    }

    ; Accept physical mouse events plus mouse-driver-forwarded RButton/Wheel
    ; events while skipping our own SendInput replays and lower-IL injections.
    static AcceptMouse(flags, extraInfo, msg) {
        if (extraInfo = RButtonWin32Hook.EXTRA_INFO_MARK)
            return false
        if (flags & RButtonWin32Hook.LLMHF_LOWER_IL_INJECTED)
            return false
        if (flags & RButtonWin32Hook.LLMHF_INJECTED) {
            if ((extraInfo & 0xFFFFFFFF) = RButtonWin32Hook.AHK_SEND_LEVEL_ZERO)
                return false
            return (msg = RButtonWin32Hook.WM_RBUTTONDOWN
                || msg = RButtonWin32Hook.WM_RBUTTONUP
                || msg = RButtonWin32Hook.WM_MOUSEWHEEL
                || msg = RButtonWin32Hook.WM_MOUSEHWHEEL)
        }
        return true
    }

    ; Convert a raw 32-bit MSLLHOOKSTRUCT.mouseData high word into a signed 16-bit delta
    static DecodeSignedHighWord(mouseData) {
        hi := (mouseData >> 16) & 0xFFFF
        return (hi >= 0x8000) ? (hi - 0x10000) : hi
    }

    ; Build SendInput mouse item descriptors for Click / Drag actions (pure helper)
    static BuildClickBatch() {
        return [
            { flags: RButtonWin32Hook.MOUSEEVENTF_RIGHTDOWN, mouseData: 0 },
            { flags: RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, mouseData: 0 }
        ]
    }

    static BuildDragBatch(action, sentCount := 0) {
        batch := []
        if (!sentCount)
            batch.Push({ flags: RButtonWin32Hook.MOUSEEVENTF_RIGHTDOWN, mouseData: 0 })
        for index, ev in action.events {
            if (index < sentCount)
                continue
            if ev.HasOwnProp("axis") {
                flag := (ev.axis = "H") ? RButtonWin32Hook.MOUSEEVENTF_HWHEEL : RButtonWin32Hook.MOUSEEVENTF_WHEEL
                batch.Push({ flags: flag, mouseData: ev.delta & 0xFFFFFFFF })
            } else {
                batch.Push(RButtonWin32Hook.MouseButtonToInput(ev.button, ev.down))
            }
        }
        return batch
    }

    static MouseButtonToInput(buttonName, isDown) {
        if (buttonName = "RButton")
            return { flags: isDown ? RButtonWin32Hook.MOUSEEVENTF_RIGHTDOWN : RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, mouseData: 0 }
        if (buttonName = "LButton")
            return { flags: isDown ? RButtonWin32Hook.MOUSEEVENTF_LEFTDOWN : RButtonWin32Hook.MOUSEEVENTF_LEFTUP, mouseData: 0 }
        if (buttonName = "MButton")
            return { flags: isDown ? RButtonWin32Hook.MOUSEEVENTF_MIDDLEDOWN : RButtonWin32Hook.MOUSEEVENTF_MIDDLEUP, mouseData: 0 }
        if (buttonName = "XButton1")
            return { flags: isDown ? RButtonWin32Hook.MOUSEEVENTF_XDOWN : RButtonWin32Hook.MOUSEEVENTF_XUP, mouseData: 1 }
        if (buttonName = "XButton2")
            return { flags: isDown ? RButtonWin32Hook.MOUSEEVENTF_XDOWN : RButtonWin32Hook.MOUSEEVENTF_XUP, mouseData: 2 }
        return ""
    }

    IsDeferredActive() {
        return this.active
    }

    ; Activate deferred RButton handling. In test mode, OS hooks are skipped
    ; unless InstallOsHooks() is explicitly called by a hook smoke test.
    Activate(installOsHooks := "") {
        this.Deactivate()
        this.active := true

        shouldInstall := (installOsHooks = "") ? !__AHKM_TEST_MODE : (installOsHooks ? true : false)
        if (!shouldInstall) {
            this.RefreshForegroundScopeOnly()
            return true
        }

        if !this.InstallOsHooks() {
            this.active := false
            return false
        }
        return true
    }

    Deactivate() {
        this.UninstallOsHooks()
        this.machine.HardReset()
        this.active := false
        this.fgHwnd := 0
        this.fgDirty := true
        this.isOwn := false
        this.wakePosted := false
    }

    InstallOsHooks() {
        if (this.osHooksInstalled)
            return true

        this.wakeHandler := ObjBindMethod(this, "OnWakeMessage")
        OnMessage(RButtonWin32Hook.WM_APP_WAKE, this.wakeHandler)

        this.mouseCbObj := ObjBindMethod(this, "MouseProc")
        this.mouseCbPtr := CallbackCreate(this.mouseCbObj, "Fast", 3)
        if (!this.mouseCbPtr) {
            this.UninstallOsHooks()
            return false
        }

        hMod := DllCall("Kernel32\GetModuleHandleW", "Ptr", 0, "Ptr")
        this.hMouseHook := DllCall("User32\SetWindowsHookExW", "Int", RButtonWin32Hook.WH_MOUSE_LL, "Ptr", this.mouseCbPtr, "Ptr", hMod, "UInt", 0, "Ptr")
        if (!this.hMouseHook) {
            this.UninstallOsHooks()
            return false
        }

        this.winEventCbObj := ObjBindMethod(this, "WinEventProc")
        this.winEventCbPtr := CallbackCreate(this.winEventCbObj, "Fast", 7)
        if (!this.winEventCbPtr) {
            this.UninstallOsHooks()
            return false
        }

        this.hWinEventHook := DllCall("User32\SetWinEventHook"
            , "UInt", RButtonWin32Hook.EVENT_SYSTEM_FOREGROUND
            , "UInt", RButtonWin32Hook.EVENT_SYSTEM_FOREGROUND
            , "Ptr", 0
            , "Ptr", this.winEventCbPtr
            , "UInt", 0
            , "UInt", 0
            , "UInt", RButtonWin32Hook.WINEVENT_OUTOFCONTEXT
            , "Ptr")
        if (!this.hWinEventHook) {
            this.UninstallOsHooks()
            return false
        }

        this.osHooksInstalled := true
        RButtonWin32Hook.RegisterActiveHook(this)
        this.RefreshForeground()
        return true
    }

    UninstallOsHooks() {
        RButtonWin32Hook.UnregisterActiveHook(this)

        if (this.hWinEventHook) {
            try DllCall("User32\UnhookWinEvent", "Ptr", this.hWinEventHook)
            this.hWinEventHook := 0
        }
        if (this.hMouseHook) {
            try DllCall("User32\UnhookWindowsHookEx", "Ptr", this.hMouseHook)
            this.hMouseHook := 0
        }
        if (this.winEventCbPtr) {
            try CallbackFree(this.winEventCbPtr)
            this.winEventCbPtr := 0
        }
        if (this.mouseCbPtr) {
            try CallbackFree(this.mouseCbPtr)
            this.mouseCbPtr := 0
        }
        if (this.wakeHandler != "") {
            try OnMessage(RButtonWin32Hook.WM_APP_WAKE, this.wakeHandler, 0)
            this.wakeHandler := ""
        }
        this.mouseCbObj := ""
        this.winEventCbObj := ""
        this.osHooksInstalled := false
    }

    static RegisterActiveHook(hookObj) {
        if (!RButtonWin32Hook._exitRegistered) {
            OnExit(RButtonWin32Hook.OnAppExit)
            RButtonWin32Hook._exitRegistered := true
        }
        for _, existing in RButtonWin32Hook._activeHooks {
            if (existing = hookObj)
                return
        }
        RButtonWin32Hook._activeHooks.Push(hookObj)
    }

    static UnregisterActiveHook(hookObj) {
        idx := RButtonWin32Hook._activeHooks.Length
        while (idx >= 1) {
            if (RButtonWin32Hook._activeHooks[idx] = hookObj)
                RButtonWin32Hook._activeHooks.RemoveAt(idx)
            idx--
        }
    }

    static OnAppExit(*) {
        hooks := []
        for _, h in RButtonWin32Hook._activeHooks
            hooks.Push(h)
        for _, h in hooks
            try h.UninstallOsHooks()
    }

    ; Lightweight foreground-change callback: never queries process paths here.
    WinEventProc(hWinEventHook, event, hwnd, idObject, idChild, idEventThread, dwmsEventTime) {
        this.InvalidateForeground()
    }

    InvalidateForeground() {
        this.fgDirty := true
        this.fgHwnd := 0
        this.isOwn := false
        this.machine.Reset()
        this.owner.OnDeferredRButtonEnd()
        this.PostWake()
    }

    ; Low-level mouse hook callback (fast path: never calls SendInput or process queries)
    MouseProc(nCode, wParam, lParam) {
        if (nCode < 0 || !this.active)
            return DllCall("User32\CallNextHookEx", "Ptr", 0, "Int", nCode, "Ptr", wParam, "Ptr", lParam, "Ptr")

        msg := wParam & 0xFFFFFFFF

        ; Fast exit for WM_MOUSEMOVE when not waiting on drag threshold
        if (msg = RButtonWin32Hook.WM_MOUSEMOVE && !this.machine.IsTrackingMove())
            return DllCall("User32\CallNextHookEx", "Ptr", 0, "Int", nCode, "Ptr", wParam, "Ptr", lParam, "Ptr")

        ; Ordinary clicks and scrolling need no window, DPI or modifier queries.
        ; After RightUp, a previously consumed side button may still owe its up.
        if (msg != RButtonWin32Hook.WM_RBUTTONDOWN && this.machine.state = RButtonStateMachine.STATE_IDLE
            && !this.machine.swallowedOtherButtons.Count)
            return DllCall("User32\CallNextHookEx", "Ptr", 0, "Int", nCode, "Ptr", wParam, "Ptr", lParam, "Ptr")

        flags := NumGet(lParam, 12, "UInt")
        extraInfo := NumGet(lParam, A_PtrSize = 8 ? 24 : 20, "UPtr")
        if !RButtonWin32Hook.AcceptMouse(flags, extraInfo, msg)
            return DllCall("User32\CallNextHookEx", "Ptr", 0, "Int", nCode, "Ptr", wParam, "Ptr", lParam, "Ptr")

        ; Decode mouse event type
        eventType := ""
        delta := 0
        buttonName := ""
        if (msg = RButtonWin32Hook.WM_RBUTTONDOWN) {
            eventType := "RightDown"
        } else if (msg = RButtonWin32Hook.WM_RBUTTONUP) {
            eventType := "RightUp"
        } else if (msg = RButtonWin32Hook.WM_MOUSEMOVE) {
            eventType := "Move"
        } else if (msg = RButtonWin32Hook.WM_MOUSEWHEEL) {
            eventType := "Wheel"
            delta := RButtonWin32Hook.DecodeSignedHighWord(NumGet(lParam, 8, "UInt"))
        } else if (msg = RButtonWin32Hook.WM_MOUSEHWHEEL) {
            eventType := "HWheel"
            delta := RButtonWin32Hook.DecodeSignedHighWord(NumGet(lParam, 8, "UInt"))
        } else if (msg = RButtonWin32Hook.WM_LBUTTONDOWN) {
            eventType := "OtherDown", buttonName := "LButton"
        } else if (msg = RButtonWin32Hook.WM_LBUTTONUP) {
            eventType := "OtherUp", buttonName := "LButton"
        } else if (msg = RButtonWin32Hook.WM_MBUTTONDOWN) {
            eventType := "OtherDown", buttonName := "MButton"
        } else if (msg = RButtonWin32Hook.WM_MBUTTONUP) {
            eventType := "OtherUp", buttonName := "MButton"
        } else if (msg = RButtonWin32Hook.WM_XBUTTONDOWN || msg = RButtonWin32Hook.WM_XBUTTONUP) {
            xBtn := (NumGet(lParam, 8, "UInt") >> 16) & 0xFFFF
            if (xBtn = 1)
                buttonName := "XButton1"
            else if (xBtn = 2)
                buttonName := "XButton2"
            if (buttonName != "")
                eventType := (msg = RButtonWin32Hook.WM_XBUTTONDOWN) ? "OtherDown" : "OtherUp"
        }

        if (eventType = "")
            return DllCall("User32\CallNextHookEx", "Ptr", 0, "Int", nCode, "Ptr", wParam, "Ptr", lParam, "Ptr")

        ; Detect stale foreground HWND before WinEvent fires (also clears stale isOwn)
        curFg := DllCall("User32\GetForegroundWindow", "Ptr")
        if (curFg != this.fgHwnd)
            this.InvalidateForeground()

        ; Never intercept while capturing keys or interacting with AHKeyMap's own GUI
        if (IsCapturing || this.isOwn) {
            if (this.machine.IsPhysicallyHeld() || this.machine.HasPendingWork()) {
                this.machine.Reset()
                this.owner.OnDeferredRButtonEnd()
            }
            ; If a physical RButtonDown was consumed earlier, still let state machine
            ; clean up matching RightUp/OtherUp safely.
            if (eventType != "RightUp" && eventType != "OtherUp")
                return DllCall("User32\CallNextHookEx", "Ptr", 0, "Int", nCode, "Ptr", wParam, "Ptr", lParam, "Ptr")
        }

        x := NumGet(lParam, 0, "Int")
        y := NumGet(lParam, 4, "Int")

        sameTarget := true
        if (this.fgHwnd = 0) {
            sameTarget := false
        } else if (eventType = "RightDown" || this.machine.IsTrackingMove()) {
            hitHwnd := RButtonWin32Hook.GetRootWindowAtPoint(x, y)
            sameTarget := (hitHwnd = this.fgHwnd)
        }

        plain := true
        if (eventType = "RightDown" || eventType = "Wheel" || eventType = "HWheel" || eventType = "OtherDown")
            plain := RButtonWin32Hook.IsPlainModifiers(buttonName, this.isSendingTarget)

        beforeState := this.machine.state
        consumed := this.machine.OnMouseEvent(eventType, x, y, delta, buttonName, sameTarget, plain)
        afterState := this.machine.state

        ; Keep PathCEngine's RButton session synchronized when entering/leaving
        ; active hold so RButton + KeyboardKey combos and repeats work seamlessly.
        if (beforeState != afterState || (eventType = "RightDown" && consumed)) {
            if (afterState = RButtonStateMachine.STATE_WAITING)
                this.owner.OnDeferredRButtonDown()
            else if (afterState = RButtonStateMachine.STATE_IDLE
                || afterState = RButtonStateMachine.STATE_CANCELED
                || afterState = RButtonStateMachine.STATE_RESTORING)
                this.owner.OnDeferredRButtonEnd()
        }

        if (this.machine.HasPendingWork() || this.fgDirty)
            this.PostWake()

        if (consumed)
            return 1

        return DllCall("User32\CallNextHookEx", "Ptr", 0, "Int", nCode, "Ptr", wParam, "Ptr", lParam, "Ptr")
    }

    PostWake() {
        if (this.wakePosted || !this.osHooksInstalled)
            return
        this.wakePosted := DllCall("User32\PostMessageW", "Ptr", A_ScriptHwnd, "UInt", RButtonWin32Hook.WM_APP_WAKE, "Ptr", 0, "Ptr", 0)
    }

    ; Runs outside WH_MOUSE_LL on AHK's main message loop: refreshes foreground
    ; scope/DPI when dirty and drains all queued SendInput / target-key actions.
    OnWakeMessage(wParam, lParam, msg, hwnd) {
        ; Keep the wake outstanding while SendInput can re-enter MouseProc.
        try {
            if (!this.active)
                return 0
            if (this.fgDirty || this.fgHwnd != DllCall("User32\GetForegroundWindow", "Ptr"))
                this.RefreshForeground()
            this.DrainActions()
        } finally {
            this.wakePosted := false
            if (this.active && (this.fgDirty || this.machine.HasPendingWork()))
                this.PostWake()
        }
        return 0
    }

    DrainActions() {
        while (true) {
            if (IsCapturing) {
                this.machine.Reset()
                this.owner.OnDeferredRButtonEnd()
                break
            }
            action := this.machine.PopAction()
            if (action = "")
                break

            ; Drop queued actions if foreground switched before dispatch
            if (this.osHooksInstalled && this.fgHwnd != DllCall("User32\GetForegroundWindow", "Ptr")) {
                this.RefreshForeground()
                break
            }

            if ((action.type = "Click" || action.type = "Drag") && this.osHooksInstalled
                && RButtonWin32Hook.GetCursorRootWindow() != this.fgHwnd) {
                if (action.type = "Drag")
                    this.machine.Reset()
                continue
            }
            if (action.type = "Click") {
                batch := RButtonWin32Hook.BuildClickBatch()
                sent := this.SendMouseBatch(batch)
                if (sent = 1)
                    this.SendMouseBatch([{ flags: RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, mouseData: 0 }])
            } else if (action.type = "Drag") {
                this.ReplayDrag(action)
            } else if (action.type = "WheelTrigger" || action.type = "OtherTriggerDown") {
                this.isSendingTarget := true
                try {
                    count := action.type = "WheelTrigger" ? action.count : 1
                    loop count {
                        if (!this.active || action.epoch != this.machine.epoch)
                            break
                        if (A_Index > 1 && this.osHooksInstalled && this.fgHwnd != DllCall("User32\GetForegroundWindow", "Ptr")) {
                            this.RefreshForeground()
                            return
                        }
                        this.owner.DispatchRButtonSource(action.sourceKey, action.pressId)
                    }
                } finally {
                    this.isSendingTarget := false
                }
            } else if (action.type = "OtherTriggerUp") {
                this.owner.DispatchRButtonOtherUp(action.sourceKey)
            }
        }
    }

    ReplayDrag(action) {
        sentCount := 0
        ; A release can arrive during SendInput. Append it without replaying down twice.
        while (sentCount < 1 + action.events.Length) {
            batch := RButtonWin32Hook.BuildDragBatch(action, sentCount)
            sent := this.SendMouseBatch(batch)
            sentCount += sent
            if (sent != batch.Length || action.epoch != this.machine.epoch) {
                if (sentCount > 0)
                    this.ReleaseReplayedButtons(action, sentCount)
                if (action.epoch = this.machine.epoch)
                    this.machine.Reset()
                return
            }
        }
        this.machine.MarkDragSent(action)
    }

    ReleaseReplayedButtons(action, sentCount) {
        held := Map("RButton", true)
        loop sentCount - 1 {
            ev := action.events[A_Index]
            if ev.HasOwnProp("button")
                held[ev.button] := ev.down
        }
        releases := []
        for button, down in held {
            if (down)
                releases.Push(RButtonWin32Hook.MouseButtonToInput(button, false))
        }
        this.SendMouseBatch(releases)
    }

    RefreshForeground() {
        this.fgDirty := false
        hwnd := DllCall("User32\GetForegroundWindow", "Ptr")
        pid := 0
        if (hwnd)
            DllCall("User32\GetWindowThreadProcessId", "Ptr", hwnd, "UInt*", &pid)

        this.fgHwnd := hwnd
        this.isOwn := (pid != 0 && pid = this.ownPid)

        ; Cancel any stale Path C RButton repeats on foreground transition
        this.owner.OnDeferredRButtonEnd()

        if (!hwnd || this.isOwn) {
            this.machine.SetFocus(false, "", 4, 4)
            return
        }

        thresh := RButtonWin32Hook.GetDragThresholdForWindow(hwnd)
        scope := this.owner.EvaluateRButtonScope()
        this.machine.SetFocus(scope.hasAny, scope.eligibleMouseSources, thresh.x, thresh.y)
    }

    ; Headless refresh for unit/integration tests without OS hooks
    RefreshForegroundScopeOnly() {
        this.owner.OnDeferredRButtonEnd()
        scope := this.owner.EvaluateRButtonScope()
        this.machine.SetFocus(scope.hasAny, scope.eligibleMouseSources, 4, 4)
    }

    SendMouseBatch(items) {
        if (items.Length = 0)
            return 0
        if (this.sendMouseHook != "") {
            result := this.sendMouseHook.Call(items)
            return IsObject(result) && result.HasOwnProp("sent") ? result.sent : items.Length
        }
        if (__AHKM_TEST_MODE)
            return items.Length

        cbSize := (A_PtrSize = 8) ? 40 : 28
        miOffset := (A_PtrSize = 8) ? 8 : 4
        extraOffset := (A_PtrSize = 8) ? 32 : 24

        buf := Buffer(cbSize * items.Length, 0)
        for idx, item in items {
            base := (idx - 1) * cbSize
            NumPut("UInt", 0, buf, base)                                          ; type = INPUT_MOUSE (0)
            NumPut("UInt", item.mouseData & 0xFFFFFFFF, buf, base + miOffset + 8) ; mi.mouseData
            NumPut("UInt", item.flags, buf, base + miOffset + 12)                 ; mi.dwFlags
            NumPut("UPtr", RButtonWin32Hook.EXTRA_INFO_MARK, buf, base + extraOffset)
        }
        return DllCall("User32\SendInput", "UInt", items.Length, "Ptr", buf.Ptr, "Int", cbSize, "UInt")
    }

    static GetCursorRootWindow() {
        prevCtx := EnterPerMonitorDpiContext()
        try {
            pt := Buffer(8, 0)
            if !DllCall("User32\GetCursorPos", "Ptr", pt.Ptr, "Int")
                return 0
            return RButtonWin32Hook.GetRootWindowAtPointRaw(NumGet(pt, 0, "Int"), NumGet(pt, 4, "Int"))
        } finally {
            LeavePerMonitorDpiContext(prevCtx)
        }
    }

    static GetRootWindowAtPoint(x, y) {
        prevCtx := EnterPerMonitorDpiContext()
        try return RButtonWin32Hook.GetRootWindowAtPointRaw(x, y)
        finally LeavePerMonitorDpiContext(prevCtx)
    }

    static GetRootWindowAtPointRaw(x, y) {
        if (A_PtrSize = 8) {
            ptPacked := (x & 0xFFFFFFFF) | (y << 32)
            hwnd := DllCall("User32\WindowFromPoint", "Int64", ptPacked, "Ptr")
        } else {
            hwnd := DllCall("User32\WindowFromPoint", "Int", x, "Int", y, "Ptr")
        }
        if (!hwnd)
            return 0
        root := DllCall("User32\GetAncestor", "Ptr", hwnd, "UInt", RButtonWin32Hook.GA_ROOT, "Ptr")
        return root ? root : hwnd
    }

    static GetDragThresholdForWindow(hwnd) {
        dpi := 96
        try {
            d := DllCall("User32\GetDpiForWindow", "Ptr", hwnd, "UInt")
            if (d >= 96)
                dpi := d
        }
        cx := 0
        cy := 0
        try {
            cx := DllCall("User32\GetSystemMetricsForDpi", "Int", RButtonWin32Hook.SM_CXDRAG, "UInt", dpi, "Int")
            cy := DllCall("User32\GetSystemMetricsForDpi", "Int", RButtonWin32Hook.SM_CYDRAG, "UInt", dpi, "Int")
        } catch {
            cx := DllCall("User32\GetSystemMetrics", "Int", RButtonWin32Hook.SM_CXDRAG, "Int")
            cy := DllCall("User32\GetSystemMetrics", "Int", RButtonWin32Hook.SM_CYDRAG, "Int")
        }
        return { x: cx > 0 ? cx : 4, y: cy > 0 ? cy : 4 }
    }

    ; Ensure no conflicting modifier or other mouse button is physically held.
    ; excludeButton skips checking the button currently firing OtherDown.
    ; skipKeyboardMods skips keyboard modifiers while our own SendInput is
    ; momentarily holding synthetic Ctrl/Shift/Alt/Win for a target shortcut.
    static IsPlainModifiers(excludeButton := "", skipKeyboardMods := false) {
        static vks := [
            { vk: 0x11, name: "", isKb: true },         ; VK_CONTROL
            { vk: 0x10, name: "", isKb: true },         ; VK_SHIFT
            { vk: 0x12, name: "", isKb: true },         ; VK_MENU (Alt)
            { vk: 0x5B, name: "", isKb: true },         ; VK_LWIN
            { vk: 0x5C, name: "", isKb: true },         ; VK_RWIN
            { vk: 0x01, name: "LButton", isKb: false },  ; VK_LBUTTON
            { vk: 0x04, name: "MButton", isKb: false },  ; VK_MBUTTON
            { vk: 0x05, name: "XButton1", isKb: false }, ; VK_XBUTTON1
            { vk: 0x06, name: "XButton2", isKb: false }  ; VK_XBUTTON2
        ]
        for _, entry in vks {
            if (skipKeyboardMods && entry.isKb)
                continue
            if (excludeButton != "" && entry.name = excludeButton)
                continue
            if (DllCall("User32\GetAsyncKeyState", "Int", entry.vk, "Short") < 0)
                return false
        }
        return true
    }
}
