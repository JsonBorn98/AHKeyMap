#Requires AutoHotkey v2.0
#SingleInstance Force

global __AHKM_TEST_MODE := true
global __AHKM_CONFIG_DIR := A_Temp "\AHKeyMapTests\" A_ScriptName "-" A_TickCount "\configs"

#Include "..\..\src\AHKeyMap.ahk"
#Include "..\support\TestBase.ahk"

CurrentLangCode := "en-US"

RegisterTest("Pure right-click within threshold replays Click and never enters Switching", Test_PureRightClick_ReplaysClick)
RegisterTest("RButton + Wheel transitions to Switching, ignores later movement, and suppresses RightUp", Test_RightWheel_SuppressesRightUpWithoutClick)
RegisterTest("High-resolution wheel accumulates 120 units, resets on reversal, and drops partial remainder on release", Test_HighResWheel_AccumulationAndReversal)
RegisterTest("Horizontal wheel supports WheelLeft/WheelRight and resets remainder on axis switch", Test_HorizontalWheel_AndAxisSwitch)
RegisterTest("Exceeding drag threshold restores Drag and passes through subsequent move, wheel, and release", Test_DragThreshold_RestoresAndPassesThrough)
RegisterTest("Fast flick batches drag, wheel, and early release in order", Test_FastFlick_BatchesDragWheelAndRelease)
RegisterTest("Unmapped other button during Waiting preserves RIGHTDOWN before LBUTTONDOWN for rocker gestures", Test_RockerGesture_OrdersRightDownBeforeLeftDown)
RegisterTest("A queued rocker gesture preserves wheel and release order", Test_RockerGesture_InterleavedWheelAndRelease)
RegisterTest("Mapped other mouse button during Waiting triggers combo and suppresses both Up events", Test_MappedOtherMouseButton_TriggersAndSuppressesUp)
RegisterTest("Unbound wheel direction during Waiting restores right-drag with that wheel event", Test_UnboundWheelDirection_RestoresRightDrag)
RegisterTest("Reset mid-hold cancels session, swallows orphan RightUp, and self-heals on fresh RightDown", Test_ResetMidHold_CancelsAndSelfHeals)
RegisterTest("Non-plain modifiers and mismatched target windows pass through natively", Test_NonPlainAndMismatchedTarget_PassThrough)
RegisterTest("External keyboard combo notification moves Waiting to Switching and keeps IsPhysicallyHeld true", Test_ExternalKeyboardCombo_TransitionsToSwitching)
RegisterTest("AcceptMouse allows driver-forwarded RButton/Wheel while blocking own mark and lower-IL injection", Test_AcceptMouse_FilteringRules)
RegisterTest("DecodeSignedHighWord decodes positive and negative wheel deltas", Test_DecodeSignedHighWord)
RegisterTest("BuildClickBatch and BuildDragBatch emit exact Win32 mouse event order", Test_BuildBatches_Order)

RunRegisteredTests()

MakeWheelMachine(wheelUp := true, wheelDown := true, extraSources := "", threshX := 4, threshY := 4) {
    m := RButtonStateMachine()
    sources := Map()
    if (wheelUp)
        sources["WheelUp"] := true
    if (wheelDown)
        sources["WheelDown"] := true
    if (IsObject(extraSources)) {
        for k, v in extraSources
            sources[k] := v
    }
    m.SetFocus(true, sources, threshX, threshY)
    return m
}

Test_PureRightClick_ReplaysClick() {
    m := MakeWheelMachine()

    AssertTrue(m.OnMouseEvent("RightDown", 100, 100))
    AssertEq("Waiting", m.state)
    AssertTrue(m.IsPhysicallyHeld())

    ; Micro-jitter below 4px threshold stays in Waiting
    AssertFalse(m.OnMouseEvent("Move", 103, 102))
    AssertEq("Waiting", m.state)

    AssertTrue(m.OnMouseEvent("RightUp", 103, 102))
    AssertEq("Idle", m.state)
    AssertFalse(m.IsPhysicallyHeld())

    action := m.PopAction()
    AssertEq("Click", action.type)
    AssertEq("", m.PopAction())
}

