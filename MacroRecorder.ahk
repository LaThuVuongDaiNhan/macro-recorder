; ============================================================================
;  Macro Recorder – ghi và phát lại thao tác bàn phím + chuột
;  AutoHotkey v2
;
;  F9  : bắt đầu / dừng ghi
;  F10 : phát / dừng phát macro đang chọn
;
;  Cách hoạt động:
;   - Ghi: cài hook cấp thấp của Windows (WH_KEYBOARD_LL, WH_MOUSE_LL) để nhận
;     MỌI phím và thao tác chuột theo đúng thứ tự, đóng dấu thời gian bằng
;     QueryPerformanceCounter (chính xác dưới 1 ms).
;   - Phát: chờ tới đúng mốc thời gian của từng sự kiện (ngủ thô + quay vòng
;     chờ ở vài ms cuối), rồi gửi lại bằng SendInput / SetCursorPos.
;   - Xoay camera trong game: ghi thêm độ dịch chuyển thô của chuột (Raw Input)
;     và phát lại bằng di chuột tương đối, vì game 3D đọc kiểu này chứ không đọc vị trí con trỏ.
;   - Lưu: mỗi macro là một file .macro dạng text, gửi cho người khác được.
; ============================================================================
#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent

; ---------------- Cấu hình ----------------
HK_REC    := "F9"
HK_PLAY   := "F10"
MACRO_DIR := A_ScriptDir "\macros"

; ---------------- Khởi tạo ----------------
DirCreate(MACRO_DIR)
CoordMode("ToolTip", "Screen")
DllCall("winmm\timeBeginPeriod", "uint", 1)   ; để Sleep chính xác tới ~1 ms
OnExit(Cleanup)

QPF := 0
DllCall("QueryPerformanceFrequency", "int64*", &QPF)

Rec  := {on: false, events: [], t0: 0, screen: 0, kHook: 0, mHook: 0, kCb: 0, mCb: 0}
Play := {on: false, stop: false}
SKIP_VK := Map(GetKeyVK(HK_REC), 1, GetKeyVK(HK_PLAY), 1)   ; không ghi phím điều khiển

BuildGui()
RefreshList()
Hotkey(HK_REC, ToggleRecord)
Hotkey(HK_PLAY, TogglePlay, "T2")   ; T2: bấm lần nữa khi đang phát thì dừng được
OnMessage(0x00FF, OnRawInput)        ; WM_INPUT: độ dịch chuyển thô của chuột (xoay camera)

; ============================================================================
;  Tiện ích
; ============================================================================
Now() {
    global QPF
    c := 0
    DllCall("QueryPerformanceCounter", "int64*", &c)
    return c * 1000 / QPF          ; mili giây (số thực)
}

; Toạ độ chuột từ hook là toạ độ vật lý; chuyển luồng sang chế độ DPI
; per-monitor để SetCursorPos / GetCursorPos dùng cùng hệ toạ độ đó.
PMDpi() {
    try return DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")
    return 0
}
RestoreDpi(old) {
    if old
        try DllCall("SetThreadDpiAwarenessContext", "ptr", old, "ptr")
}

VirtualScreen() => [SysGet(76), SysGet(77), SysGet(78), SysGet(79)]   ; x, y, rộng, cao

CleanName(s) => Trim(RegExReplace(s, '[\\/:*?"<>|]', "_"))

SetStatus(text) {
    global SB
    SB.SetText("  " text)
}

; ============================================================================
;  GHI
; ============================================================================
ToggleRecord(*) {
    global Rec
    if Rec.on
        StopRecord(true)
    else
        StartRecord()
}

