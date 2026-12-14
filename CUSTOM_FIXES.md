# PiliNara-Custom

这是基于 [Starfallan/PiliNara](https://github.com/Starfallan/PiliNara)（GPL-3.0）的非 fork 自定义构建，保留完整 Git 历史，用于验证和分发以下修复。

## 已应用的修复

### 1. 画中画长时间暂停后恢复卡住

**问题**：B 站取流 URL 带 `deadline`/签名，暂停后 mpv 不再拉流，长时间后链接过期或 CDN 断链；恢复时仍使用旧 URL，`refreshPlayer()` 只是重新打开同一个 `Media`，所以自动重试也无效，只能手动换 CDN/重载。

**修复（事件驱动，不使用固定暂停阈值）**：
- `lib/plugin/pl_player/controller.dart`
  - 从当前 `videoSource`/`audioSource` 解析 B 站 URL 的 `deadline`（也兼容 `hdnts=exp=`）；播放/恢复前如果距离过期不足 2 分钟，直接重新取流。
  - 播放中每 5 秒采样一次进度；连续 15 秒没有前进（且不在 seek/加载中）才认为真正卡住，触发刷新。这样暂停 10 分钟还是 2 小时都不影响判断。
  - `refreshPlayer()` 优先调用视频页注入的 `onNeedRefreshSource`，重新走 `queryVideoUrl(fromReset: true)`，而不是复用旧 `Media`。
- `lib/pages/video/controller.dart`
  - 注入 `onNeedRefreshSource`：保存当前 `playedTime`，清空 `defaultST`，重新取流后由 `playerInit` 恢复进度。

#### 为什么不再用固定暂停阈值

固定阈值（例如“暂停 10 分钟就重载”）只是一个便宜的启发式：

- 它把“暂停了多久”当成“URL 是否过期/连接是否还活着”的代理指标，但两者没有必然关系；
- 暂停 3 分钟也可能因为 CDN 回收连接而卡住，阈值会漏掉；
- 暂停 2 小时但 URL 仍然有效时，阈值会做一次不必要的重载。

现在的判断基于两个事实，而不是猜测：

1. **URL 的 `deadline`**：接近过期就直接换新地址；
2. **播放是否真的在前进**：播放中每 5 秒采样位置，连续 15 秒没有进度才重载；`stream.error` 仍然作为即时失败信号。

15 秒仍然是一个超时，但它衡量的是“播放卡住多久”，不是“用户暂停了多久”；这是两者的关键区别。

### 2. 启动/托盘恢复后窗口不可见

**问题**：Windows 上 `_hide()` 会把窗口 opacity 设为 0 以规避白屏闪烁；`show()` 只调用 `focus()` + `show()`，透明度依赖 `WindowFocusedEvent` 恢复。当前台是独占全屏游戏时焦点事件可能丢失，窗口可见但完全透明，托盘/任务栏存在却看不到。

**修复**：
- `lib/utils/desktop/window_controller.dart`
  - `show()` 显式 `_setOpacityOnWindows(1.0)`，并改为先 `show()` 再 `focus()`。
- `lib/main.dart`
  - 启动时先设置 `opacity = 1.0` 再显示。
- `lib/utils/app_scheme.dart`
  - `_desktopRoutePush` 改走 `WindowController.instance.show()`，复用同一套恢复逻辑。

**相关问题：冷启动偶发只有托盘图标、窗口永不出现**
- 根因：Windows runner 注释掉了首帧 `SetNextFrameCallback(... Show())`（`windows/runner/flutter_window.cpp`），窗口以隐藏状态创建，由 Dart 负责显示；而 `WindowManager.getCurrent()` 在 Windows 上实现为 `GetActiveWindow()`（cnativeapi 0.5.10，`window_manager_windows.cpp:1024`），**隐藏且从未激活的启动窗口不是 active window**，于是 `main.dart` 里 `if (window != null)` 整段被跳过，`WindowController.init()` 也拿不到窗口，托盘/协议唤回全部失效。
- 修复（保留 `getCurrent()` 为首选，失败才兜底）：
  - `windows/runner/pip_controller.cpp`：现有 `pilinara/pip_controller` 通道新增 `getMainWindowHandle`，返回 runner 主窗口的 HWND。
  - `lib/utils/desktop/window_controller.dart`：新增 `ensureWindow()`；`getCurrent()` 为空时（仅 Windows）取上述 HWND，用 `nativeapi.Window.createWithNativeWindow(Pointer.fromAddress(hwnd))` 包装并绑定为 `_window`，使启动显示、托盘菜单、`bilibili://` 唤回共用同一窗口对象；解析仍失败时写入告警日志。
  - `lib/main.dart`：启动显示改为 `await WindowController.instance.ensureWindow()`，与 `MainApp.initState` 共用同一个解析 Future，避免竞态。

### 3. 已是最新版仍提示更新

**问题**：`update.dart` 只比较 `BuildConfig.buildTime` 和 GitHub Release 的 `created_at`；2.2.0 的 tag 在 Windows/Android 构建之后才创建（Linux CI 修复），导致 `buildTime < created_at`，官方 2.2.0 用户必然误报更新（上游 issue #475）。

**修复**：
- `lib/utils/update.dart`
  - 先比较 Release `tag_name` 与 `BuildConfig.versionName`，同版本直接视为最新；再回退到 buildTime 比较。
  - 兼容 Android 的 `2.2.0-<commit>` 形式，不把 `2.2.0-beta1` 误判为 `2.2.0`。

### 4. 更新检查指向本仓库

- `lib/http/api.dart`：`latestApp` 指向 `tiygu/PiliNara-Custom` 的 Releases。
- `lib/common/constants.dart`：`sourceCodeUrl` 指向本仓库，保留原始仓库 URL 作为来源说明。

### 5. 内置画中画控制器（替代外部 PiliNaraPiPController.exe）

**背景**：旧方案需要单独运行 `PiliNaraPiPController.exe`，并向 PiliNara 注入 `pipctl_core.dll`，通过 `WM_COPYDATA` 控制 mpv；存在第二个进程、DLL 注入、杀软误报和 stale handle 风险。

**现状**：控制器已内置到 PiliNara 的 Windows runner 中，不再需要外部 exe 或 DLL：

- `windows/runner/pip_controller.*`
  - 独立低级键盘钩子线程（不阻塞 Flutter 平台线程）
  - 前台/PiP/窗口可见性 gating
  - 快捷键匹配、长按倍速计时、最小化/恢复、鼠标穿透/20 秒解锁、快捷键捕获
  - 长按前进键松开只结束倍速、不再触发短按快进：原生记录按下时刻，松开时按住时长达到阈值即按长按处理（不依赖低优先级 `WM_TIMER` 是否先于 keyup 送达）；Dart 侧在全局倍速或播放器长按倍速仍生效时也忽略 `onSeek`，并结束该次倍速
  - 前进键使用单一状态机（空闲 / 按下 / 倍速中）做互斥：一次按下只能二选一——短按松手 seek，长按进入倍速后松手只结束倍速。定时器只能从「按下」进入「倍速中」，松手时只要处于「倍速中」就绝不再发 seek，seek 与倍速在结构上不可能同时发生
  - 全局 PiP 倍速与播放器内长按倍速互斥：任一层启动前先结束另一层并恢复基准速度，两层倍速不会叠加
  - 松开长按后 200ms 内的短按视为同一次松手产生的抖动/重复事件，原生与 Dart 双层忽略，不会出现「松开侧键反而 +N 秒」；之后的正常点按不受影响
  - PiP 事件写入 `%APPDATA%\com.example\PiliNara\pip_events.log`（seek/speed/SponsorBlock 跳过，512KB 自动截断），用于排查「意外快进」究竟是控制器还是 SponsorBlock 自动跳过
  - 鼠标中键/侧键（`VK_MBUTTON`/`VK_XBUTTON1`/`VK_XBUTTON2`）走低级鼠标钩子，与键盘共用同一套绑定表、gating 和对称吞键
  - 鼠标钩子按需安装：只有存在鼠标绑定且处于 PiP、正在捕获、或有按键未松开时才挂上，避免 `WH_MOUSE_LL` 拖慢全局鼠标
  - 复用旧互斥量 `PiPControllerSingleton_v13` 让旧外部控制器让位
- `lib/services/pip_controller/*`
  - 设置存储（Hive）、状态订阅、快捷键/选项编辑、旧 `config.ini` 导入
  - 播放器动作（播放/暂停/快退/快进/倍速）
- 设置入口：设置 → 其它设置 → 画中画控制器（仅 Windows）。
- 默认快捷键与旧版一致：`` ` `` 播放/暂停、`←/→` 快退/快进（长按 `→` 倍速）、`]` 最小化/恢复、`[` 解除穿透 20 秒。
- 总开关默认关闭；首次启用会弹出全局键盘钩子说明。
- 旧外部控制器在启用内置控制器时自动让位；之后可以删除旧的 `PiliNaraPiPController.exe`、`pipctl_core.dll` 和 `config.ini`。
- 旧配置可通过设置页“从旧控制器导入 config.ini”迁移。

**发布包**：便携 zip/安装包只包含 PiliNara 自身文件（`pilinara.exe`、Flutter 运行库、插件、`libmpv-2.dll` 等），不包含 `PiliNaraPiPController.exe`、`pipctl_core.dll`，也不执行任何 DLL 注入。`libmpv-2.dll` 是 PiliNara 播放器自身的依赖，不是控制器 DLL。

**已知限制**：
- 全局键盘钩子可能被安全软件提示；不需要时关闭总开关。
- 非管理员 PiliNara 无法拦截管理员权限前台游戏的按键（Windows UIPI）。
- `Win+L`、`Win+D` 等系统保留组合可能被系统优先处理。
- 快捷键仅在桌面画中画模式且前台进程匹配时生效；PiliNara 自己在前台时放行。
- 鼠标穿透开启时，画中画在游戏前台不可点击；按 `[` 临时恢复 20 秒，或关闭穿透。
- 默认忽略其它程序 `SendInput` 产生的模拟按键（`LLKHF_INJECTED`/`LLMHF_INJECTED`），避免与宏工具互相触发。需要让 RMT/AutoHotkey 等的替换键触发画中画时，在设置页打开「接受宏工具等模拟按键」；代价是这些程序按下的同名按键会被吞掉。更推荐直接把鼠标侧键绑到控制器，不经过宏工具。

### 6. 空降助手迁移到社区版服务端

**背景**：`hanydd/BilibiliSponsorBlock` 已停止维护，`bsbsb.top` / `bsbsb.cc` 服务下线，原空降助手查询全部失败。现改为对接 [空降助手 · 社区版](https://github.com/yingluom/BilibiliSponsorBlock)（`yingluom/BilibiliSponsorBlock`，GPL-3.0）的公开服务端。

**接口差异**（以社区版服务端源码与你实际抓包为准）：
- 查询改为 `GET /api/segments?bv=&cid=[&source=&duration=]`；内置约 39 万条历史标注并为每条视频按 BV/CID 索引，返回 `startTime`/`endTime`（**秒**）与 `actionType`。
- 身份改为 UUID 安装令牌，随请求体的 `token` 字段发送；投票、提交、统计都要求该格式。
- 旧 `status/uptime` 换成 `GET /api/ready`；旧 `userInfo` 换成 `POST /api/contributionStats`（返回 `lifetime.skips` / `lifetime.savedMs` / `lifetime.submissions`）。
- 搬运绑定改为按 bvid 的 SHA-256 前 4 位索引（`GET /api/portVideo/<prefix>`），提交时必须带 `pageSource`，且源片与本地时长误差需在 2 秒内。
- 投票只接受与片段原始 `actionType` 兼容的类别，不兼容的类别会让服务端返回 `invalid_vote`。

**改动**：
- `lib/http/constants.dart`：`sponsorBlockBaseUrl` 指向社区版服务端。
- `lib/http/sponsor_block.dart` / `sponsor_block_api.dart`：按上面接口重写查询、投票、统计、搬运绑定；错误信息支持服务端 `{"error": "..."}` 并翻译常见错误码。
- `lib/http/init.dart`：新增 `Request.http11Key`，空降助手请求走 HTTP/1.1（社区版是 Cloudflare Worker，对 HTTP/2 兼容性无保证），同时受系统代理设置约束。
- `lib/utils/storage_pref.dart`：安装令牌改为 UUID v4，旧版 SHA-1 令牌自动升级；`blockServer` 命中 `bsbsb.top` / `bsbsb.cc` 时自动迁移到社区版地址（仍可手填自建或本地镜像）。
- `lib/utils/accounts/account_manager/account_mgr.dart`：空降助手域名的请求不再附加 B 站 Cookie（改为按当前 `Pref.blockServer` 判断）。
- `lib/models_new/sponsor_block/*`：新增 `fromCommunityJson` / `fromCommunityStats`；`SegmentModel` 记录片段原始 `actionType`，改类别对话框只列出服务端会接受的类别。
- `lib/pages/sponsor_block/*`：设置页换成 `/api/ready`、`contributionStats` 与 UUID 校验，关于链接指向社区版仓库。
- `lib/pages/video/controller.dart`、`block_mixin.dart`、`services/download/download_service.dart`：查询时带上视频时长（秒），社区版靠它合并已绑定搬运视频的片段；片段列表在没有时长时不再绘制进度条（原先 `timeLength!` 会抛异常）。
- `lib/pages/video/introduction/ugc/view.dart`：简介里的 YouTube 链接绑定搬运视频时，优先用播放器实际时长。

**已知限制**：
- 社区版服务端是社区维护的 Cloudflare Worker，地址可能变化；变化时在「空降助手 → 服务器地址」里改，或更新 `HttpString.sponsorBlockBaseUrl`。
- 提交/投票受服务端每日额度限制（`daily_capacity`）。
- 搬运绑定提交依赖服务端访问 YouTube 数据，网络不可达时会返回 503。

## GitHub Actions

工作流保留在上游的 `.github/workflows/` 中：

1. 打开 Actions → **Build for Windows x64** → **Run workflow**。
2. `tag` 留空只上传 artifact；填写 `2.3.0` 会创建 GitHub Release（`2.2.0` 是旧 tag，`2.3.0` 是内置画中画控制器版本）。
3. 构建完成后下载：
   - `Windows-file-x64-release`：便携 zip
   - `Windows-setup-x64-release`：安装包
4. **Build** 工作流也可以手动勾选 `Build Win-x64`（默认不勾选，Android 默认勾选）。

## 验证清单

1. **长时间暂停恢复**：播放视频 → 暂停到 URL 接近/超过 `deadline`（或暂停 10 分钟以上模拟 CDN 断链）→ 恢复。预期：URL 未过期时直接继续；已过期或播放 15 秒无进度时自动重新取流并回到原进度。调试时可临时把 `PlPlayerController._stallThreshold` 改成 5 秒。
2. **窗口恢复**：关闭窗口到托盘，或在全屏游戏前台时从托盘/快捷方式唤起。预期窗口不再“可见但透明”，托盘单击一次即可恢复。
   - **冷启动**：连续多次全新启动（包括上次退出时窗口处于托盘/隐藏状态）。预期每次都以保存的尺寸/位置出现，标题为 `PiliNara`，不会只剩托盘图标；若出现异常，日志中应有 `Desktop window unavailable` 告警。
3. **更新提示**：安装本仓库的 `2.3.0` 构建后启动，预期不再提示更新到 2.3.0。手动“检查更新”应提示已是最新版本（或至少不再弹 2.3.0 更新框）。
4. **内置画中画控制器**：设置 → 其它设置 → 画中画控制器 → 开启总开关（首次有确认框）。在画中画 + 游戏前台时验证播放/暂停、快退/快进、长按倍速（松开只恢复速度，不产生额外快进）、`]` 最小化/恢复、`[` 解除穿透 20 秒；在设置页验证快捷键捕获、Esc/Alt+Tab 取消、重复键清除、选项即时保存、旧 `config.ini` 导入、恢复默认、托盘开关同步。
5. **鼠标侧键**：在设置页点「前进 / 长按倍速」→ 按鼠标侧键2，键帽应显示「侧键2」；进入画中画 + 游戏前台，按侧键应快进，长按应倍速，松开恢复。状态面板的「鼠标钩子」应显示已安装。左/右键在捕获态仍能点对话框按钮。
6. **模拟按键开关**：默认关闭时，RMT/AutoHotkey 用 `SendInput` 发 `→` 不应触发（但也不影响游戏）。打开「接受宏工具等模拟按键」后同一操作应触发，同时该模拟键会被控制器吞掉。
7. **发布包无外部控制器**：确认便携 zip 中没有 `PiliNaraPiPController.exe`、`pipctl_core.dll` 或控制器 `config.ini`；`libmpv-2.dll` 是播放器依赖，不是控制器 DLL。
8. **空降助手（社区版）**：设置 → 空降助手确认「服务器状态」为正常，用户ID 显示为 UUID 格式；播放有标注的视频，预期仍能自动跳过并在进度条显示彩色片段。旧配置（`bsbsb.top` 地址、SHA-1 用户ID）应自动迁移，无需手动修改。

## 构建说明

本地构建需要 Flutter 3.47.9 + Visual Studio 2022 C++/Windows SDK；GitHub Actions 会自动准备这些环境，不需要本机安装 Flutter。

## 来源与许可

- 原始项目：https://github.com/Starfallan/PiliNara
- 上游：https://github.com/bggRGjQaUbCoE/PiliPlus
- 许可证：GPL-3.0，分发修改版请遵守 GPL。
