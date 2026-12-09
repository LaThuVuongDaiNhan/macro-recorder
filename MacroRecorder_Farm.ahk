; ============================================================================
;  Macro Recorder + Farm – ghi / phát thao tác bàn phím + chuột, và farm tự động
;  AutoHotkey v2
;
;  F9  : bắt đầu / dừng ghi
;  F10 : phát / dừng phát macro đang chọn
;  F6  : bắt đầu / dừng FARM (dùng bản ghi chọn ở tab Farm)
;  F7  : tạm dừng / tiếp tục farm
;
;  Ghi / phát (giữ nguyên như bản cũ):
;   - Ghi: hook cấp thấp (WH_KEYBOARD_LL, WH_MOUSE_LL) + Raw Input cho xoay camera,
;     đóng dấu thời gian bằng QueryPerformanceCounter.
;   - Phát: chờ đúng mốc thời gian, gửi bằng SendInput / SetCursorPos.
;
;  Farm (mới):
;   - Mỗi trận: (chờ ảnh 'start') → căn camera → phát bản ghi → thấy nút Retry
;     thì ghi thắng/thua, đếm loot, gửi Discord, bấm Retry → lặp lại.
;   - Nhận diện màn hình bằng ImageSearch với ảnh mẫu tự chụp (tab Ảnh mẫu).
;   - Failsafe: trận lâu quá thì nhìn xuống đất và click tới khi thấy Retry.
;   - Kết nối lại: thấy ảnh mất kết nối / kẹt quá lâu → đóng Roblox, vào lại,
;     chạy các bước bạn tự viết (click, chờ ảnh, phím, mã VIP...).
;   - Discord: webhook gửi kết quả + ảnh; bot nhận lệnh !start !stop ...
; ============================================================================
#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent

; ---------------- Cấu hình ----------------
HK_REC    := "F9"
HK_PLAY   := "F10"
HK_FARM   := "F6"
HK_PAUSE  := "F7"
MACRO_DIR := A_ScriptDir "\macros"
IMG_DIR   := A_ScriptDir "\images"
LOOT_DIR  := IMG_DIR "\loot"
INI       := A_ScriptDir "\settings.ini"
STATS_INI := A_ScriptDir "\stats.ini"
STEPS_FILE := A_ScriptDir "\reconnect_steps.txt"

; Ảnh mẫu có sẵn chức năng: [tên file (không đuôi), dùng để làm gì]
BUILTIN_IMGS := [
    ["start",      "→ phát bản ghi"],
    ["retry",      "→ bấm nút Retry"],
    ["skip",       "→ bấm phím skip"],
    ["win",        "→ ghi thắng + đếm loot"],
    ["lose",       "→ ghi thua + đếm loot"],
    ["disconnect", "→ kết nối lại"]
]

; Giá trị mặc định của mọi tuỳ chọn (lưu trong settings.ini)
DEFAULTS := Map(
    "Farm", Map("macro", "", "sequence", "start, retry", "optWait", 15,
                "startDelay", 0, "shiftFix", 0, "lockKey", "LControl", "lookUp", 0,
                "lookPx", -300, "lookTime", "0.6", "checkEvery", "0.5", "lootDelay", 2, "gameProc", "",
                "skipKey", "e", "skipSpam", 1),
    "Play", Map("forcePos", 0),
    "Failsafe", Map("on", 1, "after", 90, "lookDown", 1, "lookDownPx", 400, "clickX", "",
                "clickY", "", "clickEvery", "0.5", "rescueMax", 60),
    "Reconnect", Map("on", 0, "placeId", "", "launch", "roblox://placeId={id}", "vip", "",
                "loadWait", 25, "tries", 3),
    "Discord", Map("webhook", "", "sendEach", 1, "shot", 1, "reportEvery", 60, "botOn", 0,
                "botToken", "", "channelId", "")
)

DEFAULT_STEPS := "
(
# Các bước chạy sau khi Roblox mở lại và chờ tải xong.
# Mỗi dòng một lệnh, dòng bắt đầu bằng # là ghi chú. Ví dụ (sửa theo sảnh chờ của bạn):
# waitimg lobby 60
# clickimg play_button 30
# wait 2
# click 960 540
# vip
)"

; ---------------- Khởi tạo ----------------
DirCreate(MACRO_DIR)
DirCreate(LOOT_DIR)
EnsureUnicodeIni(INI)
EnsureUnicodeIni(STATS_INI)
CoordMode("ToolTip", "Screen")
CoordMode("Pixel", "Screen")
CoordMode("Mouse", "Screen")
DllCall("winmm\timeBeginPeriod", "uint", 1)   ; để Sleep chính xác tới ~1 ms
OnExit(Cleanup)

QPF := 0
DllCall("QueryPerformanceFrequency", "int64*", &QPF)

SETTINGS := Map()
LoadSettings()

Rec  := {on: false, events: [], t0: 0, screen: 0, kHook: 0, mHook: 0, kCb: 0, mCb: 0, baseName: ""}
Play := {on: false, stop: false, punch: false, cutT: -1}
Farm := {on: false, stop: false, paused: false, counted: true, forceReconnect: false,
         lastReport: 0, step: "", missionT0: 0}
Sess := NewSess()
HTTP_PENDING := []
IMG_ROWS := []
; không ghi các phím điều khiển
SKIP_VK := Map(GetKeyVK(HK_REC), 1, GetKeyVK(HK_PLAY), 1, GetKeyVK(HK_FARM), 1, GetKeyVK(HK_PAUSE), 1)

BuildGui()
RefreshList()
RefreshImages()
UpdateStatsView()
Hotkey(HK_REC, ToggleRecord)
Hotkey(HK_PLAY, TogglePlay, "T2")    ; T2: bấm lần nữa khi đang phát thì dừng được
Hotkey(HK_FARM, ToggleFarm, "T2")
Hotkey(HK_PAUSE, TogglePause, "T2")
OnMessage(0x00FF, OnRawInput)        ; WM_INPUT: độ dịch chuyển thô của chuột (xoay camera)
SetTimer(BotPoll, 3000)
SetTimer(HttpCleanup, 2000)
SetTimer(() => (Farm.on ? UpdateStatsView() : 0), 30000)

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
; per-monitor để SetCursorPos / GetCursorPos / ImageSearch dùng cùng hệ toạ độ đó.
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

JoinArr(arr, sep) {
    s := ""
    for v in arr
        s .= (A_Index > 1 ? sep : "") v
    return s
}

SleepUntil(t) {
    while (r := t - Now()) > 0
        Sleep(r > 4 ? Floor(Min(r - 3, 30)) : 0)
}

; ---------------- Cài đặt ----------------
EnsureUnicodeIni(path) {
    ; File ini dạng UTF-16 để lưu được tên tiếng Việt
    if !FileExist(path)
        FileOpen(path, "w", "UTF-16").Close()
}

LoadSettings() {
    global SETTINGS, DEFAULTS, INI
    for sec, m in DEFAULTS {
        SETTINGS[sec] := Map()
        for k, v in m
            SETTINGS[sec][k] := IniRead(INI, sec, k, v)
    }
    SETTINGS["Images"] := Map()
    try {
        txt := IniRead(INI, "Images")
        for line in StrSplit(txt, "`n", "`r")
            if p := InStr(line, "=")
                SETTINGS["Images"][SubStr(line, 1, p - 1)] := SubStr(line, p + 1)
    }
}

Cfg(sec, key) {
    global SETTINGS
    return SETTINGS[sec].Has(key) ? SETTINGS[sec][key] : ""
}

; Số; nếu ô nhập sai thì dùng giá trị mặc định
CfgN(sec, key) {
    global DEFAULTS
    v := Trim(Cfg(sec, key))
    if IsNumber(v)
        return Number(v)
    d := DEFAULTS.Has(sec) && DEFAULTS[sec].Has(key) ? DEFAULTS[sec][key] : 0
    return IsNumber(d) ? Number(d) : 0
}

SaveField(sec, key, v) {
    global SETTINGS, INI
    SETTINGS[sec][key] := v
    IniWrite(v, INI, sec, key)
}

; Sai lệch màu của một ảnh (0 = giống hệt, mặc định 50)
Tol(key) {
    global SETTINGS
    v := SETTINGS["Images"].Has(key) ? SETTINGS["Images"][key] : ""
    return IsInteger(v) ? Integer(v) : 50
}

; ============================================================================
;  GHI
; ============================================================================
ToggleRecord(*) {
    global Rec, Play
    if Rec.on
        StopRecord(true)
    else if Play.on {
        ; Đang phát (F10) mà bấm F9: GHI NỐI – dừng phát ngay tại đây và ghi tiếp từ chỗ này
        Play.punch := true
        Play.stop := true
    } else
        StartRecord()
}