StartRecord() {
    global Rec, Play, HK_REC
    if Rec.on || Play.on
        return

    old := PMDpi()
    pt := Buffer(8, 0)
    DllCall("GetCursorPos", "ptr", pt)
    Rec.screen := VirtualScreen()
    RestoreDpi(old)

    ; Sự kiện đầu tiên: vị trí chuột lúc bắt đầu (để lần click đầu không bị lệch)
    Rec.events := [[0.0, "M", NumGet(pt, 0, "int"), NumGet(pt, 4, "int"), 0]]

    hMod := DllCall("GetModuleHandleW", "ptr", 0, "ptr")
    Rec.kCb := CallbackCreate(KeyProc, "F", 3)
    Rec.mCb := CallbackCreate(MouseProc, "F", 3)
    Rec.t0 := Now()
    Rec.on := true
    RawMouse(true)
    Rec.kHook := DllCall("SetWindowsHookExW", "int", 13, "ptr", Rec.kCb, "ptr", hMod, "uint", 0, "ptr")
    Rec.mHook := DllCall("SetWindowsHookExW", "int", 14, "ptr", Rec.mCb, "ptr", hMod, "uint", 0, "ptr")

    ToolTip("● Đang ghi…  (" HK_REC " để dừng)", 10, 10)
    SetStatus("Đang ghi…")
}

StopRecord(save := true) {
    global Rec, MainGui, MACRO_DIR
    if !Rec.on
        return
    Rec.on := false
    RawMouse(false)
    DllCall("UnhookWindowsHookEx", "ptr", Rec.kHook)
    DllCall("UnhookWindowsHookEx", "ptr", Rec.mHook)
    CallbackFree(Rec.kCb)
    CallbackFree(Rec.mCb)
    Rec.kHook := Rec.mHook := Rec.kCb := Rec.mCb := 0
    ToolTip()
    if !save
        return

    MainGui.Show()
    defName := "macro " FormatTime(, "yyyy-MM-dd HH.mm.ss")
    ib := InputBox("Đặt tên cho macro (" Rec.events.Length " thao tác):", "Lưu macro", "w320 h120", defName)
    if ib.Result != "OK" {
        SetStatus("Đã huỷ, không lưu.")
        return
    }
    name := CleanName(ib.Value)
    if name = ""
        name := defName
    path := SaveMacro(name, Rec.events, Rec.screen)
    RefreshList(path)
    SetStatus("Đã lưu: " name)
}

; Hook bàn phím. lParam -> KBDLLHOOKSTRUCT { vkCode, scanCode, flags, time, extra }
KeyProc(nCode, wParam, lParam) {
    global Rec, SKIP_VK
    if (nCode & 0xFFFFFFFF) = 0 && Rec.on {
        vk := NumGet(lParam, 0, "uint")
        sc := NumGet(lParam, 4, "uint")
        fl := NumGet(lParam, 8, "uint")
        ; 0x10 = LLKHF_INJECTED: bỏ qua phím do phần mềm gửi (kể cả do chính ta phát)
        if !(fl & 0x10) && !SKIP_VK.Has(vk) {
            up := (wParam = 0x101 || wParam = 0x105)
            Rec.events.Push([Now() - Rec.t0, up ? "KU" : "KD", vk, sc, fl & 1])
        }
    }
    return DllCall("CallNextHookEx", "ptr", 0, "int", nCode, "uptr", wParam, "ptr", lParam, "ptr")
}

