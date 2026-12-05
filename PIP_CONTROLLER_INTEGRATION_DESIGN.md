# 把画中画控制器内置到 PiliNara：设计方案

> 状态：设计稿，待专业评审  
> 目标平台：Windows 10/11 x64  
> 相关项目：
> - PiliNara（Flutter Windows 应用，本仓库 `tiygu/PiliNara-Custom`，上游 `Starfallan/PiliNara`）
> - PiliNara PiP Controller（现有 C/ Win32 独立程序，本机 `PiliNara画中画控制器` 仓库）

---

## 0. 给不熟悉这两个项目的评审者

### 0.1 PiliNara 是什么

PiliNara 是一个 Flutter 编写的 Windows 桌面 B 站客户端（基于 PiliPlus）。关键点：

- UI 是 Flutter；Windows 外壳是标准的 Flutter Windows runner（`windows/runner/`）。
- 播放器基于 `media_kit`，底层是 libmpv（`libmpv-2.dll`）。
- Dart 侧的播放器控制器是 `lib/plugin/pl_player/controller.dart` 里的 `PlPlayerController`，它拥有：
  - `play()` / `pause()`
  - `seekTo(Duration)`
  - `setPlaybackSpeed(double)`
  - `playerStatus`、`position`、`videoPlayerController`
- 桌面画中画（Desktop PiP）由 `PlPlayerController.enterDesktopPip()` / `exitDesktopPip()` 实现：把主窗口缩小到短边 280、置顶、去掉标题栏；`isDesktopPip` 是权威状态。
- 窗口由 `lib/utils/desktop/window_controller.dart` 管理；托盘由 `lib/utils/desktop/tray_controller.dart` 管理；设置存储是 Hive（`GStorage.setting`）。

### 0.2 现有画中画控制器是什么

它是一个独立的 Win32 托盘程序（`src/pipctl.c`）+ 一个注入到 PiliNara 进程的 DLL（`dll/pipctl_dll.c`）。它做这些事：

1. 用 `WH_KEYBOARD_LL` 安装全局低级键盘钩子。
2. 只在 PiliNara 处于画中画、且前台进程符合条件时响应快捷键。
3. 通过注入 `pipctl_core.dll` 捕获 PiliNara 内部的 `mpv_handle`，用 `WM_COPYDATA` 发 `pause`/`play`/`seek`/`speed` 等命令。
4. 注入/命令不可用时，退化为模拟鼠标键盘（兼容模式）。
5. 在非前台时给 PiP 窗口加 `WS_EX_TRANSPARENT | WS_EX_LAYERED`，让鼠标点击穿透到下面的游戏；用窗口属性记录自己加了哪些 bit。
6. 用 `ShowWindow(SW_MINIMIZE)` / `ShowWindow(SW_SHOWNOACTIVATE)` 做最小化/恢复，不抢焦点。
7. 自己维护 `config.ini`、自己的托盘图标和设置窗口。

它之所以存在，是因为 PiliNara 本身没有“全局快捷键控制画中画”的功能；独立程序可以在 PiliNara 不前台时截获按键。

### 0.3 为什么要内置

内置后：

- 不再需要第二个 exe、第二个托盘、第二份配置。
- 不再需要 DLL 注入、`WM_COPYDATA`、窗口标题当响应通道、stale handle 防护。
- 不再需要“兼容模式”的鼠标/键盘模拟（应用自己就有播放器）。
- 不会因为跨进程/注入被杀毒软件误报。
- 设置、快捷键、状态可以和 PiliNara 的设置/托盘统一。
- 唯一必须保留的原生能力是：**全局键盘钩子**、**前台进程判断**、**窗口样式/最小化恢复**。这些可以做成一个很小的进程内原生模块。

---

## 1. 目标与非目标

### 目标

- PiliNara 内新增一个“画中画控制器”总开关。
- 开启后，在桌面画中画模式下，使用可配置的全局快捷键控制播放/暂停/快进/快退/长按倍速/最小化恢复/临时解除鼠标穿透。
- 设置页、托盘菜单、状态展示全部内置。
- 关闭总开关时：卸载全局钩子、清除鼠标穿透、恢复窗口样式，不拦截任何按键。
- 默认不启用；首次启用时给出明确说明（全局键盘钩子）。
- 不改变 PiliNara 现有播放器/画中画/托盘行为；关闭控制器时行为与现在一致。

### 非目标

- 不把现有 C 控制器原样嵌入（不保留注入 DLL、不保留兼容模式）。
- 不支持 Linux/macOS（当前控制器就是 Windows-only；设置项在非 Windows 隐藏）。
- 不实现“任意窗口的通用宏/按键重映射”；只服务 PiliNara 画中画。
- 不改变 PiliNara 的 B 站播放/取流逻辑。