; prefix / offset / screen / base: dùng cho GHI NỐI – giữ phần đầu của bản ghi cũ,
; thời gian phần ghi mới tính tiếp từ offset (ms).
StartRecord(prefix := 0, offset := 0, screen := 0, base := "") {
    global Rec, Play, Farm, HK_REC
    if Rec.on || Play.on || Farm.on
        return

    if prefix {
        Rec.events := prefix
        Rec.screen := screen ? screen : VirtualScreen()
        Rec.baseName := base
    } else {
        old := PMDpi()
        pt := Buffer(8, 0)
        DllCall("GetCursorPos", "ptr", pt)
        Rec.screen := VirtualScreen()
        RestoreDpi(old)
        ; Sự kiện đầu tiên: vị trí chuột lúc bắt đầu (để lần click đầu không bị lệch)
        Rec.events := [[0.0, "M", NumGet(pt, 0, "int"), NumGet(pt, 4, "int"), 0]]
        Rec.baseName := ""
    }

    hMod := DllCall("GetModuleHandleW", "ptr", 0, "ptr")
    Rec.kCb := CallbackCreate(KeyProc, "F", 3)
    Rec.mCb := CallbackCreate(MouseProc, "F", 3)
    Rec.t0 := Now() - offset
    Rec.on := true
    RawMouse(true)
    Rec.kHook := DllCall("SetWindowsHookExW", "int", 13, "ptr", Rec.kCb, "ptr", hMod, "uint", 0, "ptr")
    Rec.mHook := DllCall("SetWindowsHookExW", "int", 14, "ptr", Rec.mCb, "ptr", hMod, "uint", 0, "ptr")

    if prefix {
        ToolTip("● Đang GHI NỐI từ giây " Format("{:.1f}", offset / 1000) " – bạn điều khiển tiếp  (" HK_REC " để dừng)", 10, 10)
        SetStatus("Đang ghi nối…")
    } else {
        ToolTip("● Đang ghi…  (" HK_REC " để dừng)", 10, 10)
        SetStatus("Đang ghi…")
    }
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
    defName := Rec.baseName != "" ? Rec.baseName " (noi)" : "macro " FormatTime(, "yyyy-MM-dd HH.mm.ss")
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
    NumPut("uint", on ? 0x100 : 0x1, rid, 4)                 ; RIDEV_INPUTSINK / RIDEV_REMOVE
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
CursorVisible() {
    static ci := Buffer(A_PtrSize = 8 ? 24 : 20, 0)
    NumPut("uint", ci.Size, ci, 0)
    if !DllCall("GetCursorInfo", "ptr", ci)
        return true
    return NumGet(ci, 4, "uint") & 1         ; CURSOR_SHOWING
}

; ============================================================================
;  LƯU / ĐỌC FILE MACRO
;  Định dạng: mỗi dòng "thời_gian_ms LOẠI a b c"
;    M x y 0        di chuột          D x y nút      nhấn nút chuột
;    U x y nút      nhả nút chuột     W x y delta    lăn chuột dọc
;    H x y delta    lăn chuột ngang   KD vk sc ext   nhấn phím
;    KU vk sc ext   nhả phím          L dx dy 0      di chuột tương đối (xoay camera)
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
;  PHÁT (chế độ thường, F10)
; ============================================================================
TogglePlay(*) {
    global Play, Rec, Farm, RepeatEdit, GapEdit
    if Play.on {
        Play.stop := true
        return
    }
    if Rec.on || Farm.on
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
    Play.punch := false
    Play.cutT := -1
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
            if Play.stop {
                Play.cutT := Now() - t0          ; mốc dừng trong bản ghi (dùng cho ghi nối)
                break
            }
            Fire(e, held, mapXY)
        }
        if Play.stop
            break
    }

    ; Ghi nối: phần đầu = mọi thao tác đã phát tới mốc dừng, cộng lệnh nhả các phím đang giữ
    ; (vì lúc dừng macro đã nhả chúng ra) – để bản ghép phát lại đúng như những gì đã xảy ra.
    prefix := 0
    if Play.punch && Play.cutT >= 0 {
        prefix := []
        for e in m.events {
            if e[1] > Play.cutT
                break
            prefix.Push(e)
        }
        pt := Buffer(8, 0)
        DllCall("GetCursorPos", "ptr", pt)
        for k, v in held {
            if SubStr(k, 1, 1) = "K"
                prefix.Push([Play.cutT, "KU", v[1], v[2], v[3]])
            else
                prefix.Push([Play.cutT, "U", NumGet(pt, 0, "int"), NumGet(pt, 4, "int"), Integer(SubStr(k, 2))])
        }
    }

    ReleaseAll(held)
    RestoreDpi(old)
    ToolTip()
    SetStatus(Play.stop ? "Đã dừng giữa chừng." : "Phát xong.")
    Play.on := false

    if prefix {
        Play.punch := false
        SplitPath(path, , , , &base)
        StartRecord(prefix, Play.cutT, m.screen, base)
    }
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