; Hook chuột. lParam -> MSLLHOOKSTRUCT { pt.x, pt.y, mouseData, flags, time, extra }
; Nút: 1 trái, 2 phải, 3 giữa, 4 X1, 5 X2
MouseProc(nCode, wParam, lParam) {
    global Rec
    if (nCode & 0xFFFFFFFF) = 0 && Rec.on && !(NumGet(lParam, 12, "uint") & 1) {   ; 1 = LLMHF_INJECTED
        x  := NumGet(lParam, 0, "int")
        y  := NumGet(lParam, 4, "int")
        hi := NumGet(lParam, 8, "uint") >> 16
        t  := Now() - Rec.t0
        switch wParam {
            case 0x200: Rec.events.Push([t, "M", x, y, 0])
            case 0x201: Rec.events.Push([t, "D", x, y, 1])
            case 0x202: Rec.events.Push([t, "U", x, y, 1])
            case 0x204: Rec.events.Push([t, "D", x, y, 2])
            case 0x205: Rec.events.Push([t, "U", x, y, 2])
            case 0x207: Rec.events.Push([t, "D", x, y, 3])
            case 0x208: Rec.events.Push([t, "U", x, y, 3])
            case 0x20B: Rec.events.Push([t, "D", x, y, 3 + hi])
            case 0x20C: Rec.events.Push([t, "U", x, y, 3 + hi])
            case 0x20A: Rec.events.Push([t, "W", x, y, hi >= 0x8000 ? hi - 0x10000 : hi])
            case 0x20E: Rec.events.Push([t, "H", x, y, hi >= 0x8000 ? hi - 0x10000 : hi])
        }
    }
    return DllCall("CallNextHookEx", "ptr", 0, "int", nCode, "uptr", wParam, "ptr", lParam, "ptr")
}

; ----------------------------------------------------------------------------
;  Xoay camera: Raw Input
;  Game 3D (Roblox, game bắn súng...) khoá/ẩn con trỏ và đọc thẳng độ dịch chuyển của
;  chuột. Nên ngoài vị trí con trỏ, ta ghi thêm độ dịch chuyển thô: sự kiện "L dx dy".
; ----------------------------------------------------------------------------
RawMouse(on) {
    ; RAWINPUTDEVICE { usUsagePage, usUsage, dwFlags, hwndTarget }: 1/2 = chuột
    rid := Buffer(8 + A_PtrSize, 0)
    NumPut("ushort", 1, rid, 0)
    NumPut("ushort", 2, rid, 2)
    NumPut("uint", on ? 0x100 : 0x1, rid, 4)                 ; RIDEV_INPUTSINK (nhận cả khi không có focus) / RIDEV_REMOVE
    NumPut("ptr", on ? A_ScriptHwnd : 0, rid, 8)
    DllCall("RegisterRawInputDevices", "ptr", rid, "uint", 1, "uint", rid.Size)
}

OnRawInput(wParam, lParam, msg, hwnd) {
    global Rec
    Critical                                 ; không để bị ngắt, tránh rơi mất dữ liệu chuột
    if !Rec.on
        return
    static HDR := A_PtrSize = 8 ? 24 : 16    ; kích thước RAWINPUTHEADER
    static buf := Buffer(64, 0)
    size := buf.Size
    r := DllCall("GetRawInputData", "ptr", lParam, "uint", 0x10000003, "ptr", buf, "uint*", &size, "uint", HDR, "uint")
    if r = 0 || r = 0xFFFFFFFF
        return
    if NumGet(buf, 0, "uint") != 0           ; RIM_TYPEMOUSE
        return
    if NumGet(buf, 8, "ptr") = 0             ; hDevice = 0: chuột giả lập (kể cả do chính ta phát) -> bỏ qua
        return
    if NumGet(buf, HDR, "ushort") & 1        ; MOUSE_MOVE_ABSOLUTE (bút cảm ứng, remote desktop) -> bỏ qua
        return
    dx := NumGet(buf, HDR + 12, "int")
    dy := NumGet(buf, HDR + 16, "int")
    if dx || dy
        Rec.events.Push([Now() - Rec.t0, "L", dx, dy, 0])
}

; Con trỏ có đang hiện không (game khoá camera thường ẩn con trỏ).
; Kiểm tra lúc PHÁT chứ không phải lúc ghi, để luôn theo đúng trạng thái game ở thời điểm đó.
CursorVisible() {
    static ci := Buffer(A_PtrSize = 8 ? 24 : 20, 0)
    NumPut("uint", ci.Size, ci, 0)
    if !DllCall("GetCursorInfo", "ptr", ci)
        return true
    return NumGet(ci, 4, "uint") & 1         ; CURSOR_SHOWING
}