---

## 2. 方案选择

| 方案 | 做法 | 优点 | 缺点 | 结论 |
|---|---|---|---|---|
| A. 应用内原生模块 | Flutter runner 内 C++ 全局钩子 + MethodChannel；播放器用 Dart API | 无注入、无第二进程、最干净；可直接访问播放器和窗口 | 需要写少量 C++；全局钩子要处理线程 | **推荐** |
| B. 把现有控制器打包/随应用启动 | PiliNara 启动时拉起 `pipctl.exe` | 改动最小 | 仍是独立进程/托盘/注入 DLL；杀毒误报；配置分裂 | 不推荐 |
| C. 纯 Dart 全局快捷键 | 用 Flutter 插件/`RegisterHotKey` | 纯 Dart | `RegisterHotKey` 没有 key-up，无法做长按倍速；全局/焦点限制多 | 不够 |
| D. FFI 调用现成 DLL | 把控制器做成 DLL 由 Dart FFI 调 | 无需 MethodChannel | 仍需自己管理钩子线程/窗口；FFI 生命周期更复杂 | 可行但没必要 |

**结论：方案 A。** 原生层只做操作系统相关的事，播放器动作全部走 Dart 的 `PlPlayerController`。

---

## 3. 总体架构

```
┌─────────────────────────────────────────────────────────────┐
│ PiliNara 进程                                                │
│                                                             │
│  Flutter/Dart UI                                             │
│  ├─ 设置页 / 托盘菜单                                        │
│  ├─ PipControllerService（状态、配置、动作分发）             │
│  └─ PlPlayerController（play/pause/seek/speed）              │
│            ▲                                                 │
│            │ MethodChannel "pilinara/pip_controller"         │
│            ▼                                                 │
│  Windows runner 原生层（C++）                                │
│  ├─ PipController：配置、状态、窗口样式、最小化/恢复         │
│  ├─ HotkeyThread：WH_KEYBOARD_LL + 消息循环 + 长按定时器     │
│  └─ Foreground 查询 / SetWinEventHook                        │
│                                                             │
│  HWND（PiliNara 主窗口，同时也是 PiP 窗口）                  │
└─────────────────────────────────────────────────────────────┘
```

职责边界：

- **Dart**：配置持久化、UI、播放器动作、PiP 状态、托盘同步。
- **原生**：全局钩子、按键匹配、前台进程/PiP/最小化 gating、长按计时、窗口透明样式、最小化/恢复。
- **绝不**：原生层不直接调用 libmpv；Dart 层不直接装全局钩子。

---

## 4. 详细设计

### 4.1 状态模型

Dart 侧：

```dart
enum PipAction { toggle, pause, play, back, forward, minimize, unlock }

class HotkeyCombo {
  final int modifiers; // Ctrl/Alt/Shift/Win bitmask
  final int vk;        // Windows virtual-key code
  final String label;  // "Ctrl+Alt+Backtick"
}

class PipControllerConfig {
  bool enabled;                       // 总开关
  Map<PipAction, HotkeyCombo?> hotkeys;
  int longPressMs;                    // 默认 280
  double stepSeconds;                 // 默认 3.0
  double longPressSpeed;              // 默认 2.0
  String foregroundProcess;           // 空=不限制；支持逗号分隔、.exe 可省略
  bool mousePassthrough;              // 默认 true
}
```

原生侧只保存一份不可变快照：

```cpp
struct HotkeyBinding { UINT mods; UINT vk; };
struct PipConfig {
  bool enabled;
  bool pipMode;
  bool mousePassthrough;
  bool captureMode;
  std::array<HotkeyBinding, 7> hotkeys;
  int longPressMs;
  std::wstring foregroundFilter;
};
```

用 `std::shared_ptr<const PipConfig>` + 原子 load/store 更新；钩子回调只读快照，不加锁。

### 4.2 启用/禁用

- 默认 **关闭**。首次打开设置页显示说明：
  > 启用后会安装一个全局键盘钩子，仅用于匹配下面配置的画中画快捷键；不会记录或上传任何按键内容。
- 开启：
  1. Dart 保存 `pipControllerEnabled=true`。
  2. `MethodChannel.setEnabled(true)`。
  3. 原生启动 `HotkeyThread`，安装钩子；失败则回传错误，Dart 把开关回滚为关闭并提示。
  4. 原生返回 `{hookInstalled:true}`。