; Chờ tới đúng mốc: ngủ từng đoạn ngắn, vài ms cuối thì quay vòng chờ để chính xác dưới 1 ms.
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
            if PosOn() {                          ; game đang khoá/ẩn con trỏ thì vị trí vô nghĩa, để yên
                p := mapXY(e[3], e[4])
                DllCall("SetCursorPos", "int", p[1], "int", p[2])
            }
        case "L":
            SendMouseMove(e[3], e[4])             ; xoay camera: di chuột tương đối, game đọc được
        case "D", "U":
            b := e[5]
            if b < 1 || b > 5
                return
            if PosOn() {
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
            if PosOn() {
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

; Có đặt lại vị trí con trỏ theo toạ độ đã ghi không: khi con trỏ đang hiện,
; hoặc luôn luôn nếu bật "Luôn theo toạ độ chuột" ở tab Macro.
PosOn() => CursorVisible() || CfgN("Play", "forcePos")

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

; Bấm nhả một phím theo tên AHK ("LControl", "e", "Enter"...)
TapKeyName(name) {
    vk := GetKeyVK(name)
    if !vk
        return
    sc := GetKeySC(name)
    ext := sc > 0xFF ? 1 : 0
    sc &= 0xFF
    SendKey(vk, sc, ext, false)
    Sleep(50)
    SendKey(vk, sc, ext, true)
}

; Click thật vào một điểm. Rung chuột 1 px để Roblox nhận là đang rê lên nút.
ClickAt(x, y) {
    DllCall("SetCursorPos", "int", x, "int", y)
    Sleep(30)
    SendMouseMove(1, 0)
    Sleep(10)
    SendMouseMove(-1, 0)
    Sleep(30)
    SendMouse(0x2)
    Sleep(50)
    SendMouse(0x4)
}

; Khoá camera → di chuột dọc px pixel (âm = lên) trong secs giây, từng bước 15 px → mở khoá
LookMove(px, secs) {
    if !px
        return
    lk := Cfg("Farm", "lockKey")
    TapKeyName(lk)
    Sleep(60)
    steps := Max(1, Ceil(Abs(px) / 15))
    per := px / steps
    acc := 0.0, sent := 0
    dt := Max(secs, 0.05) * 1000 / steps
    t0 := Now()
    Loop steps {
        acc += per
        d := Round(acc) - sent
        sent += d
        if d
            SendMouseMove(0, d)
        SleepUntil(t0 + A_Index * dt)
    }
    Sleep(60)
    TapKeyName(lk)
}

; ============================================================================
;  NHẬN DIỆN MÀN HÌNH (ImageSearch + ảnh mẫu)
; ============================================================================
ImgPath(name) {
    global IMG_DIR
    return IMG_DIR "\" RegExReplace(name, "i)\.png$") ".png"
}

; Tìm cửa sổ game. Thứ tự: tiến trình bạn đã chọn (nút "Lấy cửa sổ game")
; → RobloxPlayerBeta.exe → bất kỳ cửa sổ nào tên đúng "Roblox" (app Microsoft Store,
; cả bản mới "Roblox - Windows" lẫn bản cũ). Tab trình duyệt có chữ Roblox không bị nhận nhầm
; vì tên tab luôn dài hơn.
GameHwnd() {
    p := Trim(Cfg("Farm", "gameProc"))
    if p != "" && (h := WinExist("ahk_exe " p))
        return h
    if h := WinExist("ahk_exe RobloxPlayerBeta.exe")
        return h
    old := A_TitleMatchMode
    A_TitleMatchMode := "RegEx"
    h := WinExist("^Roblox$")
    A_TitleMatchMode := old
    return h
}

ActivateGame() {
    if h := GameHwnd()
        try WinActivate(h)
}

GameText() {
    p := Trim(Cfg("Farm", "gameProc"))
    return "Cửa sổ game: " (p != "" ? p : "tự tìm (RobloxPlayerBeta.exe hoặc cửa sổ tên 'Roblox')")
        . (GameHwnd() ? "   ✔ đang mở" : "   ✘ chưa thấy")
}

BtnPickGame(*) {
    global MainGui, GameTxt
    MainGui.Minimize()
    Loop 5 {
        ToolTip("Bấm vào cửa sổ Roblox trong " (6 - A_Index) " giây…", 10, 10)
        Sleep(1000)
    }
    ToolTip()
    p := ""
    try p := WinGetProcessName("A")
    MainGui.Restore()
    if p = "ApplicationFrameHost.exe" {
        SaveField("Farm", "gameProc", "")
        MsgBox("Đây là app Roblox kiểu Microsoft Store đời cũ. Không cần chọn tiến trình: script tự tìm cửa sổ tên 'Roblox'.", "Cửa sổ game")
    } else if p = "" || InStr(p, "AutoHotkey") || p = "explorer.exe" {
        MsgBox("Chưa bấm vào cửa sổ Roblox. Thử lại nhé.", "Cửa sổ game", "Icon!")
    } else {
        SaveField("Farm", "gameProc", p)
    }
    GameTxt.Value := GameText()
}

; Vùng trong cửa sổ Roblox (bỏ thanh tiêu đề); không thấy Roblox thì cả màn hình
GameRect() {
    if hwnd := GameHwnd() {
        try {
            WinGetClientPos(&x, &y, &w, &h, hwnd)
            if w > 50 && h > 50
                return [x, y, x + w - 1, y + h - 1]
        }
    }
    vs := VirtualScreen()
    return [vs[1], vs[2], vs[1] + vs[3] - 1, vs[2] + vs[4] - 1]
}

; Chỗ đã chụp ảnh, tính từ góc trên trái cửa sổ game. 0 = chưa biết.
ImgPos(key) {
    global SETTINGS
    v := SETTINGS["Images"].Has("pos_" key) ? SETTINGS["Images"]["pos_" key] : ""
    if RegExMatch(v, "^(-?\d+),(-?\d+)$", &mt)
        return [Integer(mt[1]), Integer(mt[2])]
    return 0
}

SetImgPos(key, x, y) {
    global SETTINGS, INI
    SETTINGS["Images"]["pos_" key] := x "," y
    IniWrite(x "," y, INI, "Images", "pos_" key)
}

; Vùng tìm: quanh chỗ đã chụp (cộng thêm SEARCH_MARGIN mỗi phía) thay vì cả màn hình.
; Nhanh hơn hàng chục lần, và không bị đơ trên màn hình tối.
SearchRect(file, key) {
    static SEARCH_MARGIN := 120
    r := GameRect()
    pos := key != "" ? ImgPos(key) : 0
    if !pos
        return r
    sz := ImgSize(file)
    x1 := Max(r[1], r[1] + pos[1] - SEARCH_MARGIN)
    y1 := Max(r[2], r[2] + pos[2] - SEARCH_MARGIN)
    x2 := Min(r[3], r[1] + pos[1] + sz[1] + SEARCH_MARGIN)
    y2 := Min(r[4], r[2] + pos[2] + sz[2] + SEARCH_MARGIN)
    if x2 - x1 < sz[1] || y2 - y1 < sz[2]
        return r
    return [x1, y1, x2, y2]
}

FindImg(file, tol, &fx, &fy, key := "") {
    if !FileExist(file)
        return false
    r := SearchRect(file, key)
    found := false
    try found := ImageSearch(&fx, &fy, r[1], r[2], r[3], r[4], "*" tol " " file)
    if found && key != "" && !ImgPos(key) {
        g := GameRect()                     ; ảnh cũ chưa có vị trí: nhớ lại cho lần sau
        SetImgPos(key, fx - g[1], fy - g[2])
    }
    return found
}

Find(name, &x := 0, &y := 0) => FindImg(ImgPath(name), Tol(ImgKey(name)), &x, &y, ImgKey(name))
ImgKey(name) => RegExReplace(name, "i)\.png$")

FindCenter(name, &cx, &cy) {
    if !Find(name, &x, &y)
        return false
    sz := ImgSize(ImgPath(name))
    cx := x + sz[1] // 2
    cy := y + sz[2] // 2
    return true
}

ClickImg(name) {
    if !FindCenter(name, &cx, &cy)
        return false
    ClickAt(cx, cy)
    return true
}

; Chờ ảnh xuất hiện tối đa secs giây. Trả về [x, y] tâm ảnh hoặc 0.
WaitImg(name, secs) {
    global Farm
    endT := A_TickCount + secs * 1000
    Loop {
        if FindCenter(name, &cx, &cy)
            return [cx, cy]
        if Farm.stop || A_TickCount > endT
            return 0
        Sleep(300)
    }
}

ScanLoot() {
    global LOOT_DIR
    found := []
    Loop Files LOOT_DIR "\*.png" {
        n := RegExReplace(A_LoopFileName, "i)\.png$")
        if FindImg(A_LoopFileFullPath, Tol("loot_" n), &x, &y, "loot_" n)
            found.Push(n)
    }
    return found
}

; ---------------- GDI+: kích thước ảnh, chụp màn hình ra PNG ----------------
GdipInit() {
    static tok := 0
    if !tok {
        DllCall("LoadLibrary", "str", "gdiplus", "ptr")
        si := Buffer(A_PtrSize = 8 ? 24 : 16, 0)
        NumPut("uint", 1, si, 0)
        DllCall("gdiplus\GdiplusStartup", "ptr*", &tok, "ptr", si, "ptr", 0)
    }
    return tok
}

ImgSize(file) {
    static cache := Map()
    key := file "|" FileGetTime(file)
    if cache.Has(key)
        return cache[key]
    GdipInit()
    p := 0, w := 0, h := 0
    DllCall("gdiplus\GdipCreateBitmapFromFile", "wstr", file, "ptr*", &p)
    if p {
        DllCall("gdiplus\GdipGetImageWidth", "ptr", p, "uint*", &w)
        DllCall("gdiplus\GdipGetImageHeight", "ptr", p, "uint*", &h)
        DllCall("gdiplus\GdipDisposeImage", "ptr", p)
    }
    return cache[key] := [w, h]
}

SaveScreenPNG(x, y, w, h, file) {
    GdipInit()
    hdcS := DllCall("GetDC", "ptr", 0, "ptr")
    hdcM := DllCall("CreateCompatibleDC", "ptr", hdcS, "ptr")
    hbm := DllCall("CreateCompatibleBitmap", "ptr", hdcS, "int", w, "int", h, "ptr")
    old := DllCall("SelectObject", "ptr", hdcM, "ptr", hbm, "ptr")
    DllCall("BitBlt", "ptr", hdcM, "int", 0, "int", 0, "int", w, "int", h, "ptr", hdcS, "int", x, "int", y, "uint", 0x00CC0020)
    DllCall("SelectObject", "ptr", hdcM, "ptr", old)
    DllCall("DeleteDC", "ptr", hdcM)
    DllCall("ReleaseDC", "ptr", 0, "ptr", hdcS)

    pBmp := 0
    DllCall("gdiplus\GdipCreateBitmapFromHBITMAP", "ptr", hbm, "ptr", 0, "ptr*", &pBmp)
    clsid := Buffer(16, 0)
    DllCall("ole32\CLSIDFromString", "wstr", "{557CF406-1A04-11D3-9A73-0000F81EF32E}", "ptr", clsid)   ; PNG
    r := pBmp ? DllCall("gdiplus\GdipSaveImageToFile", "ptr", pBmp, "wstr", file, "ptr", clsid, "ptr", 0) : -1
    if pBmp
        DllCall("gdiplus\GdipDisposeImage", "ptr", pBmp)
    DllCall("DeleteObject", "ptr", hbm)
    return r = 0
}

; Ảnh chụp cửa sổ game (để gửi Discord). Trả về đường dẫn file hoặc "".
TakeShot() {
    old := PMDpi()
    r := GameRect()
    file := A_Temp "\ahk_farm_shot.png"
    ok := SaveScreenPNG(r[1], r[2], r[3] - r[1] + 1, r[4] - r[2] + 1, file)
    RestoreDpi(old)
    return ok ? file : ""
}

; Phủ mờ màn hình để kéo chọn vùng (hoặc bấm chọn 1 điểm nếu pointOnly).
; Trả về [x, y, w, h] / [x, y], hoặc 0 nếu huỷ bằng Esc.
SelectRegion(prompt, pointOnly := false) {
    old := PMDpi()
    vs := VirtualScreen()
    ov := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale")
    ov.BackColor := "000000"
    ov.Show("NA x" vs[1] " y" vs[2] " w" vs[3] " h" vs[4])
    WinSetTransparent(70, "ahk_id " ov.Hwnd)
    ToolTip(prompt "`n(Esc để huỷ)", vs[1] + 20, vs[2] + 20)
    res := 0
    Loop {
        if GetKeyState("Escape", "P")
            break
        if GetKeyState("LButton", "P") {
            MouseGetPos(&x1, &y1)
            if pointOnly {
                res := [x1, y1]
                break
            }
            box := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale +Owner" ov.Hwnd)
            box.BackColor := "FF3030"
            x2 := x1, y2 := y1, shown := false
            while GetKeyState("LButton", "P") {
                MouseGetPos(&x2, &y2)
                box.Show("NA x" Min(x1, x2) " y" Min(y1, y2) " w" Max(Abs(x2 - x1), 1) " h" Max(Abs(y2 - y1), 1))
                if !shown {
                    WinSetTransparent(110, "ahk_id " box.Hwnd)
                    shown := true
                }
                Sleep(15)
            }
            box.Destroy()
            if Abs(x2 - x1) >= 4 && Abs(y2 - y1) >= 4
                res := [Min(x1, x2), Min(y1, y2), Abs(x2 - x1), Abs(y2 - y1)]
            break
        }
        Sleep(10)
    }
    KeyWait("LButton")
    ov.Destroy()
    ToolTip()
    Sleep(250)                  ; chờ lớp phủ biến mất hẳn rồi mới chụp
    RestoreDpi(old)
    return res
}

FlashBox(x, y, w, h) {
    g := Gui("+AlwaysOnTop -Caption +ToolWindow -DPIScale")
    g.BackColor := "00FF00"
    g.Show("NA x" x " y" y " w" Max(w, 4) " h" Max(h, 4))
    WinSetTransparent(120, "ahk_id " g.Hwnd)
    Sleep(900)
    g.Destroy()
}

; ============================================================================
;  FARM
; ============================================================================
NewSess() => {t0: Now(), start: A_Now, missions: 0, wins: 0, losses: 0, unknown: 0,
               stuck: 0, reconnects: 0, loot: Map()}

ToggleFarm(*) {
    global Farm
    if Farm.on {
        Farm.stop := true
        SetFarmStep("Đang dừng…")
        return
    }
    StartFarm()
}

TogglePause(*) {
    global Farm
    if !Farm.on
        return
    Farm.paused := !Farm.paused
    ShowFarmTip()
}

SetFarmStep(s) {
    global Farm
    Farm.step := s
    ShowFarmTip()
}

ShowFarmTip() {
    global Farm, Sess, HK_FARM, HK_PAUSE
    if !Farm.on {
        ToolTip()
        SetStatus(Farm.step)
        return
    }
    ToolTip((Farm.paused ? "⏸ TẠM DỪNG – " : "▶ Farm: ") Farm.step "  |  xong " Sess.missions " trận  ("
        . HK_FARM " dừng, " HK_PAUSE " tạm dừng)", 10, 10)
    SetStatus((Farm.paused ? "Tạm dừng – " : "Farm: ") Farm.step)
}

StartFarm(*) {
    global Farm, Sess, Rec, Play, MainGui, MACRO_DIR
    if Farm.on || Rec.on || Play.on
        return
    steps := ParseSeq(Cfg("Farm", "sequence"))
    if !steps.Length {
        FarmNotReady(2, "Chưa đặt thứ tự track.`n`nỞ tab Farm, ô 'Thứ tự track', ví dụ:  start, retry")
        return
    }
    missing := []
    needRec := false
    for st in steps {
        if !FileExist(ImgPath(st.name))
            missing.Push(st.name ".png")
        if st.name = "start"
            needRec := true
    }
    if missing.Length {
        FarmNotReady(4, "Thứ tự track cần các ảnh chưa có:`n`n" JoinArr(missing, ", ")
            . "`n`nChụp chúng ở tab Ảnh mẫu trước đã.")
        return
    }

    m := {events: [], screen: 0}
    name := ""
    if needRec {
        name := Cfg("Farm", "macro")
        path := MACRO_DIR "\" name ".macro"
        if name = "" || !FileExist(path) {
            ; chưa chọn ở tab Farm: dùng bản ghi đang chọn ở tab Macro
            sel := SelectedMacro()
            if sel = "" {
                FarmNotReady(1, "Chưa có bản ghi nào.`n`nVào tab Macro, bấm F9 để ghi một trận trước đã.")
                return
            }
            SplitPath(sel, , , , &name)
            path := sel
            SaveField("Farm", "macro", name)
            RefreshList()
        }
        m := LoadMacro(path)
        if !m.events.Length {
            FarmNotReady(1, "Bản ghi '" name "' rỗng hoặc sai định dạng.")
            return
        }
    }

    old := PMDpi()
    cur := VirtualScreen()
    src := m.screen ? m.screen : cur
    sx := src[3] ? cur[3] / src[3] : 1
    sy := src[4] ? cur[4] / src[4] : 1
    mapXY := (x, y) => [Round(cur[1] + (x - src[1]) * sx), Round(cur[2] + (y - src[2]) * sy)]

    Farm.on := true
    Farm.stop := false
    Farm.paused := false
    Farm.counted := true
    Farm.forceReconnect := false
    Farm.lastReport := Now()
    Farm.missionT0 := Now()
    Sess := NewSess()

    if WinActive("ahk_id " MainGui.Hwnd)
        MainGui.Minimize()
    ActivateGame()
    Sleep(300)
    SetFarmStep("Bắt đầu")
    Notify("▶ Bắt đầu farm. Thứ tự track: " SeqText(steps) (name != "" ? "  |  bản ghi: " name : ""))

    errMsg := ""
    try {
        Outer:
        Loop {
            for st in steps {
                r := DoStep(st, A_Index, steps.Length, m, mapXY)
                if r = "stop"
                    break Outer
                if r = "stuck" {
                    ; kẹt quá lâu / mất kết nối: kết nối lại rồi chạy lại thứ tự từ đầu
                    if !Reconnect("kẹt ở bước " st.name)
                        Notify("⚠️ Kết nối lại không được, chạy lại thứ tự track từ đầu.")
                    continue Outer
                }
            }
        }
    } catch as err {
        errMsg := err.Message " (dòng " err.Line ")"
        Notify("❌ Lỗi, dừng farm: " errMsg)
    }
    RestoreDpi(old)
    Farm.on := false
    Farm.paused := false
    Farm.step := errMsg != "" ? "Lỗi: " errMsg : "Đã dừng farm."
    ShowFarmTip()
    UpdateStatsView()
    Notify("⏹ Đã dừng farm. Phiên này: " Sess.missions " trận, " Sess.wins " thắng.")
}

FarmNotReady(tab, msg) {
    global MainGui, Tabs
    MainGui.Show()
    MainGui.Restore()
    Tabs.Value := tab
    MsgBox(msg, "Chưa chạy farm được", "Icon!")
}

; "start, retry"  →  [{name: "start", opt: false}, {name: "retry", opt: false}]
; Thêm dấu ? sau tên = không bắt buộc (vd "skip?"): chờ tối đa vài giây, không thấy thì bỏ qua.
ParseSeq(text) {
    steps := []
    for part in StrSplit(text, [",", "→", ">", ";", "`n"]) {
        part := Trim(part, " `t`r")
        if part = ""
            continue
        opt := SubStr(part, -1) = "?"
        part := Trim(RegExReplace(part, "\?$"))
        part := RegExReplace(part, "i)\.png$")
        if part != ""
            steps.Push({name: part, opt: opt})
    }
    return steps
}

SeqText(steps) {
    s := ""
    for st in steps
        s .= (A_Index > 1 ? " → " : "") st.name (st.opt ? "?" : "")
    return s
}

; Một bước: chỉ canh ĐÚNG MỘT ảnh cho tới khi thấy, rồi làm việc của ảnh đó.
; Trả về "ok", "stop", hoặc "stuck" (chờ quá lâu / mất kết nối → kết nối lại).
DoStep(st, idx, total, m, mapXY) {
    global Farm
    label := "Bước " idx "/" total ": chờ " st.name (st.opt ? " (không bắt buộc)" : "")
    SetFarmStep(label)
    t0 := Now()
    rescued := false
    lastClick := 0
    Loop {
        if Farm.stop
            return "stop"
        if Farm.paused {
            p0 := Now()
            if WaitWhilePaused() = "stop"
                return "stop"
            t0 += Now() - p0
            SetFarmStep(label)
        }
        if Farm.forceReconnect {
            Farm.forceReconnect := false
            return "stuck"
        }
        if FindCenter(st.name, &cx, &cy)
            break
        waited := (Now() - t0) / 1000
        if st.opt && waited >= CfgN("Farm", "optWait")
            return "ok"                 ; bước không bắt buộc: không thấy thì bỏ qua

        ; Failsafe: chờ quá lâu
        after := CfgN("Failsafe", "after")
        if CfgN("Failsafe", "on") && !st.opt && waited > after {
            if st.name = "start" || waited > after + CfgN("Failsafe", "rescueMax") {
                if CfgN("Reconnect", "on")
                    return "stuck"
                ; không bật kết nối lại: báo một lần rồi cứ chờ tiếp
                Notify("⚠️ Chờ " st.name " quá " Round(waited) " giây, vẫn đang chờ tiếp.")
                t0 := Now(), rescued := false
                continue
            }
            if !rescued {
                rescued := true
                AddStat("stuck")
                SetFarmStep(label " – failsafe: click cứu")
                Notify("⚠️ Chờ " st.name " quá " after " giây, đang chạy failsafe")
                if CfgN("Failsafe", "lookDown")
                    LookMove(CfgN("Failsafe", "lookDownPx"), 2)
            }
            if Now() - lastClick >= Max(0.1, CfgN("Failsafe", "clickEvery")) * 1000 {
                pt := FailsafePoint()
                ClickAt(pt[1], pt[2])
                lastClick := Now()
            }
        }
        if !StopSleep(Max(0.05, CfgN("Farm", "checkEvery")) * 1000)
            return "stop"
    }
    return ActOn(st.name, cx, cy, m, mapXY)
}

; Thấy ảnh rồi thì làm gì
ActOn(name, cx, cy, m, mapXY) {
    global Farm
    switch name {
        case "start":
            r := FarmWait(CfgN("Farm", "startDelay") * 1000)
            if r != ""
                return r
            Farm.counted := false        ; trận mới, chưa tính kết quả
            Farm.missionT0 := Now()
            if CfgN("Farm", "shiftFix")
                TapKeyName(Cfg("Farm", "lockKey"))
            if CfgN("Farm", "lookUp")
                LookMove(CfgN("Farm", "lookPx"), CfgN("Farm", "lookTime"))
            SetFarmStep("Phát bản ghi (không track gì cho tới khi xong)")
            r := PlayEvents(m, mapXY)
            return r = "end" ? "ok" : r
        case "skip":
            DoSkip()
            return "ok"
        case "win", "lose":
            r := FarmWait(CfgN("Farm", "lootDelay") * 1000)
            if r != ""
                return r
            FinishMission(name)
            return "ok"
        case "retry":
            if !Farm.counted {           ; chưa có bước win/lose: tính kết quả ngay lúc này
                r := FarmWait(CfgN("Farm", "lootDelay") * 1000)
                if r != ""
                    return r
                FinishMission(Find("win") ? "win" : Find("lose") ? "lose" : "unknown")
            }
            SetFarmStep("Bấm Retry")
            Loop 20 {                    ; bấm tới khi nút biến mất (trận mới đang tải)
                if !ClickImg("retry")
                    break
                if !StopSleep(1000)
                    return "stop"
            }
            return "ok"
        case "disconnect":
            return "stuck"
        default:                         ; ảnh tự thêm: click vào giữa ảnh
            SetFarmStep("Click " name)
            ClickAt(cx, cy)
            return StopSleep(300) ? "ok" : "stop"
    }
}

; Ghi kết quả trận (một lần mỗi trận): thống kê, loot, Discord
FinishMission(result) {
    global Farm, Sess
    if Farm.counted
        return
    Farm.counted := true
    SetFarmStep("Ghi kết quả: " result)
    loot := ScanLoot()
    AddStat("missions")
    AddStat(result = "win" ? "wins" : result = "lose" ? "losses" : "unknown")
    for n in loot
        AddLoot(n)
    if DiscordReady() && CfgN("Discord", "sendEach") {
        shot := CfgN("Discord", "shot") ? TakeShot() : ""
        secs := Round((Now() - Farm.missionT0) / 1000)
        head := result = "win" ? "✅ Thắng" : result = "lose" ? "❌ Thua" : "☑️ Xong"
        Notify(head " trận #" Sess.missions " (" secs " giây)"
            . (loot.Length ? "`nLoot: " JoinArr(loot, ", ") : "")
            . "`nPhiên này: " Sess.missions " trận, " Sess.wins " thắng", shot)
    }
    rep := CfgN("Discord", "reportEvery")
    if rep > 0 && DiscordReady() && Now() - Farm.lastReport >= rep * 60000 {
        Farm.lastReport := Now()
        Notify("📊 Báo cáo`n" StatsText())
    }
    UpdateStatsView()
}

; Phát trọn bản ghi. Không tìm ảnh nào trong lúc phát, chỉ nghe phím dừng / tạm dừng.
PlayEvents(m, mapXY) {
    held := Map()
    t0 := Now()
    i := 1
    n := m.events.Length
    while i <= n {
        e := m.events[i]
        r := WaitUntilChk(t0 + e[1])
        if r = "pause" {
            ReleaseAll(held)            ; tạm dừng: nhả hết phím đang giữ
            p0 := Now()
            r := WaitWhilePaused()
            t0 += Now() - p0
            if r = ""
                continue
        }
        if r != "" {
            ReleaseAll(held)
            return r
        }
        Fire(e, held, mapXY)
        i++
    }
    ReleaseAll(held)
    return "end"
}

WaitUntilChk(target) {
    Loop {
        rem := target - Now()
        r := FarmCheck()
        if r != ""
            return r
        if rem <= 0
            return ""
        if rem > 4
            Sleep(Floor(Min(rem - 3, 30)))
    }
}

; Chờ ms mili giây (vẫn nghe dừng / tạm dừng). "" khi chờ xong, hoặc "stop".
FarmWait(ms) {
    target := Now() + ms
    Loop {
        r := FarmCheck()
        if r = "pause" {
            p0 := Now()
            r := WaitWhilePaused()
            target += Now() - p0
        }
        if r != ""
            return r
        rem := target - Now()
        if rem <= 0
            return ""
        Sleep(Floor(Min(rem, 50)))
    }
}

WaitWhilePaused() {
    global Farm
    ShowFarmTip()
    while Farm.paused && !Farm.stop
        Sleep(100)
    ShowFarmTip()
    return Farm.stop ? "stop" : ""
}

; Chỉ kiểm tra phím dừng / tạm dừng – không tìm ảnh, nên không bao giờ làm khựng bản ghi.
FarmCheck() {
    global Farm
    if Farm.stop
        return "stop"
    if Farm.paused
        return "pause"
    return ""
}

; Bấm phím skip liên tục trong skipSpam giây (để trống phím thì click vào nút).
DoSkip() {
    global Farm
    SetFarmStep("Bấm Skip")
    k := Trim(Cfg("Farm", "skipKey"))
    endT := Now() + Max(0.2, CfgN("Farm", "skipSpam")) * 1000
    while Now() < endT && !Farm.stop {
        if k != ""
            TapKeyName(k)
        else
            ClickImg("skip")
        Sleep(120)
    }
}

FailsafePoint() {
    x := Trim(Cfg("Failsafe", "clickX")), y := Trim(Cfg("Failsafe", "clickY"))
    if IsInteger(x) && IsInteger(y)
        return [Integer(x), Integer(y)]
    r := GameRect()
    return [(r[1] + r[3]) // 2, r[2] + Round((r[4] - r[2]) * 0.83)]
}

; ============================================================================
;  KẾT NỐI LẠI
; ============================================================================
ReadSteps() {
    global STEPS_FILE, DEFAULT_STEPS
    return FileExist(STEPS_FILE) ? FileRead(STEPS_FILE, "UTF-8") : DEFAULT_STEPS
}

SaveSteps(text) {
    global STEPS_FILE
    try {
        f := FileOpen(STEPS_FILE, "w", "UTF-8")
        f.Write(text)
        f.Close()
    }
}

StopSleep(ms) {
    global Farm
    endT := A_TickCount + ms
    while A_TickCount < endT {
        if Farm.stop
            return false
        Sleep(Max(1, Min(100, endT - A_TickCount)))
    }
    return !Farm.stop
}

; Đóng game: đóng cửa sổ trước (cách này đóng được cả app Microsoft Store),
; còn sót thì tắt hẳn tiến trình.
CloseGame() {
    if h := GameHwnd() {
        try WinClose(h)
        endT := A_TickCount + 8000
        while WinExist(h) && A_TickCount < endT
            Sleep(300)
    }
    for p in [Trim(Cfg("Farm", "gameProc")), "RobloxPlayerBeta.exe"] {
        if p = "" || p = "ApplicationFrameHost.exe" || p = "explorer.exe"
            continue
        endT := A_TickCount + 8000
        while ProcessExist(p) && A_TickCount < endT {
            ProcessClose(p)
            Sleep(500)
        }
    }
}

WaitGame(secs) {
    global Farm
    endT := A_TickCount + secs * 1000
    while A_TickCount < endT {
        if Farm.stop
            return false
        if GameHwnd()
            return true
        Sleep(500)
    }
    return false
}

Reconnect(reason) {
    global Farm
    pid := Trim(Cfg("Reconnect", "placeId"))
    launch := Trim(Cfg("Reconnect", "launch"))
    if launch = ""
        launch := "roblox://placeId={id}"
    if !CfgN("Reconnect", "on") || (InStr(launch, "{id}") && pid = "")
        return false
    Notify("🔄 Kết nối lại (" reason ")", DiscordReady() ? TakeShot() : "")
    tries := Max(1, CfgN("Reconnect", "tries"))
    Loop tries {
        if Farm.stop
            return false
        SetFarmStep("Kết nối lại (" reason "), lần " A_Index "/" tries)
        CloseGame()
        if !StopSleep(3000)
            return false
        try Run(StrReplace(launch, "{id}", pid))
        catch as e {
            Notify("Không mở được Roblox: " e.Message)
            continue
        }
        if !WaitGame(90)
            continue
        ActivateGame()
        SetFarmStep("Chờ game tải…")
        if !StopSleep(CfgN("Reconnect", "loadWait") * 1000)
            return false
        ActivateGame()
        r := RunSteps(ReadSteps())
        if r = "stop"
            return false
        if r = "ok" {
            AddStat("reconnects")
            Notify("✅ Đã vào lại game")
            return true
        }
        Notify("Kết nối lại lần " A_Index " chưa được: " r)
    }
    Notify("❌ Kết nối lại thất bại sau " tries " lần", DiscordReady() ? TakeShot() : "")
    return false
}

; Chạy các bước tự viết. Trả về "ok", "stop" hoặc mô tả lỗi.
RunSteps(text) {
    global Farm
    for raw in StrSplit(text, "`n", "`r") {
        line := Trim(raw)
        if line = "" || SubStr(line, 1, 1) = "#" || SubStr(line, 1, 1) = ";"
            continue
        if Farm.stop
            return "stop"
        parts := StrSplit(line, " ", , 2)
        cmd := StrLower(parts[1])
        rest := parts.Length > 1 ? Trim(parts[2]) : ""
        a := rest = "" ? [] : StrSplit(RegExReplace(rest, "\s+", " "), " ")
        SetFarmStep("Bước: " line)
        try {
            switch cmd {
                case "wait":
                    if !StopSleep(Number(a[1]) * 1000)
                        return "stop"
                case "click":
                    ClickAt(Integer(a[1]), Integer(a[2]))
                case "waitimg", "clickimg":
                    secs := a.Length >= 2 ? Number(a[2]) : 30
                    p := WaitImg(a[1], secs)
                    if !p
                        return Farm.stop ? "stop" : "không thấy ảnh " a[1] ".png sau " secs " giây"
                    if cmd = "clickimg"
                        ClickAt(p[1], p[2])
                case "key":
                    times := a.Length >= 2 ? Integer(a[2]) : 1
                    Loop times {
                        Send("{" a[1] "}")
                        if !StopSleep(200)
                            return "stop"
                    }
                case "type":
                    SendText(rest)
                case "vip":
                    code := Trim(Cfg("Reconnect", "vip"))
                    if code != "" {
                        A_Clipboard := code
                        Sleep(150)
                        Send("^v")
                        Sleep(300)
                        Send("{Enter}")
                    }
                default:
                    return "lệnh không hiểu: " line
            }
        } catch as e {
            return "dòng '" line "' lỗi: " e.Message
        }
    }
    return "ok"
}

; ============================================================================
;  THỐNG KÊ
; ============================================================================
AddStat(key, n := 1) {
    global Sess, STATS_INI
    Sess.%key% += n
    IniWrite(IniRead(STATS_INI, "Total", key, 0) + n, STATS_INI, "Total", key)
}

AddLoot(name) {
    global Sess, STATS_INI
    Sess.loot[name] := (Sess.loot.Has(name) ? Sess.loot[name] : 0) + 1
    IniWrite(IniRead(STATS_INI, "Loot", name, 0) + 1, STATS_INI, "Loot", name)
}

LootText(m) {
    s := ""
    for k, v in m
        s .= (s = "" ? "" : ", ") k " ×" v
    return s = "" ? "chưa có" : s
}

StatsText() {
    global Sess, Farm, STATS_INI
    mins := (Now() - Sess.t0) / 60000
    rate := mins >= 1 ? Round(Sess.missions / mins * 60, 1) : 0
    s := "PHIÊN NÀY" (Farm.on ? " (đang chạy)" : "") "`n"
    s .= "  Bắt đầu " FormatTime(Sess.start, "HH:mm dd/MM") ", đã " Round(mins) " phút`n"
    s .= "  Trận: " Sess.missions "  (thắng " Sess.wins ", thua " Sess.losses ", không rõ " Sess.unknown ")`n"
    s .= "  Khoảng " rate " trận/giờ`n"
    s .= "  Kẹt (failsafe): " Sess.stuck "   Kết nối lại: " Sess.reconnects "`n"
    s .= "  Loot: " LootText(Sess.loot) "`n`n"
    t := (k) => IniRead(STATS_INI, "Total", k, 0)
    s .= "TỔNG TỪ TRƯỚC TỚI NAY`n"
    s .= "  Trận: " t("missions") "  (thắng " t("wins") ", thua " t("losses") ", không rõ " t("unknown") ")`n"
    s .= "  Kẹt: " t("stuck") "   Kết nối lại: " t("reconnects") "`n"
    total := Map()
    try {
        for line in StrSplit(IniRead(STATS_INI, "Loot"), "`n", "`r")
            if p := InStr(line, "=")
                total[SubStr(line, 1, p - 1)] := SubStr(line, p + 1)
    }
    s .= "  Loot: " LootText(total)
    return s
}

UpdateStatsView() {
    global StatsTxt
    try StatsTxt.Value := StatsText()
}

BtnResetStats(*) {
    global STATS_INI
    if MsgBox("Xoá toàn bộ thống kê tổng?", "Thống kê", "YesNo Icon?") != "Yes"
        return
    try FileDelete(STATS_INI)
    EnsureUnicodeIni(STATS_INI)
    UpdateStatsView()
}

; ============================================================================
;  DISCORD (webhook gửi tin; bot nhận lệnh). Gửi bất đồng bộ để không làm khựng macro.
; ============================================================================
BotReady() => Trim(Cfg("Discord", "botToken")) != "" && Trim(Cfg("Discord", "channelId")) != ""
DiscordReady() => Trim(Cfg("Discord", "webhook")) != "" || BotReady()

Notify(text, img := "") {
    wh := Trim(Cfg("Discord", "webhook"))
    if wh != ""
        return DiscordPost(wh, "", text, img)
    if BotReady()
        return DiscordPost("https://discord.com/api/v10/channels/" Trim(Cfg("Discord", "channelId")) "/messages",
            "Bot " Trim(Cfg("Discord", "botToken")), text, img)
    return false
}

JsonStr(s) {
    s := StrReplace(s, "\", "\\")
    s := StrReplace(s, '"', '\"')
    s := StrReplace(s, "`r", "\r")
    s := StrReplace(s, "`n", "\n")
    s := StrReplace(s, "`t", "\t")
    return '"' s '"'
}

Utf8(s) {
    n := StrPut(s, "UTF-8")
    buf := Buffer(n)
    StrPut(s, buf, "UTF-8")
    buf.Size := n - 1               ; bỏ ký tự kết thúc chuỗi
    return buf
}

; Ghép nhiều Buffer thành mảng byte (SAFEARRAY) cho WinHttp gửi đi
ByteArray(bufs*) {
    total := 0
    for b in bufs
        total += b.Size
    arr := ComObjArray(0x11, total)
    pData := 0
    DllCall("oleaut32\SafeArrayAccessData", "ptr", ComObjValue(arr), "ptr*", &pData)
    off := 0
    for b in bufs {
        DllCall("RtlMoveMemory", "ptr", pData + off, "ptr", b, "uptr", b.Size)
        off += b.Size
    }
    DllCall("oleaut32\SafeArrayUnaccessData", "ptr", ComObjValue(arr))
    return arr
}

DiscordPost(url, auth, text, img := "") {
    global HTTP_PENDING
    if StrLen(text) > 1900
        text := SubStr(text, 1, 1900) "…"
    json := '{"content":' JsonStr(text) '}'
    try {
        req := ComObject("WinHttp.WinHttpRequest.5.1")
        req.Open("POST", url, true)
        if auth != ""
            req.SetRequestHeader("Authorization", auth)
        if img != "" && FileExist(img) {
            b := "----AhkFarm" A_TickCount
            head := "--" b "`r`nContent-Disposition: form-data; name=`"payload_json`"`r`nContent-Type: application/json`r`n`r`n"
                . json "`r`n--" b "`r`nContent-Disposition: form-data; name=`"files[0]`"; filename=`"screen.png`"`r`nContent-Type: image/png`r`n`r`n"
            body := ByteArray(Utf8(head), FileRead(img, "RAW"), Utf8("`r`n--" b "--`r`n"))
            req.SetRequestHeader("Content-Type", "multipart/form-data; boundary=" b)
        } else {
            body := ByteArray(Utf8(json))
            req.SetRequestHeader("Content-Type", "application/json")
        }
        req.Send(body)
        HTTP_PENDING.Push({req: req, body: body, t: A_TickCount})
        return true
    } catch as e {
        SetStatus("Discord lỗi: " e.Message)
        return false
    }
}

HttpCleanup() {
    global HTTP_PENDING
    keep := []
    for p in HTTP_PENDING {
        done := false
        try done := p.req.WaitForResponse(0)
        catch
            done := true
        if !done {
            if A_TickCount - p.t < 60000
                keep.Push(p)
            continue
        }
        try {
            st := p.req.Status
            if st = 429
                SetStatus("Discord: gửi quá nhanh (429), bỏ qua 1 tin.")
            else if st >= 400
                SetStatus("Discord trả lỗi " st " – kiểm tra webhook / token.")
        }
    }
    HTTP_PENDING := keep
}

IdGreater(a, b) {
    if b = ""
        return true
    if StrLen(a) != StrLen(b)
        return StrLen(a) > StrLen(b)
    return StrCompare(a, b) > 0
}

; Hỏi Discord mỗi 3 giây xem có tin nhắn lệnh mới trong kênh không (không chặn macro).
BotPoll() {
    static req := 0, lastId := "", ready := false, key := ""
    if !CfgN("Discord", "botOn") || !BotReady() {
        req := 0, ready := false, lastId := ""
        return
    }
    ch := Trim(Cfg("Discord", "channelId")), tok := Trim(Cfg("Discord", "botToken"))
    if key != ch "|" tok {
        key := ch "|" tok
        req := 0, ready := false, lastId := ""
    }
    if req {
        done := false
        try done := req.WaitForResponse(0)
        catch {
            req := 0
            return
        }
        if !done
            return
        st := 0, txt := ""
        try {
            st := req.Status
            txt := req.ResponseText
        }
        req := 0
        if st != 200 {
            if st = 401 || st = 403 || st = 404
                SetStatus("Discord bot: lỗi " st " (sai token / channel ID, hoặc bot thiếu quyền)")
            return
        }
        maxId := lastId
        pos := 1
        while pos := RegExMatch(txt, '"id"\s*:\s*"(\d+)"', &mm, pos) {
            if IdGreater(mm[1], maxId)
                maxId := mm[1]
            pos += mm.Len
        }
        cmds := []
        pos := 1
        while pos := RegExMatch(txt, '"content"\s*:\s*"(![A-Za-z]+)', &mm, pos) {
            cmds.InsertAt(1, StrLower(mm[1]))     ; Discord trả tin mới trước → đảo lại
            pos += mm.Len
        }
        if ready                                  ; lần đầu chỉ ghi nhận, không chạy lệnh cũ
            for c in cmds
                BotCommand(c)
        ready := true
        lastId := maxId
        return
    }
    url := "https://discord.com/api/v10/channels/" ch "/messages?limit=10" (lastId != "" ? "&after=" lastId : "")
    try {
        req := ComObject("WinHttp.WinHttpRequest.5.1")
        req.Open("GET", url, true)
        req.SetRequestHeader("Authorization", "Bot " tok)
        req.Send()
    } catch {
        req := 0
    }
}

BotCommand(c) {
    global Farm
    switch c {
        case "!start":
            if Farm.on {
                Notify("Đang farm rồi.")
            } else {
                Notify("▶ Nhận lệnh !start")
                SetTimer(StartFarm, -50)
            }
        case "!stop":
            if Farm.on {
                Farm.stop := true
                Notify("⏹ Đang dừng farm…")
            } else {
                Notify("Farm đang không chạy.")
            }
        case "!pause":
            if Farm.on && !Farm.paused {
                Farm.paused := true
                ShowFarmTip()
                Notify("⏸ Đã tạm dừng.")
            }
        case "!resume":
            if Farm.on && Farm.paused {
                Farm.paused := false
                ShowFarmTip()
                Notify("▶ Tiếp tục.")
            }
        case "!reconnect":
            if Farm.on {
                Farm.forceReconnect := true
                Notify("🔄 Sẽ kết nối lại ở lần kiểm tra tới.")
            } else {
                Notify("Farm đang không chạy.")
            }
        case "!screenshot":
            Notify("📸 Màn hình lúc này", TakeShot())
        case "!stats":
            Notify("📊`n" StatsText())
        case "!status":
            Notify(Farm.on ? (Farm.paused ? "⏸ Tạm dừng – " : "▶ ") Farm.step : "Đang nghỉ (không farm).")
        case "!help":
            Notify("Lệnh: !start !stop !pause !resume !reconnect !screenshot !stats !status")
    }
}

; ============================================================================
;  GIAO DIỆN
; ============================================================================
AddRow(sec, key, label, w := 80, lw := 420, opts := "") {
    global MainGui
    MainGui.Add("Text", "xs y+12 w" lw, label)
    c := MainGui.Add("Edit", "x+8 yp-3 w" w " " opts, Cfg(sec, key))
    c.OnEvent("Change", (ctl, *) => SaveField(sec, key, ctl.Value))
    return c
}

AddCheck(sec, key, label) {
    global MainGui
    c := MainGui.Add("Checkbox", "xs y+12", label)
    c.Value := CfgN(sec, key) ? 1 : 0
    c.OnEvent("Click", (ctl, *) => SaveField(sec, key, ctl.Value))
    return c
}

BuildGui() {
    global MainGui, LV, RepeatEdit, GapEdit, SB, FarmDDL, ImgLV, StatsTxt, StepsEdit, FsPointTxt, GameTxt, Tabs
    global HK_REC, HK_PLAY, HK_FARM, HK_PAUSE, MACRO_DIR, IMG_DIR
    MainGui := Gui(, "Macro Recorder + Farm")
    MainGui.SetFont("s10", "Segoe UI")
    Tabs := MainGui.Add("Tab3", "w670 h630", ["Macro", "Farm", "Failsafe", "Ảnh mẫu", "Kết nối lại", "Discord", "Thống kê"])

    ; ---------- 1. Macro (ghi / phát) ----------
    Tabs.UseTab(1)
    MainGui.Add("Text", "Section w630", HK_REC ": ghi / dừng     " HK_PLAY ": phát / dừng     "
        . HK_FARM ": farm / dừng farm     " HK_PAUSE ": tạm dừng farm")
    LV := MainGui.Add("ListView", "xs w630 r14 -Multi", ["Tên", "Thời lượng", "Thao tác", "Ngày ghi"])
    LV.OnEvent("DoubleClick", (*) => TogglePlay())
    MainGui.Add("Button", "xs w80 Section", "● Ghi").OnEvent("Click", BtnRecord)
    MainGui.Add("Button", "ys w80", "▶ Phát").OnEvent("Click", (*) => TogglePlay())
    MainGui.Add("Text", "ys+5", "Lặp:")
    RepeatEdit := MainGui.Add("Edit", "ys w55 Number", "1")
    MainGui.Add("UpDown", "Range0-9999", 1)
    MainGui.Add("Text", "ys+5", "Nghỉ (giây):")
    GapEdit := MainGui.Add("Edit", "ys w50 Number")
    MainGui.Add("Button", "ys w75", "Đổi tên").OnEvent("Click", BtnRename)
    MainGui.Add("Button", "ys w60", "Xoá").OnEvent("Click", BtnDelete)
    AddCheck("Play", "forcePos", "Luôn theo toạ độ chuột đã ghi, kể cả khi game ẩn con trỏ (mặc định: chỉ khi con trỏ đang hiện)")
    MainGui.Add("Text", "xs cGray w630", "GHI NỐI: phát bản ghi bằng " HK_PLAY ", tới chỗ muốn sửa thì bấm " HK_REC
        . " → macro dừng phát, bạn tự chơi tiếp, bấm " HK_REC " lần nữa để lưu thành bản mới (phần đầu cũ + phần sau mới).")
    MainGui.Add("Text", "xs cGray w630", "Nghỉ để trống hoặc 0 = chỉ chạy 1 lần.  Muốn lặp thì nhập nghỉ từ 1 đến 100 giây.  Lặp = 0: vô hạn.")
    MainGui.Add("Button", "xs w180", "📂 Mở thư mục macro").OnEvent("Click", (*) => Run(MACRO_DIR))
    MainGui.Add("Button", "x+10 w100", "↻ Làm mới").OnEvent("Click", (*) => RefreshList())

    ; ---------- 2. Farm ----------
    Tabs.UseTab(2)
    MainGui.Add("Text", "Section w630", "Macro chỉ canh MỘT ảnh mỗi lúc, theo đúng thứ tự bạn đặt, hết thì quay lại từ đầu. "
        . "Thấy start → phát trọn bản ghi (lúc phát không tìm ảnh nào). retry → bấm Retry. skip → bấm phím skip. "
        . "win / lose → ghi kết quả + loot. Ảnh tự thêm → click vào nó. Thêm ? sau tên = không bắt buộc (vd skip?).")
    MainGui.Add("Text", "xs y+14 w160", "Thứ tự track:")
    AddSeq := MainGui.Add("Edit", "x+8 yp-3 w460", Cfg("Farm", "sequence"))
    AddSeq.OnEvent("Change", (c, *) => SaveField("Farm", "sequence", c.Value))
    MainGui.Add("Text", "xs y+6 cGray w630", "Ví dụ:  start, retry     hoặc     skip?, start, win, retry")
    MainGui.Add("Text", "xs y+10 w300", "Bản ghi phát khi thấy start:")
    FarmDDL := MainGui.Add("DropDownList", "x+8 yp-3 w320")
    FarmDDL.OnEvent("Change", (c, *) => SaveField("Farm", "macro", c.Text))
    AddRow("Farm", "optWait", "Bước có dấu ? chờ tối đa (giây) rồi bỏ qua")
    AddRow("Farm", "startDelay", "Thấy start rồi chờ thêm bao lâu mới phát (giây)")
    AddRow("Farm", "skipKey", "Thấy ảnh 'skip' thì bấm phím (trống = click vào nút)", 60)
    AddRow("Farm", "skipSpam", "      Bấm liên tục trong (giây)")
    AddCheck("Farm", "shiftFix", "Bấm phím khoá camera 1 lần lúc đầu trận (sửa lỗi shift lock)")
    AddCheck("Farm", "lookUp", "Căn camera đầu trận: phím khoá → di chuột dọc → phím khoá")
    AddRow("Farm", "lookPx", "      Di chuột dọc bao nhiêu pixel (âm = ngẩng lên)")
    AddRow("Farm", "lookTime", "      Trong bao lâu (giây)")
    AddRow("Farm", "lockKey", "Phím khoá camera (tên phím AHK, vd LControl)", 100)
    AddRow("Farm", "checkEvery", "Lúc đang chờ ảnh: tìm mỗi bao nhiêu giây")
    AddRow("Farm", "lootDelay", "Thấy win / lose (hoặc retry) chờ loot hiện bao lâu (giây)")
    GameTxt := MainGui.Add("Text", "xs y+16 w440", GameText())
    MainGui.Add("Button", "x+8 yp-5 w180", "🎮 Lấy cửa sổ game").OnEvent("Click", BtnPickGame)
    MainGui.Add("Button", "xs y+16 w230", "▶ Bắt đầu / dừng farm (" HK_FARM ")").OnEvent("Click", ToggleFarm)
    MainGui.Add("Button", "x+10 w230", "⏸ Tạm dừng / tiếp tục (" HK_PAUSE ")").OnEvent("Click", TogglePause)

    ; ---------- 3. Failsafe ----------
    Tabs.UseTab(3)
    MainGui.Add("Text", "Section w630", "Chờ một bước trong thứ tự track quá lâu thì coi là bị kẹt: nhìn xuống đất rồi click liên tục vào một điểm "
        . "trong lúc vẫn chờ ảnh đó. Cứu không được thì kết nối lại (nếu bật). Riêng bước start: quá lâu là kết nối lại luôn.")
    AddCheck("Failsafe", "on", "Bật failsafe")
    AddRow("Failsafe", "after", "Chờ một bước quá bao nhiêu giây thì coi là kẹt")
    AddCheck("Failsafe", "lookDown", "Nhìn xuống đất trước khi click (phím khoá → di chuột xuống → phím khoá)")
    AddRow("Failsafe", "lookDownPx", "      Di chuột xuống bao nhiêu pixel")
    AddRow("Failsafe", "clickEvery", "Click mỗi bao nhiêu giây")
    AddRow("Failsafe", "rescueMax", "Cứu tối đa bao nhiêu giây, quá thì kết nối lại")
    FsPointTxt := MainGui.Add("Text", "xs y+18 w630", FsPointText())
    MainGui.Add("Button", "xs w150", "Chọn điểm click").OnEvent("Click", BtnPickFs)
    MainGui.Add("Button", "x+10 w260", "Dùng mặc định (giữa, 83% chiều cao)").OnEvent("Click", BtnFsDefault)
    MainGui.Add("Button", "x+10 w130", "Thử failsafe").OnEvent("Click", BtnFsTest)

    ; ---------- 4. Ảnh mẫu ----------
    Tabs.UseTab(4)
    MainGui.Add("Text", "Section w630", "Mở game tới đúng màn hình rồi bấm Chụp và khoanh vùng. Chọn vùng nhỏ, đặc trưng "
        . "(vd: chữ RETRY), tránh phần nền hay thay đổi.")
    ImgLV := MainGui.Add("ListView", "xs w630 r11 -Multi", ["Ảnh", "Dùng để", "Trạng thái", "Sai lệch"])
    ImgLV.OnEvent("DoubleClick", BtnCapture)
    MainGui.Add("Button", "xs w95 Section", "📷 Chụp").OnEvent("Click", BtnCapture)
    MainGui.Add("Button", "ys w95", "🔍 Thử tìm").OnEvent("Click", BtnTestFind)
    MainGui.Add("Button", "ys w105", "Đặt sai lệch").OnEvent("Click", BtnTol)
    MainGui.Add("Button", "ys w80", "Xoá ảnh").OnEvent("Click", BtnDelImg)
    MainGui.Add("Button", "ys w90", "+ Loot").OnEvent("Click", BtnAddLoot)
    MainGui.Add("Button", "ys w110", "+ Ảnh khác").OnEvent("Click", BtnAddOther)
    MainGui.Add("Text", "xs cGray w630", "Sai lệch 0 = giống hệt. 30–80 là hợp lý: không tìm thấy thì tăng, bắt nhầm thì giảm.`n"
        . "Loot: mỗi ảnh trong images\loot là một loại loot, thấy trên màn hình kết quả thì +1.`n"
        . "Ảnh khác: đặt tên vào Thứ tự track để click vào nó, hoặc dùng cho waitimg / clickimg ở tab Kết nối lại.")
    MainGui.Add("Button", "xs w180", "📂 Mở thư mục ảnh").OnEvent("Click", (*) => Run(IMG_DIR))

    ; ---------- 5. Kết nối lại ----------
    Tabs.UseTab(5)
    MainGui.Add("Text", "Section w0 h0")
    AddCheck("Reconnect", "on", "Tự kết nối lại khi mất kết nối, trận kẹt quá lâu, hoặc nhận lệnh !reconnect")
    AddRow("Reconnect", "placeId", "Place ID (số trong link roblox.com/games/SỐ/…)", 160, 400)
    AddRow("Reconnect", "launch", "Lệnh mở game ({id} = Place ID)", 300, 260)
    AddRow("Reconnect", "vip", "Mã VIP server (dùng với lệnh vip)", 160, 400)
    AddRow("Reconnect", "loadWait", "Chờ game tải xong (giây)", 80, 400)
    AddRow("Reconnect", "tries", "Thử tối đa (lần)", 80, 400)
    MainGui.Add("Text", "xs y+14", "Các bước sau khi game mở lại (mỗi dòng một lệnh):")
    StepsEdit := MainGui.Add("Edit", "xs w630 r7 -Wrap HScroll WantTab", ReadSteps())
    StepsEdit.OnEvent("Change", (c, *) => SaveSteps(c.Value))
    MainGui.Add("Text", "xs cGray w630", "wait 2  ·  click X Y  ·  waitimg TÊN [giây]  ·  clickimg TÊN [giây]  ·  key PHÍM [số lần]  ·  type CHỮ  ·  vip`n"
        . "TÊN = file .png trong thư mục images (chụp ở tab Ảnh mẫu → + Ảnh khác). PHÍM theo tên AHK: Enter, Down, Escape, \ …")
    MainGui.Add("Button", "xs w190", "+ Thêm click toạ độ").OnEvent("Click", BtnAddClickStep)
    MainGui.Add("Button", "x+10 w190", "▶ Thử chạy các bước").OnEvent("Click", BtnTestSteps)

    ; ---------- 6. Discord ----------
    Tabs.UseTab(6)
    MainGui.Add("Text", "Section w0 h0")
    AddRow("Discord", "webhook", "Webhook URL", 500, 110)
    AddCheck("Discord", "sendEach", "Gửi kết quả sau mỗi trận")
    AddCheck("Discord", "shot", "Kèm ảnh chụp màn hình game")
    AddRow("Discord", "reportEvery", "Gửi báo cáo thống kê mỗi bao nhiêu phút (0 = tắt)", 80, 400)
    MainGui.Add("Text", "xs y+20 w630", "Điều khiển từ xa bằng bot Discord (không bắt buộc):")
    AddCheck("Discord", "botOn", "Nhận lệnh từ kênh Discord")
    AddRow("Discord", "botToken", "Bot token", 500, 110, "Password")
    AddRow("Discord", "channelId", "Channel ID", 200, 110)
    MainGui.Add("Text", "xs y+10 cGray w630", "Lệnh: !start !stop !pause !resume !reconnect !screenshot !stats !status !help`n"
        . "Bot cần quyền xem kênh, đọc lịch sử, gửi tin nhắn, và bật Message Content Intent trong Discord Developer Portal. "
        . "Không có webhook thì bot tự trả lời.")
    MainGui.Add("Button", "xs w150", "Gửi thử").OnEvent("Click", BtnDiscordTest)

    ; ---------- 7. Thống kê ----------
    Tabs.UseTab(7)
    StatsTxt := MainGui.Add("Edit", "Section w630 r20 ReadOnly -Wrap", "")
    MainGui.Add("Button", "xs w120", "↻ Cập nhật").OnEvent("Click", (*) => UpdateStatsView())
    MainGui.Add("Button", "x+10 w210", "Gửi báo cáo lên Discord").OnEvent("Click", (*) => Notify("📊`n" StatsText()))
    MainGui.Add("Button", "x+10 w160", "Xoá thống kê tổng").OnEvent("Click", BtnResetStats)

    Tabs.UseTab()
    SB := MainGui.Add("StatusBar")
    MainGui.OnEvent("Close", (*) => ExitApp())
    MainGui.Show()
    SetStatus("Sẵn sàng. Thả file .macro người khác gửi vào thư mục macro để dùng.")
}

RefreshList(selectPath := "") {
    global LV, FarmDDL, MACRO_DIR
    LV.Delete()
    names := []
    Loop Files MACRO_DIR "\*.macro" {
        h := ReadHeader(A_LoopFileFullPath)
        n := RegExReplace(A_LoopFileName, "i)\.macro$")
        names.Push(n)
        row := LV.Add(, n, Format("{:.1f} giây", h.duration), h.events, h.recorded)
        if A_LoopFileFullPath = selectPath
            LV.Modify(row, "Select Focus Vis")
    }
    LV.ModifyCol(1, 230)
    LV.ModifyCol(2, "AutoHdr")
    LV.ModifyCol(3, "AutoHdr")
    LV.ModifyCol(4, "AutoHdr")

    FarmDDL.Delete()
    FarmDDL.Add(names)
    cur := Cfg("Farm", "macro")
    for i, n in names
        if n = cur
            FarmDDL.Value := i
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
    newName := CleanName(ib.Value)
    newPath := MACRO_DIR "\" newName ".macro"
    if FileExist(newPath) {
        MsgBox("Đã có macro trùng tên.", "Đổi tên", "Icon!")
        return
    }
    FileMove(path, newPath)
    if Cfg("Farm", "macro") = old
        SaveField("Farm", "macro", newName)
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

; ---------------- Tab Ảnh mẫu ----------------
RefreshImages() {
    global ImgLV, IMG_ROWS, BUILTIN_IMGS, IMG_DIR, LOOT_DIR
    ImgLV.Delete()
    IMG_ROWS := []
    builtin := Map()
    for it in BUILTIN_IMGS {
        f := ImgPath(it[1])
        builtin[it[1]] := 1
        IMG_ROWS.Push({file: f, key: it[1], label: it[1]})
        ImgLV.Add(, it[1] ".png", it[2], ImgState(f, it[1]), Tol(it[1]))
    }
    Loop Files LOOT_DIR "\*.png" {
        n := RegExReplace(A_LoopFileName, "i)\.png$")
        IMG_ROWS.Push({file: A_LoopFileFullPath, key: "loot_" n, label: "loot " n})
        ImgLV.Add(, "loot\" A_LoopFileName, "Loot: " n, ImgState(A_LoopFileFullPath, "loot_" n), Tol("loot_" n))
    }
    Loop Files IMG_DIR "\*.png" {
        n := RegExReplace(A_LoopFileName, "i)\.png$")
        if builtin.Has(n)
            continue
        IMG_ROWS.Push({file: A_LoopFileFullPath, key: n, label: n})
        ImgLV.Add(, A_LoopFileName, "→ click (ảnh tự thêm)", ImgState(A_LoopFileFullPath, n), Tol(n))
    }
    ImgLV.ModifyCol(1, 170)
    ImgLV.ModifyCol(2, 280)
    ImgLV.ModifyCol(3, 100)
    ImgLV.ModifyCol(4, "AutoHdr")
}

; ✔ có = tìm nhanh quanh chỗ chụp; ⚠ = ảnh cũ chưa biết chỗ, tìm cả màn hình (chậm) → nên chụp lại
ImgState(file, key) => !FileExist(file) ? "✘ chưa có" : ImgPos(key) ? "✔ có" : "⚠ chụp lại"

SelImgRow() {
    global ImgLV, IMG_ROWS
    row := ImgLV.GetNext()
    if !row {
        SetStatus("Chọn một ảnh trong danh sách trước.")
        return 0
    }
    return IMG_ROWS[row]
}

CaptureTemplate(file, label, key) {
    global MainGui
    MainGui.Minimize()
    Sleep(400)
    r := SelectRegion("Kéo chuột khoanh vùng cho ảnh: " label)
    ok := false
    if r {
        old := PMDpi()
        ok := SaveScreenPNG(r[1], r[2], r[3], r[4], file)
        if ok {
            g := GameRect()
            SetImgPos(key, r[1] - g[1], r[2] - g[2])    ; nhớ chỗ chụp để sau này chỉ tìm quanh đó
        }
        RestoreDpi(old)
    }
    MainGui.Restore()
    SetStatus(ok ? "Đã lưu ảnh: " label StrReplace(BigImgWarning(file), "`n", "  ") : "Đã huỷ chụp.")
    RefreshImages()
    return ok
}

BtnCapture(*) {
    if it := SelImgRow()
        CaptureTemplate(it.file, it.label, it.key)
}

BtnTestFind(*) {
    global MainGui
    it := SelImgRow()
    if !it
        return
    if !FileExist(it.file) {
        SetStatus("Ảnh này chưa có, chụp trước đã.")
        return
    }
    MainGui.Minimize()
    Sleep(500)
    old := PMDpi()
    t := A_TickCount
    found := FindImg(it.file, Tol(it.key), &x, &y, it.key)
    ms := A_TickCount - t
    if found {
        sz := ImgSize(it.file)
        FlashBox(x, y, sz[1], sz[2])
    }
    RestoreDpi(old)
    MainGui.Restore()
    ; Không dùng MsgBox: bảng có thể bị game che mất, macro sẽ đứng chờ bấm OK
    msg := found ? "✔ Tìm thấy " it.label " tại " x ", " y "  (mất " ms " ms)"
                 : "✘ Không thấy " it.label " (sai lệch " Tol(it.key) ", mất " ms " ms) – thử tăng sai lệch hoặc chụp lại"
    msg .= BigImgWarning(it.file)
    SetStatus(msg)
    ToolTip(msg)
    SetTimer(() => ToolTip(), -5000)
}

; Ảnh mẫu càng to thì tìm càng chậm (macro khựng, dễ lệch nhịp bản ghi)
BigImgWarning(file) {
    sz := ImgSize(file)
    if sz[1] * sz[2] > 40000
        return "`n⚠ Ảnh hơi to (" sz[1] "x" sz[2] "), tìm sẽ chậm – nên chụp lại vùng nhỏ hơn, cỡ một chữ hoặc một nút."
    return ""
}

BtnTol(*) {
    global INI, SETTINGS
    it := SelImgRow()
    if !it
        return
    ib := InputBox("Sai lệch màu cho " it.label " (0–255, khuyên dùng 30–80):", "Sai lệch", "w320 h130", Tol(it.key))
    if ib.Result != "OK"
        return
    v := Trim(ib.Value)
    if !IsInteger(v) || v < 0 || v > 255 {
        MsgBox("Nhập số nguyên từ 0 đến 255.", "Sai lệch", "Icon!")
        return
    }
    SETTINGS["Images"][it.key] := Integer(v)
    IniWrite(Integer(v), INI, "Images", it.key)
    RefreshImages()
}

BtnDelImg(*) {
    it := SelImgRow()
    if !it || !FileExist(it.file)
        return
    if MsgBox("Chuyển ảnh " it.label " vào Thùng rác?", "Xoá ảnh", "YesNo Icon?") = "Yes" {
        FileRecycle(it.file)
        RefreshImages()
    }
}

AskImageName(title) {
    ib := InputBox("Tên ảnh (chữ không dấu, số, _ hoặc -):", title, "w320 h120")
    if ib.Result != "OK"
        return ""
    return Trim(RegExReplace(Trim(ib.Value), "[^\w\-]", "_"), "_")
}

BtnAddLoot(*) {
    global LOOT_DIR
    if (n := AskImageName("Thêm loại loot")) != ""
        CaptureTemplate(LOOT_DIR "\" n ".png", "loot " n, "loot_" n)
}

BtnAddOther(*) {
    if (n := AskImageName("Thêm ảnh cho bước kết nối lại")) != ""
        CaptureTemplate(ImgPath(n), n, n)
}

; ---------------- Tab Failsafe ----------------
FsPointText() {
    x := Trim(Cfg("Failsafe", "clickX")), y := Trim(Cfg("Failsafe", "clickY"))
    if IsInteger(x) && IsInteger(y)
        return "Điểm click khi cứu: " x ", " y
    return "Điểm click khi cứu: mặc định (giữa chiều ngang, 83% chiều cao cửa sổ Roblox)"
}

BtnPickFs(*) {
    global MainGui, FsPointTxt
    MainGui.Minimize()
    ActivateGame()
    Sleep(400)
    p := SelectRegion("Bấm vào điểm failsafe sẽ click", true)
    if p {
        SaveField("Failsafe", "clickX", p[1])
        SaveField("Failsafe", "clickY", p[2])
    }
    FsPointTxt.Value := FsPointText()
    MainGui.Restore()
}

BtnFsDefault(*) {
    global FsPointTxt
    SaveField("Failsafe", "clickX", "")
    SaveField("Failsafe", "clickY", "")
    FsPointTxt.Value := FsPointText()
}

BtnFsTest(*) {
    global Farm, MainGui
    if Farm.on
        return
    MainGui.Minimize()
    ActivateGame()
    Sleep(500)
    old := PMDpi()
    if CfgN("Failsafe", "lookDown")
        LookMove(CfgN("Failsafe", "lookDownPx"), 2)
    pt := FailsafePoint()
    Loop 3 {
        ClickAt(pt[1], pt[2])
        Sleep(500)
    }
    RestoreDpi(old)
    MainGui.Restore()
    SetStatus("Đã thử failsafe: nhìn xuống + 3 lần click tại " pt[1] ", " pt[2])
}

; ---------------- Tab Kết nối lại ----------------
BtnAddClickStep(*) {
    global MainGui, StepsEdit
    MainGui.Minimize()
    ActivateGame()
    Sleep(400)
    p := SelectRegion("Bấm vào điểm cần click khi kết nối lại", true)
    MainGui.Restore()
    if !p
        return
    v := StepsEdit.Value
    v .= (v = "" || SubStr(v, -1) = "`n" ? "" : "`r`n") "click " p[1] " " p[2]
    StepsEdit.Value := v
    SaveSteps(v)
}

BtnTestSteps(*) {
    global Farm, MainGui, StepsEdit
    if Farm.on
        return
    MainGui.Minimize()
    ActivateGame()
    Sleep(500)
    Farm.stop := false
    old := PMDpi()
    r := RunSteps(StepsEdit.Value)
    RestoreDpi(old)
    MainGui.Restore()
    msg := r = "ok" ? "✔ Chạy xong các bước." : "✘ Dừng giữa chừng: " r
    SetStatus(msg)
    ToolTip(msg)
    SetTimer(() => ToolTip(), -5000)
}

; ---------------- Tab Discord ----------------
BtnDiscordTest(*) {
    if !DiscordReady() {
        MsgBox("Nhập Webhook URL (hoặc Bot token + Channel ID) trước.", "Discord", "Icon!")
        return
    }
    Notify("👋 Thử kết nối từ Macro Recorder + Farm", CfgN("Discord", "shot") ? TakeShot() : "")
    SetStatus("Đã gửi tin thử, xem kênh Discord.")
}

Cleanup(*) {
    global Play, Farm
    ; try: nếu script lỗi ngay lúc khởi động thì các biến này chưa có – vẫn thoát êm
    try Play.stop := true
    try Farm.stop := true
    try StopRecord(false)
    DllCall("winmm\timeEndPeriod", "uint", 1)
}