; ============================================================================
;  LƯU / ĐỌC FILE
;  Định dạng: mỗi dòng "thời_gian_ms LOẠI a b c"
;    M x y 0        di chuột          D x y nút      nhấn nút chuột
;    U x y nút      nhả nút chuột     W x y delta    lăn chuột dọc
;    H x y delta    lăn chuột ngang   KD vk sc ext   nhấn phím
;    KU vk sc ext   nhả phím          L dx dy 0      di chuột tương đối (xoay camera)
;  Dòng bắt đầu bằng ";" là thông tin / ghi chú.
; ============================================================================
SaveMacro(name, events, screen) {
    global MACRO_DIR
    path := MACRO_DIR "\" name ".macro"
    n := 2
    while FileExist(path)
        path := MACRO_DIR "\" name " (" n++ ").macro"

    dur := events[events.Length][1]
    lines := [
        "; AHK Macro v1",
        "; screen=" screen[1] "," screen[2] "," screen[3] "," screen[4],
        "; recorded=" FormatTime(, "yyyy-MM-dd HH:mm"),
        "; events=" events.Length,
        "; duration=" Format("{:.3f}", dur / 1000)
    ]
    for e in events
        lines.Push(Format("{:.3f}", e[1]) " " e[2] " " e[3] " " e[4] " " e[5])

    out := ""
    for l in lines
        out .= l "`n"
    FileAppend(out, path, "UTF-8-RAW")
    return path
}

LoadMacro(path) {
    m := {events: [], screen: 0}
    Loop Read path {
        line := Trim(A_LoopReadLine)
        if line = ""
            continue
        if SubStr(line, 1, 1) = ";" {
            if RegExMatch(line, "screen=(-?\d+),(-?\d+),(\d+),(\d+)", &s)
                m.screen := [Integer(s[1]), Integer(s[2]), Integer(s[3]), Integer(s[4])]
            continue
        }
        p := StrSplit(line, " ")
        if p.Length >= 5
            m.events.Push([Float(p[1]), p[2], Integer(p[3]), Integer(p[4]), Integer(p[5])])
    }
    return m
}

ReadHeader(path) {
    h := {duration: 0, events: 0, recorded: ""}
    Loop Read path {
        line := A_LoopReadLine
        if SubStr(line, 1, 1) != ";"
            break
        if RegExMatch(line, "duration=([\d.]+)", &r)
            h.duration := Float(r[1])
        else if RegExMatch(line, "events=(\d+)", &r)
            h.events := Integer(r[1])
        else if RegExMatch(line, "recorded=(.+)", &r)
            h.recorded := Trim(r[1])
    }
    return h
}

; ============================================================================
;  PHÁT
; ============================================================================
TogglePlay(*) {
    global Play, Rec, RepeatEdit, GapEdit
    if Play.on {
        Play.stop := true
        return
    }
    if Rec.on
        return
    path := SelectedMacro()
    if path = "" {
        SetStatus("Chưa có macro nào để phát.")
        return
    }

    ; Nghỉ giữa các lần: để trống hoặc 0 -> chỉ chạy 1 lần; còn lại phải từ 1 đến 100 giây
    gapText := Trim(GapEdit.Value)
    gap := gapText = "" ? 0 : Integer(gapText)
    if gap > 100 {
        MsgBox("Thời gian nghỉ giữa các lần phải từ 1 đến 100 giây.`n(Để trống hoặc 0 nếu chỉ muốn chạy 1 lần.)", "Thời gian nghỉ không hợp lệ", "Icon!")
        return
    }
    ; Lặp = 0 -> vô hạn (times = 0), chỉ dừng khi bấm phím dừng
    rep := RepeatEdit.Value = "" ? 1 : Integer(RepeatEdit.Value)
    times := gap = 0 ? 1 : rep
    PlayMacro(path, times, gap)
}