Test_RightWheel_SuppressesRightUpWithoutClick() {
    m := MakeWheelMachine()

    AssertTrue(m.OnMouseEvent("RightDown", 200, 200))
    AssertTrue(m.OnMouseEvent("Wheel", 201, 201, -360))
    AssertEq("Switching", m.state)

    ; Large movement after switching must never restore right-drag
    AssertFalse(m.OnMouseEvent("Move", 450, 200))
    AssertEq("Switching", m.state)

    AssertTrue(m.OnMouseEvent("Wheel", 450, 200, 120))
    AssertTrue(m.OnMouseEvent("RightUp", 450, 200))
    AssertEq("Idle", m.state)

    a1 := m.PopAction()
    AssertEq("WheelTrigger", a1.type)
    AssertEq("WheelDown", a1.sourceKey)
    AssertEq(3, a1.count)

    a2 := m.PopAction()
    AssertEq("WheelTrigger", a2.type)
    AssertEq("WheelUp", a2.sourceKey)
    AssertEq(1, a2.count)

    ; No Click or Drag action emitted
    AssertEq("", m.PopAction())
}

Test_HighResWheel_AccumulationAndReversal() {
    m := MakeWheelMachine()

    ; Sub-120 scroll still enters Switching and suppresses RightUp with zero triggers
    AssertTrue(m.OnMouseEvent("RightDown", 10, 10))
    AssertTrue(m.OnMouseEvent("Wheel", 10, 10, 60))
    AssertEq("Switching", m.state)
    AssertTrue(m.OnMouseEvent("RightUp", 10, 10))
    AssertEq("", m.PopAction())

    ; +90 then reversal -60, -60 should reset +90 and emit exactly 1 WheelDown
    AssertTrue(m.OnMouseEvent("RightDown", 10, 10))
    AssertTrue(m.OnMouseEvent("Wheel", 10, 10, 90))
    AssertTrue(m.OnMouseEvent("Wheel", 10, 10, -60))
    AssertTrue(m.OnMouseEvent("Wheel", 10, 10, -60))
    AssertTrue(m.OnMouseEvent("RightUp", 10, 10))

    a := m.PopAction()
    AssertEq("WheelTrigger", a.type)
    AssertEq("WheelDown", a.sourceKey)
    AssertEq(1, a.count)
    AssertEq("", m.PopAction())
}

Test_HorizontalWheel_AndAxisSwitch() {
    extras := Map("WheelLeft", true, "WheelRight", true)
    m := MakeWheelMachine(true, true, extras)

    AssertTrue(m.OnMouseEvent("RightDown", 50, 50))
    AssertTrue(m.OnMouseEvent("Wheel", 50, 50, 60))
    AssertTrue(m.OnMouseEvent("HWheel", 50, 50, 120))
    AssertTrue(m.OnMouseEvent("HWheel", 50, 50, -120))
    AssertTrue(m.OnMouseEvent("RightUp", 50, 50))

    a1 := m.PopAction()
    AssertEq("WheelTrigger", a1.type)
    AssertEq("WheelRight", a1.sourceKey)
    AssertEq(1, a1.count)

    a2 := m.PopAction()
    AssertEq("WheelTrigger", a2.type)
    AssertEq("WheelLeft", a2.sourceKey)
    AssertEq(1, a2.count)
    AssertEq("", m.PopAction())
}

Test_DragThreshold_RestoresAndPassesThrough() {
    m := MakeWheelMachine(true, true, "", 4, 4)

    AssertTrue(m.OnMouseEvent("RightDown", 100, 100))
    AssertFalse(m.OnMouseEvent("Move", 104, 100))
    AssertEq("Restoring", m.state)

    drag := m.PopAction()
    AssertEq("Drag", drag.type)
    AssertEq(0, drag.events.Length)

    ; After SendInput delivers RIGHTDOWN, state returns to Idle so everything passes through
    m.MarkDragSent()
    AssertEq("Idle", m.state)
    AssertFalse(m.OnMouseEvent("Move", 150, 100))
    AssertFalse(m.OnMouseEvent("Wheel", 150, 100, -120))
    AssertFalse(m.OnMouseEvent("RightUp", 150, 100))
    AssertEq("", m.PopAction())
}