- 关闭：
  1. `setEnabled(false)`。
  2. 原生卸载钩子、停止线程、清除穿透、恢复窗口样式。
  3. 不拦截任何按键。
- 应用退出/崩溃：`OnDestroy` 调 `PipController::Dispose()`，卸载钩子并清理样式；窗口销毁后样式自然消失。
- 单实例：应用本身已有单实例逻辑；不需要额外 mutex。若旧外部控制器还在运行，用命名 mutex 让它退出（见 4.13）。

### 4.3 快捷键与默认值

沿用现有 `config.ini` 的默认（以用户当前配置为准）：

| 动作 | 默认键 |
|---|---|
| 播放/暂停切换 | `Backtick`（`） |
| 暂停 | 空 |
| 播放 | 空 |
| 后退 3 秒 | `Left` |
| 前进 3 秒（长按=倍速） | `Right` |
| 最小化/恢复画中画 | `RightBracket`（`]`） |
| 临时解除鼠标穿透 20 秒 | `LeftBracket`（`[`） |

支持：

- 修饰键：Ctrl / Alt / Shift / Win。
- 主键：A-Z、0-9、F1-F24、方向键、Backtick、左右方括号、Space、Enter、Tab、Insert、Delete、Home/End/PageUp/PageDown、小键盘、媒体键。
- `Delete` 清除绑定；空绑定合法。
- 重复组合自动清除后出现的那个（与现有控制器一致）。
- 捕获时用原生 capture mode，避免按到已配置的快捷键时触发动作。

### 4.4 原生钩子线程（关键）

不要在 Flutter 平台线程里装钩子。Flutter UI 卡顿会拖慢钩子回调，Windows 可能静默移除低级钩子。

- 创建独立 `std::thread`：
  1. `RegisterClass` + `CreateWindowEx(..., HWND_MESSAGE, ...)` 建一个 message-only 窗口。
  2. 在该线程 `SetWindowsHookEx(WH_KEYBOARD_LL, HookProc, GetModuleHandle(nullptr), 0)`。
  3. `GetMessage` 循环，处理 `WM_TIMER`（长按）、`WM_APP_PIP_*`（内部命令）、`WM_QUIT`（退出）。
  4. 关闭时 `UnhookWindowsHookEx` + `PostThreadMessage(WM_QUIT)` + `join`。
- 钩子回调只做：
  - `nCode == HC_ACTION`；
  - 忽略 `LLKHF_INJECTED`；
  - 匹配 7 个快捷键（数组很小）；
  - 匹配后再做 PiP/前台/图标化 gating；
  - 更新按键状态、启动/停止长按定时器；
  - `PostMessage` 给平台线程或直接 `CallNextHookEx`。
- 不在钩子里做：文件 IO、日志、网络、Dart 调用、`OpenProcess` 的阻塞等待（可缓存）。
- 回调目标 < 1 ms；只有匹配的键才查询前台进程，并缓存 250 ms。

### 4.5 按键匹配与 gating 状态机

对每个 `WM_KEYDOWN`：

1. 如果是 `captureMode`：处理捕获（Esc 取消、Delete 清除、否则组合），吞掉，结束。
2. 修饰键本身不算动作。
3. 找 `vk + mods` 匹配的 action；没有则 `CallNextHookEx`。
4. 自动重复（该 action 已 down）直接吞掉。
5. gating（按现有控制器语义）：
   - `!enabled` → 放行；
   - `!pipMode` → 放行；
   - `IsIconic(hwnd)` 且 action 不是 minimize → 放行；
   - 自己是前台进程（`GetForegroundWindow` 的 PID == 本进程）→ 放行，让 PiliNara 自己的 P/Space/方向键逻辑工作；
   - 前台进程不匹配 `foregroundProcess`（且不是“最小化恢复”豁免）→ 放行；
   - 通过 → 吞掉按键并执行。
6. 动作：
   - `toggle/pause/play/back/minimize/unlock`：keydown 立即发 `onAction(action)`。
   - `forward`：keydown 启动 `longPressMs` 定时器；定时器到 → `onSpeedStart()`；keyup：
     - 已 long → `onSpeedEnd()`；
     - 未 long → `onSeekForward(stepSeconds)`。
   - keyup 用 VK 匹配（不要求修饰键仍按着），所以先松 Ctrl 也能恢复速度。
7. 未匹配的键一律 `CallNextHookEx`，绝不吞。

`foregroundProcess` 匹配：

- 取前台窗口 PID → `QueryFullProcessImageNameW` → basename；
- 大小写不敏感；`.exe` 可省略；
- 支持逗号分隔多个；空 = 任意；
- 结果缓存 250 ms；缓存过期后重新查。

### 4.6 长按倍速

不能直接用现有手势的 `longPressStatus`/`speedLocked`，避免和 Flutter 手势状态冲突。给 `PlPlayerController` 增加两个专用方法：

```dart
Future<void> beginGlobalSpeedBoost(double targetSpeed);
Future<void> endGlobalSpeedBoost();
```

语义（与现有控制器一致）：

- 记录当前速度 `_speedBeforeGlobalBoost`；
- 目标速度 `max(currentSpeed, targetSpeed)`，绝不低于当前速度；
- 暂停状态不加速；
- 结束时恢复 `_speedBeforeGlobalBoost`；
- 重复 begin 幂等；
- 切换视频/退出 PiP/关闭控制器时强制 end，避免速度卡在 2x。

### 4.7 播放器动作映射

Dart 的 `PipControllerService` 收到原生事件后：

| 原生事件 | Dart 动作 |
|---|---|
| `toggle` | `playerStatus.isPlaying ? pause() : play()` |
| `pause` | `pause()` |
| `play` | `play()` |
| `back` | `seekTo(position - step)`，clamp 到 0 |
| `forward`（短按） | `seekTo(position + step)`，clamp 到 duration |
| `speedStart` | `beginGlobalSpeedBoost(longPressSpeed)` |
| `speedEnd` | `endGlobalSpeedBoost()` |
| `minimize` | 原生 `ToggleMinimizeNoActivate()` |
| `unlock` | 原生 `SuspendPassthrough(20s)` |

只有存在 `PlPlayerController.instance` 且 `isDesktopPip` 时才动作；否则忽略。播放器动作是异步的，原生不等待返回。

### 4.8 PiP 状态同步

- `PlPlayerController.enterDesktopPip()` 成功后调用 `PipControllerService.setPipMode(true)`。
- `exitDesktopPip()` 调用 `setPipMode(false)`。
- 应用启动时同步当前 `isDesktopPip`（通常 false）。
- 原生缓存 `pipMode`，钩子 gating 直接读；不再用 `WM_GETMINMAXINFO` 猜。
- 如果 PiP 窗口被最小化，`pipMode` 仍为 true；原生用 `IsIconic` 限制只有 minimize/restore 动作。

### 4.9 鼠标穿透

条件：

```
enabled && pipMode && mousePassthrough && !ownProcessForeground && !suspended
```

应用：

- `SetWindowLongPtr(hwnd, GWL_EXSTYLE, ex | WS_EX_TRANSPARENT | WS_EX_LAYERED)`
- `SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA)`

取消：

- 只移除 `WS_EX_TRANSPARENT`；**保留 `WS_EX_LAYERED`**，避免和 PiliNara 的窗口 opacity（隐藏到托盘时的 0 透明度 workaround）互相破坏。
- 恢复 alpha=255。

更新时机：

- `WindowController` 的 focus/blur 事件；
- PiP 进入/退出；
- 控制器开关；
- 前台程序变化：`SetWinEventHook(EVENT_SYSTEM_FOREGROUND)`；失败则 1 秒定时器兜底；
- 最小化/恢复；
- 20 秒临时解锁到期。

清理：

- 关闭控制器、退出 PiP、应用退出、`OnDestroy` 时一定移除 `WS_EX_TRANSPARENT`。
- 不再需要窗口属性/bitmask 记录（窗口属于自己进程），但仍建议用一个 `bool passThroughApplied` 防重复。

### 4.10 最小化/恢复（不抢焦点）

原生方法：

```cpp
void ToggleMinimizeNoActivate(HWND hwnd) {
  if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
  } else {
    ShowWindow(hwnd, SW_MINIMIZE);
  }
}
```

补充：

- 如果窗口是隐藏到托盘（不可见）而不是最小化：`ShowWindow(hwnd, SW_SHOWNOACTIVATE)` + `SetLayeredWindowAttributes(...,255)`；不要 `SetForegroundWindow`。
- 恢复后重新计算一次穿透（前台可能是游戏）。
- 绝不做 `SetForegroundWindow` / `SW_RESTORE`（会激活窗口，导致独占全屏游戏最小化）。

### 4.11 托盘

复用现有 `lib/utils/desktop/tray_controller.dart`，在右键菜单增加：

- `画中画控制器：开/关`（点击切换；如果 tray_manager 支持 checkbox 就用 checkbox，否则动态 label）
- `画中画控制器设置…`（打开设置页）
- 分隔线
- 现有 `显示窗口`
- 现有 `退出 PiliNara`

要求：

- 菜单项和设置页开关双向同步（`PipControllerService` 暴露 `ValueListenable<bool>`）。
- 切换后重建菜单或更新 item 状态。
- 托盘图标本身保持现有行为：左键显示/隐藏，右键菜单。

### 4.12 设置页

位置建议：`设置 → 播放器 → 画中画控制器`（桌面端才显示），或 `设置 → 其他设置` 里一个入口。建议独立页面，因为控件较多。

页面结构：

```
画中画控制器
[总开关] 启用画中画控制器
说明：启用后会安装全局键盘钩子，仅在画中画模式下匹配下面快捷键；不记录按键内容。