PlayMacro(path, times, gap := 0) {
    global Play, MainGui, HK_PLAY
    m := LoadMacro(path)
    if !m.events.Length {
        SetStatus("File macro rỗng hoặc sai định dạng.")
        return
    }

    old := PMDpi()
    cur := VirtualScreen()
    src := m.screen ? m.screen : cur
    sx := 1, sy := 1
    if src[3] != cur[3] || src[4] != cur[4] {
        r := MsgBox("Macro được ghi trên màn hình " src[3] "x" src[4]
            . ", máy này là " cur[3] "x" cur[4] ".`n`nCo giãn toạ độ chuột theo tỉ lệ màn hình?",
            "Khác độ phân giải", "YesNoCancel Icon?")
        if r = "Cancel" {
            RestoreDpi(old)
            return
        }
        if r = "Yes"
            sx := cur[3] / src[3], sy := cur[4] / src[4]
    }
    mapXY := (x, y) => [Round(cur[1] + (x - src[1]) * sx), Round(cur[2] + (y - src[2]) * sy)]

    if WinActive("ahk_id " MainGui.Hwnd) {
        MainGui.Minimize()     ; trả focus về cửa sổ trước đó
        Sleep(300)
    }

    Play.on := true
    Play.stop := false
    held := Map()               ; phím / nút đang giữ, để nhả ra nếu bị dừng giữa chừng
    SetStatus("Đang phát…")

    total := times = 0 ? "∞" : times              ; 0 = lặp vô hạn
    Loop {
        if times && A_Index > times
            break
        if A_Index > 1 && gap > 0 {
            NapBetween(gap, A_Index, total)      ; nghỉ giữa hai lần chạy
            if Play.stop
                break
        }
        ToolTip("▶ Đang phát" (times != 1 ? " lần " A_Index "/" total : "") "  (" HK_PLAY " để dừng)", 10, 10)
        t0 := Now()
        for e in m.events {
            WaitUntil(t0 + e[1])
            if Play.stop
                break
            Fire(e, held, mapXY)
        }
        if Play.stop
            break
    }

    ReleaseAll(held)
    RestoreDpi(old)
    ToolTip()
    SetStatus(Play.stop ? "Đã dừng giữa chừng." : "Phát xong.")
    Play.on := false
}

; Nghỉ giữa các lần chạy, hiện đồng hồ đếm ngược; bấm phím dừng vẫn có tác dụng ngay
NapBetween(gap, nextRun, times) {
    global Play, HK_PLAY
    target := Now() + gap * 1000
    Loop {
        rem := target - Now()
        if rem <= 0 || Play.stop
            return
        ToolTip("⏸ Nghỉ " Ceil(rem / 1000) " giây, sau đó chạy lần " nextRun "/" times "  (" HK_PLAY " để dừng)", 10, 10)
        Sleep(Floor(Min(rem, 100)))
    }
}

; Chờ tới đúng mốc: ngủ từng đoạn ngắn (vẫn nhận được phím dừng),
; vài ms cuối thì quay vòng chờ để chính xác dưới 1 ms.
WaitUntil(target) {
    global Play
    Loop {
        rem := target - Now()
        if rem <= 0 || Play.stop
            return
        if rem > 4
            Sleep(Floor(Min(rem - 3, 30)))
    }
}