Test_FastFlick_BatchesDragWheelAndRelease() {
    m := MakeWheelMachine(true, true, "", 4, 4)

    AssertTrue(m.OnMouseEvent("RightDown", 0, 0))
    AssertFalse(m.OnMouseEvent("Move", 5, 0))
    AssertEq("Restoring", m.state)

    ; Wheel and RightUp arrive BEFORE Drag is flushed
    AssertTrue(m.OnMouseEvent("Wheel", 5, 0, -120))
    AssertTrue(m.OnMouseEvent("RightUp", 5, 0))
    AssertEq("Idle", m.state)

    drag := m.PopAction()
    AssertEq("Drag", drag.type)
    AssertEq(2, drag.events.Length)
    AssertEq(-120, drag.events[1].delta)
    AssertEq("RButton", drag.events[2].button)
    AssertFalse(drag.events[2].down)
    AssertEq("", m.PopAction())
}

Test_RockerGesture_OrdersRightDownBeforeLeftDown() {
    m := MakeWheelMachine()

    AssertTrue(m.OnMouseEvent("RightDown", 100, 100))
    ; LButton is NOT mapped -> restore right-drag and preserve RIGHTDOWN before LBUTTONDOWN
    AssertTrue(m.OnMouseEvent("OtherDown", 100, 100, 0, "LButton"))
    AssertEq("Restoring", m.state)
    AssertTrue(m.OnMouseEvent("OtherUp", 100, 100, 0, "LButton"))
    AssertTrue(m.OnMouseEvent("RightUp", 100, 100))
    AssertEq("Idle", m.state)

    drag := m.PopAction()
    AssertEq("Drag", drag.type)
    AssertEq(3, drag.events.Length)
    AssertEq("LButton", drag.events[1].button)
    AssertTrue(drag.events[1].down)
    AssertEq("LButton", drag.events[2].button)
    AssertFalse(drag.events[2].down)

    batch := RButtonWin32Hook.BuildDragBatch(drag)
    AssertEq(4, batch.Length)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTDOWN, batch[1].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_LEFTDOWN, batch[2].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_LEFTUP, batch[3].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, batch[4].flags)
}

Test_RockerGesture_InterleavedWheelAndRelease() {
    m := MakeWheelMachine()
    m.OnMouseEvent("RightDown")
    AssertTrue(m.OnMouseEvent("OtherDown", 0, 0, 0, "LButton"))
    AssertTrue(m.OnMouseEvent("Wheel", 0, 0, 120))
    AssertTrue(m.OnMouseEvent("RightUp"))
    AssertTrue(m.OnMouseEvent("OtherUp", 0, 0, 0, "LButton"))

    batch := RButtonWin32Hook.BuildDragBatch(m.PopAction())
    AssertEq(5, batch.Length)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTDOWN, batch[1].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_LEFTDOWN, batch[2].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_WHEEL, batch[3].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, batch[4].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_LEFTUP, batch[5].flags)
}

Test_MappedOtherMouseButton_TriggersAndSuppressesUp() {
    extras := Map("MButton", true)
    m := MakeWheelMachine(true, true, extras)

    AssertTrue(m.OnMouseEvent("RightDown", 50, 50))
    AssertTrue(m.OnMouseEvent("OtherDown", 50, 50, 0, "MButton"))
    AssertEq("Switching", m.state)
    AssertTrue(m.OnMouseEvent("OtherUp", 50, 50, 0, "MButton"))
    AssertTrue(m.OnMouseEvent("RightUp", 50, 50))
    AssertEq("Idle", m.state)

    a1 := m.PopAction()
    AssertEq("OtherTriggerDown", a1.type)
    AssertEq("MButton", a1.sourceKey)

    a2 := m.PopAction()
    AssertEq("OtherTriggerUp", a2.type)
    AssertEq("MButton", a2.sourceKey)
    AssertEq("", m.PopAction())
}