状态
  钩子：已安装 / 未安装 / 安装失败
  画中画：是 / 否
  当前前台：chrome.exe

快捷键
  播放/暂停切换      [Backtick]  [清除]
  暂停              [未设置]    [清除]
  播放              [未设置]    [清除]
  后退 3 秒          [Left]      [清除]
  前进 3 秒/长按倍速  [Right]     [清除]
  最小化/恢复        [RightBracket] [清除]
  临时解除鼠标穿透    [LeftBracket]  [清除]
  [恢复默认]

行为
  长按阈值          [280 ms] 滑块 100–2000
  前进/后退步长      [3.0 s] 滑块 1–30
  长按倍速          [2.0x] 滑块 1.0–5.0
  前台进程限制       [________________] （留空=不限制；逗号分隔；.exe 可省略）
  [x] 画中画失焦时鼠标穿透
  [从旧控制器导入 config.ini]
```

交互：

- 总开关立即生效；失败回滚并 toast。
- 快捷键按钮进入捕获态；Esc 取消、Delete 清除；重复组合自动清掉另一个。
- 所有选项即时保存（debounce 300ms），不需要“保存”按钮。
- 非 Windows 隐藏整个入口/页面。
- 提供“恢复默认”只重置本页配置，不重置其他播放器设置。

### 4.13 存储与迁移

新增 `SettingBoxKey`（`lib/utils/storage_key.dart`）：

```dart
pipControllerEnabled
pipControllerHotkeys        // Map<String,String> 或 JSON
pipControllerLongPressMs
pipControllerStep
pipControllerLongSpeed
pipControllerForeground
pipControllerMousePassthrough
pipControllerConsentShown
```

`Pref` 增加 getter/setter（`lib/utils/storage_pref.dart`），读取时 clamp/校验；损坏值回退默认。

迁移：

- 首次打开设置页提供“从旧控制器导入”：
  - 用 `file_picker` 选旧 `config.ini`；
  - 解析 `[hotkeys]` 和 `[options]`；
  - 映射到新配置；导入前预览；重复键按新规则处理。
- 不自动扫描旧目录，避免隐私/路径问题。
- 旧外部控制器如果还在运行：
  - 内置控制器启用时创建命名 mutex `Local\\PiliNara.PipController.InApp`；
  - 外部控制器启动时检查该 mutex，存在则提示“已由 PiliNara 内置控制器接管”并退出；
  - 或者直接停止分发外部控制器。

### 4.14 MethodChannel 契约

Channel：`pilinara/pip_controller`

Dart → native（`invokeMethod`）：

| 方法 | 参数 | 返回 | 说明 |
|---|---|---|---|
| `setEnabled` | `bool` | `bool` | 安装/卸载钩子 |
| `configure` | `Map` | `bool` | 热键、步长、长按、倍速、前台过滤、穿透 |
| `setPipMode` | `bool` | `void` | 同步 `isDesktopPip` |
| `setCaptureMode` | `bool` | `void` | 设置页捕获快捷键时禁止动作 |
| `minimize` | - | `bool` | 切换最小化/恢复，不抢焦点 |
| `suspendPassthrough` | `int ms` | `void` | 临时解除穿透 |
| `getStatus` | - | `Map` | `{hookInstalled, enabled, pipMode, foreground, passthrough, lastError}` |
| `dispose` | - | `void` | 退出清理 |

Native → Dart（`invokeMethod`）：

| 方法 | 参数 | 说明 |
|---|---|---|
| `onAction` | `{action: string}` | toggle/pause/play/back/minimize/unlock |
| `onSeek` | `{deltaSeconds: double}` | 短按前进 |
| `onSpeedStart` | `{speed: double}` | 长按倍速开始 |
| `onSpeedEnd` | - | 长按结束 |
| `onCapture` | `{combo: string}` | 捕获到快捷键 |
| `onCaptureCancelled` | - | Esc 取消 |
| `onStatus` | `Map` | 钩子/前台/错误变化 |
| `onError` | `{message: string}` | 钩子安装失败等 |

线程规则：

- `MethodChannel` 只在平台线程创建/调用。
- 钩子线程 → `PostMessage(hwnd, WM_APP_PIP_EVENT, ...)` → `FlutterWindow::MessageHandler` → `PipController::OnNativeEvent` → `channel->InvokeMethod`。
- 原生不等待 Dart 返回；动作失败由 Dart 自己 toast/日志。

### 4.15 原生代码落点

推荐放在 runner 内，而不是单独插件：

- 新文件：`windows/runner/pip_controller.h`、`windows/runner/pip_controller.cpp`
- 修改 `windows/runner/CMakeLists.txt`：把 `pip_controller.cpp` 加进 `add_executable`；链接 `user32.lib`。
- 修改 `windows/runner/flutter_window.cpp`：
  - `OnCreate()` 里创建 `PipController`，传入 `GetHandle()` 和 `flutter_controller_->engine()->messenger()`；
  - `MessageHandler` 处理 `WM_APP_PIP_*`；
  - `OnDestroy()` 调 `Dispose()`。
- 修改 `windows/runner/flutter_window.h`：持有 `std::unique_ptr<PipController>`。

为什么不用插件：

- 需要直接拿顶层 HWND；
- 钩子生命周期与窗口一致；
- 少一层插件注册/CMake 样板；
- 以后要拆成插件也容易。

### 4.16 初始化顺序

现有 `lib/pages/main/view.dart` 的 `initState`：

1. `WindowController.instance.init()`
2. `TrayController.instance.init()`

新增：

3. `PipControllerService.instance.init()`：
   - 读配置；
   - 创建 MethodChannel；
   - 若 `enabled`，`setEnabled(true)`；
   - 监听 `onAction` 等事件；
   - 注册 `WindowController` focus/blur 回调；
   - 同步 `pipMode`。

退出：

- `WindowController.onClose()` 前调用 `PipControllerService.instance.dispose()`（或原生 `OnDestroy` 兜底），确保钩子和穿透清理。
- `PlPlayerController.dispose()` 时调用 `endGlobalSpeedBoost()`，防止速度残留。

### 4.17 与现有 Flutter 快捷键的关系

PiliNara 自身有 P/Space/方向键/长按方向键等快捷键（`player_focus.dart`）。规则：

- 控制器启用且 PiP、前台是游戏：钩子匹配到配置键就吞掉，Flutter 不会收到；这是期望行为。
- 控制器启用但 PiliNara 自己是前台：钩子放行，Flutter 自己的快捷键照常工作。
- 控制器关闭：钩子不存在，全部走 Flutter。
- 设置页捕获快捷键时：原生 capture mode 吞掉，避免误触。
- 如果用户把控制器快捷键设成 P/Space/方向键，在 PiP+游戏前台时 Flutter 收不到；设置页给警告。

---

## 5. 文件级改动清单

### 新增

```
windows/runner/pip_controller.h
windows/runner/pip_controller.cpp
lib/services/pip_controller/pip_controller_service.dart
lib/services/pip_controller/pip_controller_config.dart
lib/services/pip_controller/pip_hotkey.dart          // 解析/格式化/冲突检测
lib/pages/setting/pages/pip_controller_setting.dart   // 设置页
lib/pages/setting/models/pip_controller_settings.dart // 入口 model
```

### 修改

```
windows/runner/CMakeLists.txt                 // 加源文件、user32
windows/runner/flutter_window.h               // 持有 PipController
windows/runner/flutter_window.cpp             // 创建/销毁/消息路由
lib/main.dart 或 lib/pages/main/view.dart     // 初始化/销毁 service
lib/plugin/pl_player/controller.dart          // enter/exit PiP 同步；begin/endGlobalSpeedBoost
lib/utils/desktop/window_controller.dart      // focus/blur、最小化/恢复辅助
lib/utils/desktop/tray_controller.dart        // 托盘菜单项
lib/utils/storage_key.dart                    // 新 key
lib/utils/storage_pref.dart                   // getter/setter
lib/pages/setting/models/extra_settings.dart  // 设置入口（或 play_settings.dart）
lib/theme/...（可选）                          // 页面样式复用现有组件
```

### 移除/停止分发

```
dist/pipctl_core.dll          // 不再需要
PiliNaraPiPController.exe     // 不再随 PiliNara 分发
config.ini                    // 旧控制器配置；可选导入
```

旧控制器仓库可以保留为历史参考，但发布包不再包含。

---

## 6. 构建、打包、CI

- 原生代码编进 `pilinara.exe`，不新增 DLL；`flutter build windows` 自动编译。
- `windows/runner/CMakeLists.txt` 加：
  - `"pip_controller.cpp"`
  - `target_link_libraries(... PRIVATE "user32.lib")`（若 Flutter 已带 user32，显式写更稳）
- GitHub Actions `win_x64.yml` 不需要改；现有 Flutter/VS/CMake 工具链足够。
- 发布包不再包含 `pipctl_core.dll`。
- 代码签名：全局钩子可能触发 SmartScreen/杀软，签名能降低误报；不是功能必需。
- 可加 `flutter analyze` / `flutter test` 到 CI 作为质量门禁（可选）。
- 原生代码只在 Windows 编译；CMake runner 本来就是 Windows-only。

---

## 7. 安全、隐私、合规

- 全局钩子只读取键码/修饰键，用于匹配配置；不记录文本、不写日志、不上传。
- 总开关关闭时钩子被卸载，不是“装好但不响应”。
- 忽略 `LLKHF_INJECTED`，避免和自动化工具互相触发。
- 首次启用需要用户明确确认；设置页常驻说明。
- 不需要管理员权限；如果前台游戏以管理员运行，而 PiliNara 不是，Windows UIPI 可能让钩子收不到/不能吞键；需要在文档中说明。
- 不注入其他进程，不读写其他进程内存；前台进程只查 exe 名。
- 旧外部控制器的 DLL 注入被彻底移除，降低杀软误报。
- 单实例：应用本身已有；内置控制器不需要额外 mutex。旧控制器用命名 mutex 避免双钩子。
- 日志：只在错误/状态变化时记录，不在钩子热路径打印。

---

## 8. 测试计划

### 8.1 单元测试（Dart）

- 快捷键解析/格式化：`Ctrl+Alt+Backtick`、`F24`、方向键、空值、非法值。
- 重复检测：后设置者清除前者。
- 配置 clamp：长按 50–2000ms、步长 0.1–60s、倍速 1–5x、空/多前台进程。
- 迁移：旧 `config.ini` → 新配置。

### 8.2 原生/手工测试

1. 总开关关：钩子未安装；所有按键不拦截；状态正确。
2. 总开关开：钩子安装成功；安装失败时开关回滚 + 错误提示。
3. PiP 关：在记事本里按配置键，按键正常输入。
4. PiP 开 + PiliNara 前台：配置键不被吞，Flutter 自身快捷键正常。
5. PiP 开 + 游戏前台 + 过滤为空：所有动作生效。
6. PiP 开 + 游戏前台 + 过滤不匹配：全部放行。
7. PiP 最小化：只有“最小化/恢复”生效，其他放行；恢复不抢焦点、游戏不最小化。
8. toggle/pause/play：状态正确，无双重触发。
9. 后退/前进：步长正确，clamp 到 0/duration。
10. 长按前进：280ms 后 2x；松手恢复原速度；原速度 3x 时不会被降到 2x；先松 Ctrl 再松主键也能恢复；自动重复不重复触发。
11. 切换视频/退出 PiP/关闭控制器：速度恢复，不残留。
12. 鼠标穿透：点击落到游戏；hover 不激活 PiliNara；解锁键 20s 后可点击；到期自动恢复；关闭控制器/退出 PiP/退出应用清除样式。
13. 托盘：菜单开关与设置页同步；显示窗口/退出正常。
14. 设置：捕获、Esc、Delete、空绑定、重复、恢复默认、导入旧配置、持久化。
15. 生命周期：关闭到托盘、重新打开、退出、崩溃（进程被杀）后重启无残留样式/钩子。
16. 多显示器/DPI：PiP 恢复尺寸/位置正常；穿透正常。
17. 远程桌面/锁屏：钩子行为可接受；恢复后状态正确。
18. 性能：钩子回调 <1ms；按键无输入延迟；空闲 CPU 无明显增加。
19. 管理员权限游戏：记录 UIPI 限制行为。
20. 与 Flutter 自带快捷键冲突：设置页警告；PiP+游戏前台时按配置吞键，不双重动作。

### 8.3 回归

- 关闭控制器时，PiliNara 的画中画、托盘、窗口恢复、播放器快捷键与改动前一致。
- 鼠标穿透关闭时，PiP 窗口可正常点击。
- 窗口隐藏/显示 opacity workaround 不受穿透样式影响。

---

## 9. 分阶段实施

| 阶段 | 内容 | 可验收 |
|---|---|---|
| 0 | 设计评审、威胁模型、接口冻结 | 本文档通过 |
| 1 | 原生 `PipController` 骨架、钩子线程、MethodChannel、总开关 | 开关能安装/卸载钩子，状态正确 |
| 2 | 快捷键匹配、gating、toggle/pause/play/seek | PiP+游戏前台可控，其他场景放行 |
| 3 | 长按倍速、最小化/恢复、鼠标穿透/解锁 | 现有控制器核心体验等价 |
| 4 | 设置页、托盘、存储、旧配置导入 | 无 config.ini 也能完整配置 |
| 5 | 移除外部控制器/DLL、打包、CI、回归 | 发布包只有一个 exe，无注入 |

建议每个阶段都保留 feature flag；阶段 1-3 可以先不加 UI，用隐藏开关测试。

---

## 10. 风险与开放问题

### 风险

- **低级钩子被 Windows 移除**：回调超时会被静默移除；用独立线程 + 快回调 + 状态心跳/重装。
- **杀软误报**：即使不注入，全局键盘钩子仍可能触发启发式；签名 + 说明 + 默认关闭可缓解。
- **`WS_EX_LAYERED` 与窗口 opacity 冲突**：只移除 `WS_EX_TRANSPARENT`，保留 layered；重点回归隐藏到托盘/恢复。
- **UIPI/管理员游戏**：非管理员进程可能无法拦截管理员前台应用的按键；文档说明。
- **双控制器**：旧外部控制器如果还在运行，会双钩子；用命名 mutex/停止分发。
- **Flutter 主线程卡顿**：钩子独立线程规避；Dart 动作可能延迟，但不会丢键。
- **焦点/激活**：任何恢复路径都禁止 `SetForegroundWindow`；测试独占全屏游戏。
- **配置损坏**：clamp + 默认回退；导入旧配置时预览。

### 开放问题（需要评审拍板）

1. 总开关默认 **关** 还是 **开**？建议默认关 + 首次启用说明。
2. 快捷键只在桌面 PiP 生效，还是也在应用内小窗/后台迷你播放器生效？建议只桌面 PiP，保持现有语义。
3. `foregroundProcess` 默认空（不限制）还是 `pilinara.exe`？建议空；PiliNara 自己是前台时本来就会放行。
4. 托盘是否支持 checkbox？若 `tray_manager` 不支持，用动态 label。
5. 是否保留旧外部控制器作为旧版本兼容？建议保留仓库、停止随包分发。
6. 是否需要媒体键/鼠标侧键？当前不支持；可作为后续。
7. 是否在设置页显示“当前前台进程”实时状态？建议显示，便于排查过滤规则。
8. 是否需要“暂停时自动释放音频焦点”？现有 `pause()` 已处理，保持。

---

## 11. 验收标准

- 发布包只有一个 `pilinara.exe`，不包含 `pipctl_core.dll`，不启动第二个进程。
- 总开关关闭时：`hookInstalled=false`，无按键拦截，无穿透样式。
- 总开关开启 + 桌面 PiP + 游戏前台：7 个动作全部可用，长按倍速/恢复正确。
- 总开关开启 + PiliNara 前台：按键不被吞，Flutter 快捷键正常。
- 最小化/恢复不抢焦点，独占全屏游戏不被最小化。
- 鼠标穿透/20s 解锁/退出清理全部正确。
- 设置、托盘、状态同步；重启后配置保留。
- 退出/崩溃后无残留钩子/样式；重新启动正常。
- 现有画中画、播放器、托盘、窗口恢复行为无回归。

---

## 附录 A：现有控制器行为对照

| 现有控制器 | 内置后 |
|---|---|
| 独立 `PiliNaraPiPController.exe` | 删除；功能进 `pilinara.exe` |
| `pipctl_core.dll` 注入 | 删除；Dart `PlPlayerController` 直接控制 |
| `WM_COPYDATA` + 窗口标题响应 | MethodChannel |
| `WM_GETMINMAXINFO` 猜 PiP | `isDesktopPip` 精确状态 |
| `config.ini` | Hive 设置 |
| 独立托盘/设置窗口 | PiliNara 托盘/设置页 |
| 兼容模式鼠标键盘模拟 | 删除（应用内始终有播放器） |
| 跨进程窗口属性记录穿透 | 自己窗口的 bool 状态 |
| `WH_KEYBOARD_LL` 在主消息循环 | 独立钩子线程 |
| 长按定时器在主窗口 | 钩子线程 message-only 窗口定时器 |

## 附录 B：默认配置

```ini
[hotkeys]
toggle=Backtick
pause=
play=
back=Left
forward=Right
minimize=RightBracket
unlock=LeftBracket

[options]
longpress_ms=280
step=3.00
foreground_process=
longspeed=2.00
mouse_passthrough=1
```

（以用户当前 `dist/config.ini` 为准；如果旧配置不同，导入时以旧配置优先。）