Fire(e, held, mapXY) {
    static DOWN := [0x2, 0x8, 0x20, 0x80, 0x80]
    static UP   := [0x4, 0x10, 0x40, 0x100, 0x100]
    switch e[2] {
        case "M":
            if CursorVisible() {                  ; game đang khoá/ẩn con trỏ thì vị trí vô nghĩa, để yên
                p := mapXY(e[3], e[4])
                DllCall("SetCursorPos", "int", p[1], "int", p[2])
            }
        case "L":
            SendMouseMove(e[3], e[4])             ; xoay camera: di chuột tương đối, game đọc được
        case "D", "U":
            b := e[5]
            if b < 1 || b > 5
                return
            if CursorVisible() {                  ; con trỏ đang bị game khoá thì không kéo về toạ độ
                p := mapXY(e[3], e[4])
                DllCall("SetCursorPos", "int", p[1], "int", p[2])
            }
            data := b >= 4 ? b - 3 : 0
            if e[2] = "D" {
                SendMouse(DOWN[b], data)
                held["B" b] := [UP[b], data]
            } else {
                SendMouse(UP[b], data)
                if held.Has("B" b)
                    held.Delete("B" b)
            }
        case "W", "H":
            if CursorVisible() {
                p := mapXY(e[3], e[4])
                DllCall("SetCursorPos", "int", p[1], "int", p[2])
            }
            SendMouse(e[2] = "W" ? 0x800 : 0x1000, e[5])
        case "KD":
            SendKey(e[3], e[4], e[5], false)
            held["K" e[3]] := [e[3], e[4], e[5]]
        case "KU":
            SendKey(e[3], e[4], e[5], true)
            if held.Has("K" e[3])
                held.Delete("K" e[3])
    }
}

ReleaseAll(held) {
    for k, v in held {
        if SubStr(k, 1, 1) = "K"
            SendKey(v[1], v[2], v[3], true)
        else
            SendMouse(v[1], v[2])
    }
    held.Clear()
}

; INPUT { type; union { MOUSEINPUT | KEYBDINPUT } } – 40 byte (64-bit) / 28 byte (32-bit)
SendMouse(flags, data := 0) {
    static sz := A_PtrSize = 8 ? 40 : 28, off := A_PtrSize
    buf := Buffer(sz, 0)
    NumPut("uint", 0, buf, 0)                 ; INPUT_MOUSE
    NumPut("int", data, buf, off + 8)         ; mouseData
    NumPut("uint", flags, buf, off + 12)      ; dwFlags
    DllCall("SendInput", "uint", 1, "ptr", buf, "int", sz)
}

; Di chuột tương đối (MOUSEEVENTF_MOVE): tạo ra dữ liệu chuột thô mà game dùng để xoay camera
SendMouseMove(dx, dy) {
    static sz := A_PtrSize = 8 ? 40 : 28, off := A_PtrSize
    buf := Buffer(sz, 0)
    NumPut("uint", 0, buf, 0)                 ; INPUT_MOUSE
    NumPut("int", dx, buf, off)               ; dx
    NumPut("int", dy, buf, off + 4)           ; dy
    NumPut("uint", 0x1, buf, off + 12)        ; MOUSEEVENTF_MOVE
    DllCall("SendInput", "uint", 1, "ptr", buf, "int", sz)
}

SendKey(vk, sc, ext, up) {
    static sz := A_PtrSize = 8 ? 40 : 28, off := A_PtrSize
    buf := Buffer(sz, 0)
    flags := (up ? 0x2 : 0) | (ext ? 0x1 : 0)
    if sc
        flags |= 0x8                          ; KEYEVENTF_SCANCODE: gửi đúng phím vật lý (hợp với game)
    NumPut("uint", 1, buf, 0)                 ; INPUT_KEYBOARD
    NumPut("ushort", vk, buf, off)
    NumPut("ushort", sc, buf, off + 2)
    NumPut("uint", flags, buf, off + 4)
    DllCall("SendInput", "uint", 1, "ptr", buf, "int", sz)
}