Test_UnboundWheelDirection_RestoresRightDrag() {
    ; Only WheelUp is mapped; scrolling WheelDown while Waiting restores drag + WheelDown
    m := MakeWheelMachine(true, false)

    AssertTrue(m.OnMouseEvent("RightDown", 0, 0))
    AssertTrue(m.OnMouseEvent("Wheel", 0, 0, -120))
    AssertEq("Restoring", m.state)

    drag := m.PopAction()
    AssertEq("Drag", drag.type)
    AssertEq(1, drag.events.Length)
    AssertEq(-120, drag.events[1].delta)

    m.MarkDragSent()
    AssertFalse(m.OnMouseEvent("RightUp", 0, 0))
}

Test_ResetMidHold_CancelsAndSelfHeals() {
    m := MakeWheelMachine()

    AssertTrue(m.OnMouseEvent("RightDown", 10, 10))
    AssertTrue(m.OnMouseEvent("Wheel", 10, 10, 120))
    m.Reset()
    AssertEq("Canceled", m.state)
    AssertEq("", m.PopAction())

    ; Subsequent wheel passes through while Canceled; orphan RightUp is swallowed
    AssertFalse(m.OnMouseEvent("Wheel", 10, 10, -120))
    AssertTrue(m.OnMouseEvent("RightUp", 10, 10))
    AssertEq("Idle", m.state)
    AssertEq("", m.PopAction())

    ; Lost RightUp (e.g. UAC) self-heals on next fresh RightDown
    AssertTrue(m.OnMouseEvent("RightDown", 20, 20))
    m.Reset()
    AssertEq("Canceled", m.state)
    AssertTrue(m.OnMouseEvent("RightDown", 30, 30))
    AssertEq("Waiting", m.state)
}

Test_NonPlainAndMismatchedTarget_PassThrough() {
    m := MakeWheelMachine()

    ; Non-plain modifier (e.g. Ctrl held) passes RightDown and Wheel straight through
    AssertFalse(m.OnMouseEvent("RightDown", 0, 0, 0, "", true, false))
    AssertEq("Idle", m.state)
    AssertFalse(m.OnMouseEvent("Wheel", 0, 0, 120, "", true, false))

    ; Cursor over different window than foreground passes RightDown through
    AssertFalse(m.OnMouseEvent("RightDown", 0, 0, 0, "", false, true))
    AssertEq("Idle", m.state)

    ; Cursor leaves window before release -> no Click replay onto wrong window
    AssertTrue(m.OnMouseEvent("RightDown", 0, 0, 0, "", true, true))
    AssertTrue(m.OnMouseEvent("RightUp", 0, 0, 0, "", false, true))
    AssertEq("", m.PopAction())
}

Test_ExternalKeyboardCombo_TransitionsToSwitching() {
    ; Keyboard-only RButton mapping: hasAnyBinding=true, no mouse sources eligible
    m := RButtonStateMachine()
    m.SetFocus(true, Map(), 4, 4)

    AssertTrue(m.OnMouseEvent("RightDown", 100, 100))
    AssertEq("Waiting", m.state)
    AssertTrue(m.NotifyExternalCombo())
    AssertEq("Switching", m.state)
    AssertTrue(m.IsPhysicallyHeld())

    ; Movement after keyboard combo must not restore drag
    AssertFalse(m.OnMouseEvent("Move", 300, 100))
    AssertEq("Switching", m.state)

    AssertTrue(m.OnMouseEvent("RightUp", 300, 100))
    AssertEq("Idle", m.state)
    AssertEq("", m.PopAction())
}

