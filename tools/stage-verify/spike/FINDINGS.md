# P0 可行性实验结论（StageManager / 屏外停车）

- 实验人：verify-stage（task-2）
- 环境：Windows 11 build 26300，单显示器，AHK v2.0.19（`C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe`）
- 实验代码：`tools\stage-verify\spike\`（`spike.ahk` / `spike3.ahk` / `spike4.ahk` / `spike5.ahk` / `hookprobe3.ahk` / `helper.ahk` / `capture*.ps1` / `analyze*.ps1`）
- 证据：`spike.log`、`spike3.log`、`spike4.log`、`spike5.log`、`hookprobe2.log`、`hookprobe3.log`、`shots/`、`shots3/`、`shots4/`、`shots5/`（截图均为物理像素）
- 安全声明：实验只使用自建 Gui 窗口；唯一触碰的外部窗口是按“窗口列表 diff”识别出来的自建 Notepad 实例（用完即关）；No MsgBox；结束已销毁全部窗口并恢复前台。
- 仓库整理：`shots*/` 下的 PNG 原始截图（约 1.2 MB）与实验原始日志（含其他应用的窗口标题）未提交；本文保留全部结论数字，需要原始证据时重跑 `spike*.ahk` 即可重新生成。

> 标注约定：**【实测】** = 有日志/截图数字证据；**【推测】** = 由现象推断、尚未单独验证；**【已知限制】** = 结论的边界。

---

## 0. 关键结论速查

| # | 问题 | 结论 | 证据 |
|---|---|---|---|
| 1 | 屏外停车会不会被 Windows 夹回？ | **不会**。AHK Gui 与 Notepad 都能精确停在请求坐标 | spike.log EXP2a/EXP2b |
| 2 | 屏外窗口的 DWM 缩略图是否持续刷新？ | **不会**。冻结在最后一次“可见时的画面” | spike3.log / analysis3.txt |
| 3 | 有没有办法让卡片显示“当前帧”？ | **有：对源窗口做一次 PrintWindow 即可刷新一帧快照**（RedrawWindow/UpdateThumbnailProperties 无效） | spike5.log、shots5 |
| 4 | WS_EX_NOACTIVATE 卡片条能收到点击且不抢焦点？ | **能**。move/down/up 都收到，前台不变 | spike.log EXP4 |
| 5 | EVENT_SYSTEM_FOREGROUND 钩子可用？ | **可用**，但回调必须显式 `CallbackCreate(fn, "", 7)`；SKIPOWNPROCESS 只跳过“前台窗口属于本进程”的事件 | hookprobe2.log / hookprobe3.log |
| 6 | 屏外停车坐标/尺寸基准？ | 物理像素：virtual=0,0 3840x2160，`SysGet(76)+SysGet(78)+300 = 4140`；Gui 必须 `-DPIScale` | probe 系列 |

---

## 1. 环境基准（重要，纠正一处理解）

**【实测】** AHK 进程视角是 **物理像素 3840×2160，A_ScreenDPI=168（175% 缩放）**：

```
AHK=2.0.19  A_ScreenWidth=3840 A_ScreenHeight=2160 A_ScreenDPI=168
SysGet(76)=0 SysGet(77)=0 SysGet(78)=3840 SysGet(79)=2160
GetProcessDpiAwareness -> mode=1 (PROCESS_SYSTEM_DPI_AWARE)
```

- 之前任务书里的 “单显示器 2194×1234，100% DPI” 是 **DPI-unaware 进程**看到的虚拟化尺寸（3840/1.75≈2194，2160/1.75≈1234），不是物理分辨率。**实现里禁止把 2194 当作屏宽写死**，一律用 `SysGet(76/77/78/79)`。
- 屏外停车坐标实测用 `SysGet(76)+SysGet(78)+300 = 4140`（y 取 200）。
- **【实测】AHK v2 Gui 默认会被 DPI 缩放**：`Gui.Show("w460 h400")` 未加 `-DPIScale` 时 `GetClientRect` = **805×700**（×1.75）；加 `-DPIScale` 后 = 460×400。**卡片条/测试台必须 `+AlwaysOnTop -DPIScale`**，否则 Gui 尺寸、缩略图目标矩形、截图坐标全部对不上。（DWM 缩略图目标矩形是物理像素，不随 AHK 缩放。）

---

## 2. 屏外 WinMove 不被夹回【实测】

`spike.log`：

```
EXP2a AHK-Gui WinMove requested=4140,200 400x300 -> actual=4140,200 424x364 movedAsRequested=true visible=1 iconic=0
EXP2b Notepad  WinMove requested=4140,200 700x500 -> actual=4140,200 2518x1323 movedAsRequested=true visible=1 iconic=0
```

- AHK Gui：`WinGetPos` 精确等于请求值，`IsWindowVisible=1`、`IsIconic=0`。
- Notepad（新起实例，按窗口列表 diff 识别、按 hwnd 关闭）：同样精确保留请求坐标与尺寸，没有夹回。
- 结论：**“visible + normal + 屏外坐标” 的停车方式是可行的**，不需要 `ShowWindow(SW_HIDE)` 或最小化。

---

## 3. 缩略图实时性：冻结 + 刷新机制（本任务最重要的结论）

### 3.1 在屏内 → 缩略图持续更新【实测】

`analysis3.txt`（源窗口每秒变大号计数器 + 背景黑/深蓝交替；截取目标是**目标 Gui 内缩略图矩形 400×300 的屏幕区域**）：

```
DIFF T_on1 -> T_on2 [SELF onscreen control]: changedPct=94.27% => CHANGED
DIFF X_on1 -> X_on2 [ANIM external onscreen control]: changedPct=1.04% => CHANGED
DIFF N_on1 -> N_on2 [NOTEPAD onscreen control]: changedPct=5.05% => CHANGED
```
截图里能直接读出计数器数字随源窗口变化（`shots3/T_on1.png` vs `T_on2.png`）。

### 3.2 移到完全屏外 → 缩略图冻结在最后一帧【实测】

```
DIFF T_off1 -> T_off2 [SELF parked t1->t2]:  changedPct=0% => IDENTICAL
DIFF T_off2 -> T_off3:                      changedPct=0% => IDENTICAL
DIFF T_off3 -> T_off4:                      changedPct=0% => IDENTICAL
DIFF X_off1 -> X_off2 [ANIM external]:      changedPct=0% => IDENTICAL
DIFF X_off2 -> X_off3:                      changedPct=0% => IDENTICAL
DIFF N_off1 -> N_off2 [NOTEPAD]:            changedPct=0% => IDENTICAL
DIFF N_off2 -> N_off3:                      changedPct=0% => IDENTICAL
```

- 三种源都测了：本进程 Gui、**另一个进程**里的动画 Gui、真实应用 Notepad（`WM_SETTEXT` 改编辑框内容）。
- 冻结画面就是“窗口离开屏幕前最后一次被合成的帧”（`shots5/S5_off2.png` 停在计数器 0003）。
- 期间源窗口仍在收到 WM_PAINT（`spike3.log` P2: `paintDelta=5`，约 1 次/秒），**所以不是“应用停止绘制”，而是 DWM 不再更新屏外窗口的缩略图内容** → 属于 DWM 的省电/遮挡优化行为。**卡片不能宣传成“实时视频预览”。**

### 3.3 无效的“刷新”手段【实测，重要，纠正先前一条误判】

`spike4.log` / `analyze4.txt`（源已完全屏外，逐项尝试）：

```
DIFF Q1_off1 -> Q1_off2 [baseline]:                         0% IDENTICAL
DIFF Q1_off2 -> Q1b_1 [RedrawWindow+DwmUpdateThumbnail]:    0% IDENTICAL
DIFF ... Q1b_2 / Q1b_3 （重复 3 次）:                       0% IDENTICAL
DIFF Q1c_1 / Q1c_2 [缩略图 visible 关→开]:                  0% IDENTICAL
DIFF Q1d_1 [注销+重新 DwmRegisterThumbnail]:                0% IDENTICAL
DIFF Q1d_2 [重注册后再等 1.3s]:                             0% IDENTICAL
DIFF Q2_half1 / Q2_half2 [窗口一半在屏内]:                  0% IDENTICAL
DIFF Q3_off2..4 [本进程窗口成为前台，视频全屏失焦]:          0% IDENTICAL
```

- `RedrawWindow(hwnd,0,0, RDW_INVALIDATE|RDW_UPDATENOW|RDW_ALLCHILDREN)`（本进程或跨进程）**不能**让缩略图恢复刷新。
- `DwmUpdateThumbnailProperties` 重发、visible 关→开、注销+重注册、留 8px/1px 缝、只露一半、切换前台——**都无效**。
- **【已知限制 / 纠错】** 早先 `shots3` 里“第一次强制重绘后缩略图变了一帧”的 3.32% / 1.77% / 5.05% 变化，事后定位为**紧挨着那次采样之前执行了 PrintWindow 截图**（`spike3` 的 `WinShot(...)`），刷新由 PrintWindow 触发，**不是 RedrawWindow**。专门实验（spike4）里没有 PrintWindow 时 RedrawWindow 完全不生效。

### 3.4 有效机制：PrintWindow 刷新一帧快照【实测】

`spike5.log` + `shots5`（源已屏外、冻结在 0003；每次跨进程 `PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT=2)` 后再截图）：

```
冻结帧:            S5_off2.png       = 0003  （与 off1 完全相同）
第 1 次 PrintWindow 后: S5_pw1_after = 0007  ← 变成 PrintWindow 时刻的真实帧
1.3s 后:           S5_pw1_later = 0007  （再次冻结）
第 2 次 PrintWindow 后: S5_pw2_after = 0010  ← 又刷新
1.3s 后:           S5_pw2_later = 0010  （再次冻结）
```

- **对屏外源窗口做一次 PrintWindow（不同进程也可以），DWM 缩略图立即变成当前的“真实一帧”**，然后继续冻结，直到下一次 PrintWindow。
- 这就是“停车瞬间快照 / 悬停刷新快照”的**可行实现**。PrintWindow 一次的实际耗时未精确测量（本实验经 PowerShell 调用总耗时 ~330ms，其中大部分是进程启动；建议实现里用 DllCall 直调后实测，悬停节流 400ms 应该来得及）。

### 3.5 SW_HIDE / 最小化后的缩略图【实测 + 已知限制】

`shots3`（隐藏/最小化/恢复，源一直被停在屏外）：

- `WinHide` 后：缩略图**保留隐藏前最后一帧**（`H1_thumb` 仍是红色帧），不会变黑。
- `WinMinimize` 后：缩略图变成**空白/白块**（`M1_thumb` 均匀亮灰白，无内容）。
- `WinRestore` 后 3s 内：缩略图**仍是空白**（`R1_thumb`/`R2_thumb` 相同，重新 `DwmUpdateThumbnailProperties` 也无效）。
- 建议：**实现绝不能对停车窗口做 Hide/Minimize**；用户自己最小化某个已停车窗口时，卡片会变空白，可在窗口恢复后再 PrintWindow 刷新（或接受空白）。

---

## 4. WS_EX_NOACTIVATE 卡片条点击【实测：通过】

`spike.log` EXP4（`Gui("+AlwaysOnTop +E0x08000000 +E0x80 -DPIScale")`）：

```
EXP4 exstyle=0x8000188 hasNOACTIVATE=1 hasTOOLWINDOW=1
EXP4 click at 292,872 msg move=1 down=1 up=1
EXP4 fg before=657318 (Chrome) after=657318 (Chrome) unchanged=1
```

- 用真实鼠标注入点击：`WM_MOUSEMOVE` / `WM_LBUTTONDOWN` / `WM_LBUTTONUP` 全部收到（OnMessage 计数）。
- 点击前后 `GetForegroundWindow()` 完全不变 → **不抢焦点成立**。

---

## 5. EVENT_SYSTEM_FOREGROUND 钩子【实测】

### 5.1 回调必须显式 ParamCount=7

- `CallbackCreate(fn)`（不传 ParamCount）时回调**拿不到 7 个参数、静默不触发**：第一轮 `spike.log` EXP5 全是 `HOOKEV ... none`。改成 `CallbackCreate(fn, "", 7)` 后事件正常到达（与 impl-stage 复测结论一致）。
- 回调签名：`(hWinEventHook, event, hwnd, idObject, idChild, dwEventThread, dwmsEventTime)`。

### 5.2 flags = WINEVENT_OUTOFCONTEXT(0)（不加 SKIPOWNPROCESS）

`hookprobe2.log`：注册钩子后立刻 `SetForegroundWindow(本进程 Gui)`（调用返回 0=失败），仍收到：

```
event hwnd=<AHK_Probe2_Focus> ev=3 obj=0 child=0  dwmsEventTime=78366640
```
即：**即使 SetForegroundWindow 返回失败，也可能产生一条 ev=3 事件**，实现不能只看返回值。

### 5.3 flags = WINEVENT_OUTOFCONTEXT|SKIPOWNPROCESS(2)

`hookprobe3.log`（helpers 在装钩子之前就启动好，避免“钩子激活期间去 poll 窗口”把实验卡死）：

```
ACTION 1 SetForegroundWindow(external helper)  -> 事件 hwnd=helper ev=3 actionLatencyMs=0
ACTION 2 SetForegroundWindow(own focus Gui)     -> HOOKEV none（本进程窗口事件被跳过）
ACTION 3 click own focus Gui                    -> HOOKEV none
ACTION 4 external helper 自激活（go 文件触发）  -> 事件 hwnd=helper ev=3 actionLatencyMs=32
ACTION 5 SetForegroundWindow(external helper)   -> 事件 hwnd=Chrome(657318)（期间用户切了 Chrome 标签页，混入真实事件）
```

结论：
- **SKIPOWNPROCESS 的过滤依据是“新的前台窗口是否属于本进程”**，而不是“事件是否由本进程发起”。
- **本进程调用 `SetForegroundWindow(外部目标窗口)` 时，钩子仍会触发**（actionLatency 实测 0~32ms）→ **自触发抑制（suppression）是必须的**。
- 外部进程自激活事件送达约 **32ms**；失败/尝试性激活也可能产生事件（见 5.2）。
- 建议：引擎在 Stage_Activate 前记录“期望 hwnd + A_TickCount”，回调里对 300–500ms 内、且 hwnd 与期望一致的 event 直接忽略；普通后续前台变化正常处理。**不要用 1.5s 这么长**（会吞掉用户 0.5s 内的真实切换），300–500ms 足够覆盖实测最大送达延迟。

> 已知限制：第一轮 EXP5 与 impl-stage 的 self-test 并发（“Stage Selftest 3” 抢前台），该轮结果作废；5.2/5.3 已重跑。5.3 后半段用户正在 Chrome 里点标签页（窗口标题从“新标签页”变“GitHub”），ACTION 5 的 hwnd=Chrome 事件是用户真实操作，不影响前面几条的判定。

---

## 6. 对实现（task-1）的直接建议

1. **坐标**：停车 `x = SysGet(76)+SysGet(78)+margin`（本机 4140），不要写死 2194；尺寸用当前窗口实际尺寸（`WinGetPos`），不要用 Show 的逻辑尺寸。
2. **Gui**：卡片条 `+AlwaysOnTop -Caption +ToolWindow -DPIScale +E0x08000000 +E0x80`；DWM 缩略图目标矩形用物理像素（`DwmUpdateThumbnailProperties` 的 rcDestination）。
3. **产品定位**：卡片 = “停车瞬间/悬停刷新时刻的真实帧快照”。**文档/注释不要写 live/实时**（DWM 对屏外窗口不刷新）。
4. **停车刷新**：`Stage_RedrawOnPark` 的默认实现建议改为 **对源窗口做一次跨进程 `PrintWindow(hwnd, hdc, 2)`**（比 RedrawWindow 有效；RedrawWindow 实测完全无效）。若实现坚持用 RedrawWindow，则停车卡片会显示“离开屏幕前最后一帧”，通常是几十~几百 ms 前的画面，可接受但不如 PrintWindow。
5. **悬停刷新**：`Stage_ThumbHoverRedrawMs` 的建议实现也是 **PrintWindow**（每次刷新一帧），400ms 节流可行（需实测单次 PrintWindow 耗时；本实验 PS 方式 330ms 含进程启动，AHK DllCall 应远小于此）。`DwmUpdateThumbnailProperties` 不需要重发。
6. **ParkVisiblePx 保持 0**：8px/1px 细缝、甚至半个窗口在屏内都实测无效（仍冻结），留缝徒增视觉瑕疵。
7. **禁止 Hide/Minimize**：对停车窗口不要 SW_HIDE/最小化（缩略图会空白且恢复后不自愈）；用户自己最小化的窗口，卡片空白属已知限制。
8. **钩子**：`CallbackCreate(fn, "", 7)`；自触发抑制 300–500ms + 记录期望 hwnd；失败/尝试性激活也可能产生事件，需容忍。
9. **DPI**：所有自绘 Gui 加 `-DPIScale`，否则在本机 175% 缩放下尺寸会 ×1.75。

---

## 7. 证据文件索引

| 文件 | 内容 |
|---|---|
| `spike.log` | EXP1 初版 + EXP2a/2b + EXP3 + EXP4 + EXP5 初版（含 CallbackCreate 缺 ParamCount 的失败） |
| `spike3.log`、`shots3/`、`analyze3.ps1` 输出 | EXP1b：在屏/屏外/强制重绘/细缝/外部动画源/Notepad 的缩略图对比 |
| `spike4.log`、`shots4/` | EXP1c：RedrawWindow、visible 开关、重注册、半可见、前台切换等缓解手段（全部无效） |
| `spike5.log`、`shots5/` | EXP1d：PrintWindow 刷新一帧快照（有效，0003→0007→0010） |
| `hookprobe2.log` | flags=0 钩子 + 本进程 Gui SetForegroundWindow（收到 ev=3） |
| `hookprobe3.log` | flags=2：本进程窗口事件被跳过、本进程调 SetForegroundWindow(外部) 仍触发、外部自激活 ~32ms |
| `shots/Target*.png`、`shots3/T_on_target.png`、`shots5/*` | 关键视觉证据（目标 Gui 内缩略图、冻结与刷新对比） |


