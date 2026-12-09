# 🎬 Macro Recorder (AutoHotkey v2)

Ghi lại thao tác bàn phím và chuột, rồi phát lại đúng thứ tự và đúng thời gian. Macro lưu thành file text `.macro`, gửi cho người khác dùng được.

## Cách dùng
1. Cài [AutoHotkey v2](https://www.autohotkey.com/), chạy `MacroRecorder.ahk`.
2. **F9**: bắt đầu ghi, thao tác như bình thường, rồi **F9** lần nữa để dừng và đặt tên.
3. Chọn macro trong danh sách, bấm **F10** (hoặc nút ▶ Phát, hoặc nháy đúp) để phát. Bấm **F10** lần nữa để dừng giữa chừng.
4. Lặp lại kiểu autoclicker:
   - **Nghỉ (giây)** để trống hoặc 0: macro chỉ chạy **1 lần**, bỏ qua ô Lặp.
   - **Nghỉ** từ **1 đến 100 giây**: chạy đủ số lần trong ô **Lặp**, giữa hai lần nghỉ đúng số giây đã nhập. Ô **Lặp = 0** là **lặp vô hạn** cho tới khi bấm F10. Lúc nghỉ có đồng hồ đếm ngược ở góc màn hình, bấm **F10** vẫn dừng được ngay.

5. **Canh màn hình** (chạy macro ngay khi màn hình load xong):
   - Chọn macro, bấm **🎯 Đặt điểm canh**. Mở màn hình lúc đã load xong, di chuột tới vài chỗ đặc trưng (chữ, nút, icon) rồi bấm **F8** ở mỗi chỗ (nên 2–4 điểm). Mỗi điểm đã lấy hiện một **chấm đỏ có số** ngay tại đó. Bấm nhầm thì **Backspace** để xoá điểm vừa lấy. Bấm **Enter** khi xong, **Esc** để huỷ.
   - Chọn **Có** = chạy khi màn hình đó xuất hiện (thường dùng), **Không** = chạy khi màn hình đó biến mất (khi bạn lấy điểm ở màn hình loading).
   - Bấm **F10**: macro chờ tới khi màn hình khớp liên tục 0,3 giây rồi mới chạy. Với **Lặp** > 1 hoặc **Lặp = 0** (canh mãi), sau mỗi lần chạy nó chờ màn hình đổi đi (load lại) rồi khớp lần nữa mới chạy tiếp, nên không chạy lặp liên tục khi màn hình đứng yên.
   - Bỏ tick **Chờ màn hình khớp điểm canh** nếu muốn phát ngay như cũ. Sai lệch màu cho phép (`TRIG_TOL`) và thời gian khớp (`TRIG_STABLE`) chỉnh được ở đầu file script.

Muốn chia sẻ: gửi file trong thư mục `macros\`. Người nhận thả file vào thư mục `macros\` của họ rồi bấm ↻ Làm mới.

## Cách hoạt động
| Phần | Kỹ thuật |
|---|---|
| Ghi | Hook cấp thấp của Windows (`WH_KEYBOARD_LL`, `WH_MOUSE_LL`) nhận mọi thao tác theo đúng thứ tự toàn cục |
| Đo thời gian | `QueryPerformanceCounter`, chính xác dưới 1 ms |
| Phát | Chờ theo mốc thời gian tuyệt đối (không bị trôi dần), ngủ thô rồi quay vòng chờ vài ms cuối; gửi bằng `SendInput` (phím theo scancode vật lý) và `SetCursorPos` |
| An toàn | Bỏ qua thao tác do phần mềm khác giả lập; dừng giữa chừng thì tự nhả mọi phím và nút chuột đang giữ |
| Khác màn hình | Lưu độ phân giải lúc ghi; phát trên máy khác thì hỏi có co giãn toạ độ theo tỉ lệ không |
| DPI | Dùng toạ độ vật lý (per-monitor DPI) nên không lệch trên màn hình phóng to 125%, 150% |
| Xoay camera trong game | Ghi thêm độ dịch chuyển thô của chuột bằng **Raw Input**, phát lại bằng di chuột tương đối (game 3D như Roblox đọc kiểu này). Lúc phát, nếu game đang ẩn/khoá con trỏ thì không kéo con trỏ về toạ độ để khỏi giành chuột với game |

## Định dạng file `.macro`
```
; AHK Macro v1
; screen=0,0,1920,1080
; recorded=2026-11-30 10:30
; events=3
; duration=0.512
0.000 M 960 540 0        ← di chuột tới (960, 540)
250.118 D 960 540 1      ← nhấn chuột trái
311.904 U 960 540 1      ← nhả chuột trái
```
Loại: `M` di chuột (toạ độ), `L` di chuột tương đối (dx, dy, dùng để xoay camera), `D`/`U` nhấn/nhả chuột (1 trái, 2 phải, 3 giữa, 4–5 nút phụ), `W`/`H` lăn dọc/ngang, `KD`/`KU` nhấn/nhả phím (vk, scancode, extended).

## Giới hạn
- Phát lại **đúng thao tác**, nhưng nếu cửa sổ nằm chỗ khác hoặc ứng dụng tải chậm hơn lúc ghi thì kết quả có thể khác.
- Cần AutoHotkey v2 bản 64-bit (bản cài mặc định).
- Ứng dụng chạy quyền Administrator thì script cũng phải chạy bằng quyền Administrator.
- Dùng macro trong game online có thể vi phạm điều khoản của game.