; ============================================================================
;  GIAO DIỆN
; ============================================================================
BuildGui() {
    global MainGui, LV, RepeatEdit, GapEdit, SB, HK_REC, HK_PLAY, MACRO_DIR
    MainGui := Gui(, "Macro Recorder")
    MainGui.SetFont("s10", "Segoe UI")
    MainGui.Add("Text", "w620", HK_REC ": bắt đầu / dừng ghi        " HK_PLAY ": phát / dừng macro đang chọn")

    LV := MainGui.Add("ListView", "w620 r10 -Multi", ["Tên", "Thời lượng", "Thao tác", "Ngày ghi"])
    LV.OnEvent("DoubleClick", (*) => TogglePlay())

    MainGui.Add("Button", "w80 Section", "● Ghi").OnEvent("Click", BtnRecord)
    MainGui.Add("Button", "ys w80", "▶ Phát").OnEvent("Click", (*) => TogglePlay())
    MainGui.Add("Text", "ys+5", "Lặp:")
    RepeatEdit := MainGui.Add("Edit", "ys w55 Number", "1")
    MainGui.Add("UpDown", "Range0-9999", 1)
    MainGui.Add("Text", "ys+5", "Nghỉ (giây):")
    GapEdit := MainGui.Add("Edit", "ys w50 Number")
    MainGui.Add("Button", "ys w75", "Đổi tên").OnEvent("Click", BtnRename)
    MainGui.Add("Button", "ys w60", "Xoá").OnEvent("Click", BtnDelete)
    MainGui.Add("Text", "xm cGray", "Nghỉ để trống hoặc 0 = chỉ chạy 1 lần.  Muốn lặp thì nhập nghỉ từ 1 đến 100 giây.  Lặp = 0: vô hạn.")
    MainGui.Add("Button", "xm w180", "📂 Mở thư mục macro").OnEvent("Click", (*) => Run(MACRO_DIR))
    MainGui.Add("Button", "x+10 w100", "↻ Làm mới").OnEvent("Click", (*) => RefreshList())

    SB := MainGui.Add("StatusBar")
    MainGui.OnEvent("Close", (*) => ExitApp())
    MainGui.Show()
    SetStatus("Sẵn sàng. Thả file .macro người khác gửi vào thư mục macro để dùng.")
}

RefreshList(selectPath := "") {
    global LV, MACRO_DIR
    LV.Delete()
    Loop Files MACRO_DIR "\*.macro" {
        h := ReadHeader(A_LoopFileFullPath)
        row := LV.Add(, RegExReplace(A_LoopFileName, "i)\.macro$"), Format("{:.1f} giây", h.duration), h.events, h.recorded)
        if A_LoopFileFullPath = selectPath
            LV.Modify(row, "Select Focus Vis")
    }
    LV.ModifyCol(1, 210)
    LV.ModifyCol(2, "AutoHdr")
    LV.ModifyCol(3, "AutoHdr")
    LV.ModifyCol(4, "AutoHdr")
}

SelectedMacro() {
    global LV, MACRO_DIR
    row := LV.GetNext()
    if !row && LV.GetCount()
        row := 1
    return row ? MACRO_DIR "\" LV.GetText(row, 1) ".macro" : ""
}

BtnRecord(*) {
    global Rec, MainGui
    if Rec.on {
        StopRecord(true)
        return
    }
    MainGui.Minimize()    ; nhường màn hình cho cửa sổ cần thao tác
    Sleep(300)
    StartRecord()
}

BtnRename(*) {
    global MACRO_DIR
    path := SelectedMacro()
    if path = ""
        return
    SplitPath(path, , , , &old)
    ib := InputBox("Tên mới:", "Đổi tên macro", "w320 h110", old)
    if ib.Result != "OK" || CleanName(ib.Value) = ""
        return
    newPath := MACRO_DIR "\" CleanName(ib.Value) ".macro"
    if FileExist(newPath) {
        MsgBox("Đã có macro trùng tên.", "Đổi tên", "Icon!")
        return
    }
    FileMove(path, newPath)
    RefreshList(newPath)
}

BtnDelete(*) {
    path := SelectedMacro()
    if path = ""
        return
    SplitPath(path, , , , &name)
    if MsgBox('Chuyển macro "' name '" vào Thùng rác?', "Xoá macro", "YesNo Icon?") = "Yes" {
        FileRecycle(path)
        RefreshList()
    }
}

Cleanup(*) {
    global Play
    Play.stop := true
    StopRecord(false)
    DllCall("winmm\timeEndPeriod", "uint", 1)
}