Test_AcceptMouse_FilteringRules() {
    ; Physical events pass
    AssertTrue(RButtonWin32Hook.AcceptMouse(0, 0, RButtonWin32Hook.WM_RBUTTONDOWN))
    AssertTrue(RButtonWin32Hook.AcceptMouse(0, 0, RButtonWin32Hook.WM_XBUTTONDOWN))

    ; Mouse-driver-forwarded RButton/Wheel pass
    AssertTrue(RButtonWin32Hook.AcceptMouse(RButtonWin32Hook.LLMHF_INJECTED, 0, RButtonWin32Hook.WM_RBUTTONDOWN))
    AssertTrue(RButtonWin32Hook.AcceptMouse(RButtonWin32Hook.LLMHF_INJECTED, 0, RButtonWin32Hook.WM_RBUTTONUP))
    AssertTrue(RButtonWin32Hook.AcceptMouse(RButtonWin32Hook.LLMHF_INJECTED, 0, RButtonWin32Hook.WM_MOUSEWHEEL))
    AssertTrue(RButtonWin32Hook.AcceptMouse(RButtonWin32Hook.LLMHF_INJECTED, 0, RButtonWin32Hook.WM_MOUSEHWHEEL))

    ; Unrelated injected events (e.g. XButton or Move) are skipped
    AssertFalse(RButtonWin32Hook.AcceptMouse(RButtonWin32Hook.LLMHF_INJECTED, 0, RButtonWin32Hook.WM_XBUTTONDOWN))
    AssertFalse(RButtonWin32Hook.AcceptMouse(RButtonWin32Hook.LLMHF_INJECTED, 0, RButtonWin32Hook.WM_MOUSEMOVE))

    ; Own SendInput mark is always skipped (prevents recursion)
    AssertFalse(RButtonWin32Hook.AcceptMouse(1, 0xFFC3D44D, RButtonWin32Hook.WM_MOUSEWHEEL))
    AssertFalse(RButtonWin32Hook.AcceptMouse(1, 0xFFC3D44D, RButtonWin32Hook.WM_RBUTTONDOWN))
    AssertFalse(RButtonWin32Hook.AcceptMouse(RButtonWin32Hook.LLMHF_INJECTED, RButtonWin32Hook.EXTRA_INFO_MARK, RButtonWin32Hook.WM_RBUTTONDOWN))
    AssertFalse(RButtonWin32Hook.AcceptMouse(0, RButtonWin32Hook.EXTRA_INFO_MARK, RButtonWin32Hook.WM_RBUTTONUP))

    ; Lower-IL injected events are always skipped
    AssertFalse(RButtonWin32Hook.AcceptMouse(RButtonWin32Hook.LLMHF_INJECTED | RButtonWin32Hook.LLMHF_LOWER_IL_INJECTED, 0, RButtonWin32Hook.WM_MOUSEWHEEL))
}

Test_DecodeSignedHighWord() {
    AssertEq(120, RButtonWin32Hook.DecodeSignedHighWord(120 << 16))
    AssertEq(-120, RButtonWin32Hook.DecodeSignedHighWord((-120 & 0xFFFF) << 16))
    AssertEq(-360, RButtonWin32Hook.DecodeSignedHighWord((-360 & 0xFFFF) << 16))
    AssertEq(0, RButtonWin32Hook.DecodeSignedHighWord(0))
}

Test_BuildBatches_Order() {
    clickBatch := RButtonWin32Hook.BuildClickBatch()
    AssertEq(2, clickBatch.Length)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTDOWN, clickBatch[1].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, clickBatch[2].flags)

    dragAction := {
        type: "Drag",
        events: [{ axis: "V", delta: -120 }, { axis: "H", delta: 120 }, { button: "RButton", down: false }]
    }
    dragBatch := RButtonWin32Hook.BuildDragBatch(dragAction)
    AssertEq(4, dragBatch.Length)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTDOWN, dragBatch[1].flags)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_WHEEL, dragBatch[2].flags)
    AssertEq(-120 & 0xFFFFFFFF, dragBatch[2].mouseData)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_HWHEEL, dragBatch[3].flags)
    AssertEq(120, dragBatch[3].mouseData)
    AssertEq(RButtonWin32Hook.MOUSEEVENTF_RIGHTUP, dragBatch[4].flags)
}
