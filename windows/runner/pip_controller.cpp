#include "pip_controller.h"

#include <flutter/method_call.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <cwctype>
#include <string>
#include <utility>
#include <vector>

namespace {

PipController* g_pip_controller = nullptr;

constexpr wchar_t kHookWindowClass[] = L"PiliNaraPipControllerHook";
constexpr wchar_t kPassthroughProp[] =
    L"PiliNaraPiPController.Passthrough";
constexpr UINT_PTR kForegroundTimerId = 0x5044;
constexpr UINT kModCtrl = 1;
constexpr UINT kModAlt = 2;
constexpr UINT kModShift = 4;
constexpr UINT kModWin = 8;

// Removes only the bits recorded in kPassthroughProp. If another owner
// (window_manager) is currently using WS_EX_LAYERED for opacity, keep layered
// so the hide/show workaround never flashes an opaque window.
void RemovePassthroughBits(HWND window, LONG_PTR owned, bool update_frame) {
  if (owned == 0) {
    return;
  }
  LONG_PTR remove = owned;
  if ((remove & WS_EX_LAYERED) != 0) {
    COLORREF key = 0;
    BYTE alpha = 255;
    DWORD flags = 0;
    if (GetLayeredWindowAttributes(window, &key, &alpha, &flags) &&
        (flags & LWA_ALPHA) != 0 && alpha != 255) {
      remove &= ~WS_EX_LAYERED;
    }
  }
  const LONG_PTR ex = GetWindowLongPtrW(window, GWL_EXSTYLE);
  SetWindowLongPtrW(window, GWL_EXSTYLE, ex & ~remove);
  RemovePropW(window, kPassthroughProp);
  if (update_frame) {
    SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_FRAMECHANGED);
  }
}

std::string WideToUtf8(const std::wstring& value) {
  if (value.empty()) {
    return std::string();
  }
  const int size = WideCharToMultiByte(CP_UTF8, 0, value.data(),
                                       static_cast<int>(value.size()), nullptr,
                                       0, nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::string result(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), size,
                      nullptr, nullptr);
  return result;
}

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) {
    return std::wstring();
  }
  const int size = MultiByteToWideChar(CP_UTF8, 0, value.data(),
                                       static_cast<int>(value.size()), nullptr,
                                       0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring result(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), result.data(), size);
  return result;
}

const flutter::EncodableValue* FindMapValue(const flutter::EncodableMap& map,
                                            const char* key) {
  const auto it = map.find(flutter::EncodableValue(std::string(key)));
  return it == map.end() ? nullptr : &it->second;
}

bool GetInt(const flutter::EncodableValue* value, int* out) {
  if (value == nullptr) {
    return false;
  }
  if (const auto* v = std::get_if<int32_t>(value)) {
    *out = *v;
    return true;
  }
  if (const auto* v = std::get_if<int64_t>(value)) {
    *out = static_cast<int>(*v);
    return true;
  }
  return false;
}

bool GetDouble(const flutter::EncodableValue* value, double* out) {
  if (value == nullptr) {
    return false;
  }
  if (const auto* v = std::get_if<double>(value)) {
    *out = *v;
    return true;
  }
  if (const auto* v = std::get_if<int32_t>(value)) {
    *out = static_cast<double>(*v);
    return true;
  }
  if (const auto* v = std::get_if<int64_t>(value)) {
    *out = static_cast<double>(*v);
    return true;
  }
  return false;
}

}  // namespace

PipController::PipController(HWND main_window,
                             flutter::BinaryMessenger* messenger)
    : main_window_(main_window),
      main_pid_(GetCurrentProcessId()),
      instance_(GetModuleHandleW(nullptr)) {
  auto config = std::make_shared<HotkeyConfig>();
  config->bindings[kToggle].vk = VK_OEM_3;
  config->bindings[kBack].vk = VK_LEFT;
  config->bindings[kForward].vk = VK_RIGHT;
  config->bindings[kMinimize].vk = VK_OEM_6;
  config->bindings[kUnlock].vk = VK_OEM_4;
  StoreHotkeyConfig(std::move(config));

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "pilinara/pip_controller",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });

  // Clear any pass-through bits left behind by the legacy controller.
  UpdatePassthrough();
}

PipController::~PipController() {
  Dispose();
}

void PipController::Dispose() {
  if (disposed_.exchange(true)) {
    return;
  }

  enabled_.store(false);
  StopHookThread(true);
  ReleaseSingletonMutex();

  if (channel_) {
    channel_->SetMethodCallHandler({});
    channel_.reset();
  }
}

bool PipController::OnWindowMessage(HWND window,
                                    UINT message,
                                    WPARAM wparam,
                                    LPARAM lparam,
                                    LRESULT* result) {
  (void)window;
  (void)lparam;

  switch (message) {
    case kMsgHookExited:
      OnHookExited(static_cast<uint64_t>(wparam));
      *result = 0;
      return true;
    case kMsgHotkey:
      DispatchHotkey(static_cast<int>(wparam), lparam != 0);
      *result = 0;
      return true;
    case kMsgStatusChanged:
      NotifyStatus();
      *result = 0;
      return true;
    case kMsgUpdatePassthrough:
      UpdatePassthrough();
      *result = 0;
      return true;
    case kMsgSpeedStart: {
      if (!disposed_.load() && channel_ != nullptr && enabled_.load() &&
          pip_mode_.load()) {
        auto config = LoadHotkeyConfig();
        const double speed = config ? config->long_speed : 2.0;
        flutter::EncodableMap event;
        event[flutter::EncodableValue("speed")] =
            flutter::EncodableValue(speed);
        channel_->InvokeMethod(
            "onSpeedStart", std::make_unique<flutter::EncodableValue>(event));
      }
      *result = 0;
      return true;
    }
    case kMsgSpeedEnd:
      NotifySpeedEnd();
      *result = 0;
      return true;
    case kMsgCapture: {
      if (!disposed_.load() && channel_ != nullptr) {
        flutter::EncodableMap event;
        event[flutter::EncodableValue("modifiers")] =
            flutter::EncodableValue(static_cast<int32_t>(wparam));
        event[flutter::EncodableValue("vk")] =
            flutter::EncodableValue(static_cast<int32_t>(lparam));
        channel_->InvokeMethod("onCapture",
                               std::make_unique<flutter::EncodableValue>(event));
      }
      *result = 0;
      return true;
    }
    case kMsgCaptureCancelled:
      if (!disposed_.load() && channel_ != nullptr) {
        channel_->InvokeMethod("onCaptureCancelled", nullptr);
      }
      *result = 0;
      return true;
    default:
      return false;
  }
}

void PipController::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (disposed_.load()) {
    result->Error("disposed", "PipController has been disposed");
    return;
  }

  const auto* arguments = call.arguments();
  const std::string& method = call.method_name();

  if (method == "setEnabled") {
    const auto* value = arguments ? std::get_if<bool>(arguments) : nullptr;
    if (value == nullptr) {
      result->Error("bad-args", "setEnabled expects bool");
      return;
    }
    result->Success(flutter::EncodableValue(SetEnabled(*value)));
    return;
  }

  if (method == "setPipMode") {
    const auto* value = arguments ? std::get_if<bool>(arguments) : nullptr;
    if (value == nullptr) {
      result->Error("bad-args", "setPipMode expects bool");
      return;
    }
    SetPipMode(*value);
    result->Success();
    return;
  }

  if (method == "setWindowVisible") {
    const auto* value = arguments ? std::get_if<bool>(arguments) : nullptr;
    if (value == nullptr) {
      result->Error("bad-args", "setWindowVisible expects bool");
      return;
    }
    SetWindowVisible(*value);
    result->Success();
    return;
  }

  if (method == "setCaptureMode") {
    const auto* value = arguments ? std::get_if<bool>(arguments) : nullptr;
    if (value == nullptr) {
      result->Error("bad-args", "setCaptureMode expects bool");
      return;
    }
    SetCaptureMode(*value);
    result->Success();
    return;
  }

  if (method == "configure") {
    const auto* map =
        arguments ? std::get_if<flutter::EncodableMap>(arguments) : nullptr;
    if (map == nullptr) {
      result->Error("bad-args", "configure expects map");
      return;
    }
    Configure(*map);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "getStatus") {
    result->Success(flutter::EncodableValue(GetStatus()));
    return;
  }

  if (method == "getMainWindowHandle") {
    // Lets Dart adopt the window the runner created but deliberately left
    // hidden. WindowManager.getCurrent() uses GetActiveWindow(), which cannot
    // see a hidden startup window, so this is the only reliable source of the
    // HWND before the first show().
    result->Success(flutter::EncodableValue(
        static_cast<int64_t>(reinterpret_cast<uintptr_t>(main_window_))));
    return;
  }

  if (method == "subscribeStatus") {
    const auto* value = arguments ? std::get_if<bool>(arguments) : nullptr;
    if (value == nullptr) {
      result->Error("bad-args", "subscribeStatus expects bool");
      return;
    }
    status_subscribed_.store(*value);
    if (*value) {
      NotifyStatus();
    }
    result->Success();
    return;
  }

  if (method == "minimize") {
    ToggleMinimizeNoActivate();
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "suspendPassthrough") {
    int ms = 0;
    if (GetInt(arguments, &ms)) {
      SuspendPassthrough(static_cast<uint32_t>(std::max(0, ms)));
    }
    result->Success();
    return;
  }

  if (method == "dispose") {
    enabled_.store(false);
    NotifySpeedEnd();
    UpdatePassthrough();
    StopHookThread(true);
    ReleaseSingletonMutex();
    result->Success();
    return;
  }

  result->NotImplemented();
}

bool PipController::SetEnabled(bool enabled) {
  if (enabled_.load() == enabled &&
      (enabled ? hook_running_.load() : !hook_running_.load())) {
    if (enabled) {
      UpdatePassthrough();
    } else {
      NotifySpeedEnd();
      UpdatePassthrough();
      suspended_until_.store(0);
      ReleaseSingletonMutex();
    }
    return true;
  }

  if (enabled) {
    AcquireSingletonMutex();
    enabled_.store(true);
    if (hook_running_.load()) {
      PostHookMessage(kMsgSetEnabled, TRUE, 0);
      UpdatePassthrough();
      NotifyStatus();
      return true;
    }

    if (!StartHookThread()) {
      enabled_.store(false);
      UpdatePassthrough();
      ReleaseSingletonMutex();
      return false;
    }
    UpdatePassthrough();
    return true;
  }

  enabled_.store(false);
  capture_mode_.store(false);
  suspended_until_.store(0);
  NotifySpeedEnd();
  UpdatePassthrough();
  if (hook_running_.load()) {
    PostHookMessage(kMsgSetCapture, FALSE, 0);
    PostHookMessage(kMsgSetEnabled, FALSE, 0);
  } else {
    ReleaseSingletonMutex();
    NotifyStatus();
  }
  return true;
}

bool PipController::StartHookThread() {
  if (hook_thread_.joinable()) {
    if (hook_running_.load()) {
      return true;
    }
    hook_thread_.join();
  }

  hook_running_.store(true);
  hook_installed_.store(false);
  const uint64_t generation = ++generation_counter_;
  hook_generation_ = generation;

  auto ready = std::make_shared<std::promise<bool>>();
  auto future = ready->get_future();
  hook_thread_ =
      std::thread(&PipController::HookThreadMain, this, generation, ready);

  if (future.wait_for(std::chrono::seconds(2)) != std::future_status::ready) {
    SetError(L"安装全局键盘钩子超时");
    enabled_.store(false);
    PostHookMessage(kMsgForceExit, 0, 0);
    if (hook_thread_.joinable()) {
      hook_thread_.join();
    }
    hook_running_.store(false);
    return false;
  }

  if (!future.get()) {
    enabled_.store(false);
    if (hook_thread_.joinable()) {
      hook_thread_.join();
    }
    hook_running_.store(false);
    return false;
  }

  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    last_error_.clear();
  }
  NotifyStatus();
  return true;
}

void PipController::StopHookThread(bool force) {
  if (hook_running_.load()) {
    if (force && hook_window_.load() == nullptr) {
      const DWORD thread_id = hook_thread_id_.load();
      if (thread_id != 0) {
        PostThreadMessageW(thread_id, WM_QUIT, 0, 0);
      }
    } else {
      PostHookMessage(force ? kMsgForceExit : kMsgSetEnabled,
                      force ? 0 : FALSE, 0);
    }
  }
  if (hook_thread_.joinable()) {
    hook_thread_.join();
  }
  hook_running_.store(false);
  hook_installed_.store(false);
  hook_window_.store(nullptr);
}

void PipController::HookThreadMain(
    uint64_t generation,
    std::shared_ptr<std::promise<bool>> ready) {
  bool promise_set = false;
  auto complete = [&](bool value) {
    if (!promise_set) {
      promise_set = true;
      ready->set_value(value);
    }
  };

  CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  g_pip_controller = this;

  WNDCLASSEXW window_class = {};
  window_class.cbSize = sizeof(window_class);
  window_class.lpfnWndProc = &PipController::HookWindowProc;
  window_class.hInstance = instance_;
  window_class.lpszClassName = kHookWindowClass;
  RegisterClassExW(&window_class);

  HWND hook_window = CreateWindowExW(
      0, kHookWindowClass, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr,
      instance_, this);
  if (hook_window == nullptr) {
    SetError(L"创建键盘钩子消息窗口失败");
    complete(false);
    hook_running_.store(false);
    g_pip_controller = nullptr;
    CoUninitialize();
    PostMessage(main_window_, kMsgHookExited,
                static_cast<WPARAM>(generation), 0);
    return;
  }

  hook_window_.store(hook_window);
  hook_thread_id_.store(GetCurrentThreadId());

  keyboard_hook_ =
      SetWindowsHookExW(WH_KEYBOARD_LL, &PipController::HookProc, instance_, 0);
  if (keyboard_hook_ == nullptr) {
    SetError(L"安装全局键盘钩子失败");
    complete(false);
    hook_running_.store(false);
    DestroyWindow(hook_window);
    hook_window_.store(nullptr);
    g_pip_controller = nullptr;
    CoUninitialize();
    PostMessage(main_window_, kMsgHookExited,
                static_cast<WPARAM>(generation), 0);
    return;
  }

  win_event_hook_ =
      SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, nullptr,
                      &PipController::WinEventProc, 0, 0, WINEVENT_OUTOFCONTEXT);
  if (win_event_hook_ == nullptr) {
    // Foreground cache still needs to stay fresh; fall back to a timer.
    SetTimer(hook_window, kForegroundTimerId, 500, nullptr);
  }

  SetTimer(hook_window, kPassthroughTimerId, kPassthroughIntervalMs, nullptr);

  RefreshForegroundCache();
  UpdateMouseHook();
  hook_installed_.store(true);
  complete(true);
  PostMessage(main_window_, kMsgStatusChanged, 0, 0);

  MSG message;
  while (GetMessageW(&message, nullptr, 0, 0) > 0) {
    TranslateMessage(&message);
    DispatchMessageW(&message);
  }

  KillTimer(hook_window, kRetireTimerId);
  KillTimer(hook_window, kForegroundTimerId);
  KillTimer(hook_window, kPassthroughTimerId);
  KillTimer(hook_window, kLongPressTimerId);
  if (win_event_hook_ != nullptr) {
    UnhookWinEvent(win_event_hook_);
    win_event_hook_ = nullptr;
  }
  if (keyboard_hook_ != nullptr) {
    UnhookWindowsHookEx(keyboard_hook_);
    keyboard_hook_ = nullptr;
  }
  if (mouse_hook_ != nullptr) {
    UnhookWindowsHookEx(mouse_hook_);
    mouse_hook_ = nullptr;
  }
  mouse_hook_installed_.store(false);
  DestroyWindow(hook_window);
  hook_window_.store(nullptr);
  hook_installed_.store(false);
  hook_running_.store(false);
  suppressed_vks_.clear();
  active_vks_.clear();
  long_press_vk_ = 0;
  forward_phase_ = ForwardPhase::kIdle;
  long_press_start_tick_ = 0;
  long_press_threshold_ms_ = 0;
  boost_end_tick_ = 0;
  retiring_ = false;
  g_pip_controller = nullptr;
  CoUninitialize();
  PostMessage(main_window_, kMsgHookExited,
              static_cast<WPARAM>(generation), 0);
}

void PipController::OnHookExited(uint64_t generation) {
  if (generation != hook_generation_) {
    return;
  }
  if (hook_thread_.joinable()) {
    hook_thread_.join();
  }
  hook_running_.store(false);
  hook_installed_.store(false);

  if (enabled_.load() && !disposed_.load()) {
    // setEnabled(true) raced with the old thread leaving its message loop.
    if (!StartHookThread()) {
      ReleaseSingletonMutex();
      NotifyStatus();
    }
  } else {
    ReleaseSingletonMutex();
    NotifyStatus();
  }
  UpdatePassthrough();
}

LRESULT CALLBACK PipController::HookProc(int code,
                                         WPARAM wparam,
                                         LPARAM lparam) {
  if (g_pip_controller == nullptr) {
    return CallNextHookEx(nullptr, code, wparam, lparam);
  }
  return g_pip_controller->HandleKeyboardHook(code, wparam, lparam);
}

LRESULT CALLBACK PipController::MouseHookProc(int code,
                                              WPARAM wparam,
                                              LPARAM lparam) {
  if (g_pip_controller == nullptr) {
    return CallNextHookEx(nullptr, code, wparam, lparam);
  }
  return g_pip_controller->HandleMouseHook(code, wparam, lparam);
}

void PipController::UpdateMouseHook() {
  // Only the hook thread touches mouse_hook_.
  //
  // A low-level mouse hook slows down every mouse event system-wide, even when
  // the callback immediately returns. So it is only installed while it can
  // actually do something: a mouse button is bound AND the PiP window is
  // eligible to receive actions, or a capture is waiting for a button.
  auto config = LoadHotkeyConfig();
  bool needed = capture_mode_.load();
  if (!needed && config && enabled_.load() && pip_mode_.load() &&
      window_visible_.load()) {
    for (const auto& binding : config->bindings) {
      if (IsMouseVk(binding.vk)) {
        needed = true;
        break;
      }
    }
  }

  // A button swallowed on keydown must still get its keyup swallowed, otherwise
  // the target window sees a button that never comes back up.
  if (needed) {
    for (const auto& entry : suppressed_vks_) {
      if (entry.second != -1 && IsMouseVk(entry.first)) {
        needed = true;
        break;
      }
    }
  }

  if (needed && mouse_hook_ == nullptr) {
    mouse_hook_ =
        SetWindowsHookExW(WH_MOUSE_LL, &PipController::MouseHookProc,
                          instance_, 0);
    if (mouse_hook_ == nullptr) {
      SetError(L"安装全局鼠标钩子失败");
    }
    mouse_hook_installed_.store(mouse_hook_ != nullptr);
    return;
  }
  if (!needed && mouse_hook_ != nullptr) {
    UnhookWindowsHookEx(mouse_hook_);
    mouse_hook_ = nullptr;
  }
  mouse_hook_installed_.store(mouse_hook_ != nullptr);
}

bool PipController::SwallowKeyUp(UINT vk) {
  const auto suppressed = suppressed_vks_.find(vk);
  if (suppressed == suppressed_vks_.end()) {
    return false;
  }
  const int action = suppressed->second;
  suppressed_vks_.erase(suppressed);
  active_vks_.erase(vk);
  // Forward is a short-press seek on keyup; a long hold becomes a speed boost
  // instead. Other actions already ran on keydown.
  if (action == kForward) {
    const HWND hook_window = hook_window_.load();
    if (hook_window != nullptr) {
      KillTimer(hook_window, kLongPressTimerId);
    }
    // A hold that reached the long-press threshold is a speed boost even if the
    // low-priority WM_TIMER delivery lost the race against this keyup. Never
    // turn such a release into a short-press seek.
    const uint64_t now = GetTickCount64();
    const uint64_t down_tick = long_press_start_tick_;
    const uint64_t held_ms = down_tick == 0 ? 0 : now - down_tick;
    const bool phase_boost = forward_phase_ == ForwardPhase::kBoosting;
    const bool held_long = long_press_threshold_ms_ != 0 &&
                           held_ms >= long_press_threshold_ms_;
    // Mutual exclusion: once the timer moved this press to kBoosting, the
    // release can only end the boost. The duration check is the fallback for a
    // WM_TIMER that lost the race against this keyup.
    const bool is_boost = phase_boost || held_long;
    forward_phase_ = ForwardPhase::kIdle;
    long_press_vk_ = 0;
    long_press_start_tick_ = 0;
    long_press_threshold_ms_ = 0;
    if (is_boost) {
      boost_end_tick_ = now;
      // Idempotent on the Dart side: also covers the case where the timer
      // never fired, so there is no boost to restore.
      PostMessage(main_window_, kMsgSpeedEnd, 0, 0);
    } else if (enabled_.load()) {
      // A short tap that starts immediately after a boost release is switch
      // bounce from the release itself, not a new press: seeking here is the
      // "release the side button and the video jumps +N seconds" bug. Real
      // taps have their keydown later than this window.
      const bool bounce =
          boost_end_tick_ != 0 && down_tick >= boost_end_tick_ &&
          down_tick - boost_end_tick_ <= kBoostReleaseBounceMs &&
          held_ms <= kBoostReleaseBounceMs;
      if (!bounce) {
        PostMessage(main_window_, kMsgHotkey, static_cast<WPARAM>(action), 1);
      }
    }
  }
  return true;
}

PipController::HookDecision PipController::HandleKeyDown(UINT vk,
                                                         bool injected) {
  auto config = LoadHotkeyConfig();

  // Another program's synthetic input (macro tools, on-screen keyboards, remote
  // desktop) is ignored unless the user explicitly opted in. Otherwise a single
  // SendInput from any tool would be stolen by the PiP controller.
  if (injected && (!config || !config->accept_injected)) {
    return HookDecision::kPass;
  }

  // Auto-repeat: the key is already being handled; swallow without
  // re-dispatching or resetting any timer.
  if (active_vks_.find(vk) != active_vks_.end()) {
    return HookDecision::kSwallow;
  }

  // Capture mode ignores normal gating (even when PiliNara is foreground) and
  // consumes the next non-modifier key. Alt+Tab must pass through so the user
  // can leave the app; the resulting foreground change cancels capture.
  if (capture_mode_.load()) {
    const UINT modifiers = CurrentModifiers();
    if (vk == VK_TAB && (modifiers & kModAlt) != 0) {
      return HookDecision::kPass;
    }
    capture_mode_.store(false);
    if (vk == VK_ESCAPE) {
      PostMessage(main_window_, kMsgCaptureCancelled, 0, 0);
    } else {
      PostMessage(main_window_, kMsgCapture, static_cast<WPARAM>(modifiers),
                  static_cast<LPARAM>(vk));
    }
    // Swallow the captured key and its matching keyup so the Flutter page never
    // receives it.
    suppressed_vks_[vk] = -1;
    active_vks_.insert(vk);
    // Capture ended here rather than through kMsgSetCapture; drop the mouse
    // hook again if no binding needs it. Unhooking from inside the mouse hook's
    // own callback is not safe, so defer it to the message loop.
    PostHookMessage(kMsgUpdateMouseHook, 0, 0);
    return HookDecision::kSwallow;
  }

  if (!enabled_.load() || !pip_mode_.load() || !window_visible_.load()) {
    return HookDecision::kPass;
  }

  if (self_foreground_.load() || !foreground_matches_.load() || !config) {
    return HookDecision::kPass;
  }

  const UINT modifiers = CurrentModifiers();
  int action = -1;
  for (int i = 0; i < kActionCount; ++i) {
    const auto& binding = config->bindings[static_cast<size_t>(i)];
    if (binding.vk != 0 && binding.vk == vk && binding.mods == modifiers) {
      action = i;
      break;
    }
  }
  if (action < 0) {
    return HookDecision::kPass;
  }

  const bool iconic = main_window_ != nullptr && IsIconic(main_window_);
  if (iconic && action != kMinimize) {
    return HookDecision::kPass;
  }
  if (!foreground_matches_.load() && !(iconic && action == kMinimize)) {
    return HookDecision::kPass;
  }

  suppressed_vks_[vk] = action;
  active_vks_.insert(vk);
  if (action == kForward) {
    // Remember when this hold began (and with which threshold) so the release
    // can be classified correctly even if WM_TIMER is delivered late.
    long_press_vk_ = vk;
    forward_phase_ = ForwardPhase::kPressed;
    long_press_start_tick_ = GetTickCount64();
    long_press_threshold_ms_ =
        static_cast<UINT>(std::max(100, config->longpress_ms));
    const HWND hook_window = hook_window_.load();
    if (hook_window != nullptr) {
      SetTimer(hook_window, kLongPressTimerId, long_press_threshold_ms_,
               nullptr);
    }
  }
  PostMessage(main_window_, kMsgHotkey, static_cast<WPARAM>(action), 0);
  return HookDecision::kSwallow;
}

LRESULT PipController::HandleKeyboardHook(int code,
                                          WPARAM wparam,
                                          LPARAM lparam) {
  if (code != HC_ACTION) {
    return CallNextHookEx(keyboard_hook_, code, wparam, lparam);
  }

  const auto* data = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lparam);
  if (data == nullptr) {
    return CallNextHookEx(keyboard_hook_, code, wparam, lparam);
  }

  const UINT vk = data->vkCode;
  const bool is_up = wparam == WM_KEYUP || wparam == WM_SYSKEYUP;
  if (is_up) {
    return SwallowKeyUp(vk) ? 1 : CallNextHookEx(keyboard_hook_, code, wparam,
                                                 lparam);
  }

  if (wparam != WM_KEYDOWN && wparam != WM_SYSKEYDOWN) {
    return CallNextHookEx(keyboard_hook_, code, wparam, lparam);
  }

  // Modifiers never map to an action and never end capture; they only take part
  // in the exact-modifier match below.
  if (IsModifierKey(vk)) {
    return CallNextHookEx(keyboard_hook_, code, wparam, lparam);
  }

  const bool injected = (data->flags & LLKHF_INJECTED) != 0;
  return HandleKeyDown(vk, injected) == HookDecision::kSwallow
             ? 1
             : CallNextHookEx(keyboard_hook_, code, wparam, lparam);
}

LRESULT PipController::HandleMouseHook(int code,
                                       WPARAM wparam,
                                       LPARAM lparam) {
  if (code != HC_ACTION) {
    return CallNextHookEx(mouse_hook_, code, wparam, lparam);
  }

  const auto* data = reinterpret_cast<const MSLLHOOKSTRUCT*>(lparam);
  if (data == nullptr) {
    return CallNextHookEx(mouse_hook_, code, wparam, lparam);
  }

  UINT vk = 0;
  bool is_down = false;
  bool is_up = false;
  switch (wparam) {
    case WM_LBUTTONDOWN:
      vk = VK_LBUTTON;
      is_down = true;
      break;
    case WM_LBUTTONUP:
      vk = VK_LBUTTON;
      is_up = true;
      break;
    case WM_RBUTTONDOWN:
      vk = VK_RBUTTON;
      is_down = true;
      break;
    case WM_RBUTTONUP:
      vk = VK_RBUTTON;
      is_up = true;
      break;
    case WM_MBUTTONDOWN:
      vk = VK_MBUTTON;
      is_down = true;
      break;
    case WM_MBUTTONUP:
      vk = VK_MBUTTON;
      is_up = true;
      break;
    case WM_XBUTTONDOWN:
    case WM_XBUTTONUP:
      vk = HIWORD(data->mouseData) == XBUTTON1 ? VK_XBUTTON1 : VK_XBUTTON2;
      is_down = wparam == WM_XBUTTONDOWN;
      is_up = !is_down;
      break;
    default:
      // Movement and wheel are never bound; keep the callback as cheap as
      // possible because it runs for every mouse event system-wide.
      return CallNextHookEx(mouse_hook_, code, wparam, lparam);
  }

  if (is_up) {
    return SwallowKeyUp(vk) ? 1 : CallNextHookEx(mouse_hook_, code, wparam,
                                                 lparam);
  }
  if (!is_down) {
    return CallNextHookEx(mouse_hook_, code, wparam, lparam);
  }

  // Capture mode would otherwise eat the left click on the dialog's own cancel
  // button, so only side/middle buttons are capturable.
  if (capture_mode_.load() &&
      (vk == VK_LBUTTON || vk == VK_RBUTTON)) {
    return CallNextHookEx(mouse_hook_, code, wparam, lparam);
  }

  const bool injected = (data->flags & LLMHF_INJECTED) != 0;
  return HandleKeyDown(vk, injected) == HookDecision::kSwallow
             ? 1
             : CallNextHookEx(mouse_hook_, code, wparam, lparam);
}

LRESULT CALLBACK PipController::HookWindowProc(HWND window,
                                               UINT message,
                                               WPARAM wparam,
                                               LPARAM lparam) {
  auto* self =
      reinterpret_cast<PipController*>(GetWindowLongPtrW(window, GWLP_USERDATA));
  if (self == nullptr) {
    self = g_pip_controller;
  }
  if (self == nullptr) {
    return DefWindowProcW(window, message, wparam, lparam);
  }

  switch (message) {
    case WM_NCCREATE: {
      const auto* create = reinterpret_cast<const CREATESTRUCTW*>(lparam);
      SetWindowLongPtrW(window, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(create->lpCreateParams));
      return TRUE;
    }
    case kMsgSetEnabled:
      if (wparam != 0) {
        self->retiring_ = false;
        KillTimer(window, kRetireTimerId);
      } else {
        // Never let a pending long-press boost survive disabling. The hold's
        // start tick is kept so its eventual keyup is still classified by
        // duration if the controller is re-enabled while the key is down.
        KillTimer(window, kLongPressTimerId);
        self->long_press_vk_ = 0;
        self->forward_phase_ = ForwardPhase::kIdle;
        if (self->suppressed_vks_.empty()) {
          PostQuitMessage(0);
        } else {
          self->retiring_ = true;
          SetTimer(window, kRetireTimerId, kRetireTimeoutMs, nullptr);
        }
      }
      return 0;
    case kMsgForceExit:
      PostQuitMessage(0);
      return 0;
    case kMsgRecomputeFilter:
      self->RefreshForegroundCache();
      self->UpdateMouseHook();
      return 0;
    case kMsgSetCapture:
      self->UpdateMouseHook();
      return 0;
    case kMsgUpdateMouseHook:
      self->UpdateMouseHook();
      return 0;
    case WM_TIMER:
      if (wparam == kRetireTimerId) {
        // A keyup was lost (lock screen / UAC secure desktop). Force exit,
        // unless the user re-enabled the controller while retiring.
        KillTimer(window, kRetireTimerId);
        if (!self->enabled_.load()) {
          PostQuitMessage(0);
        }
        return 0;
      }
      if (wparam == kForegroundTimerId) {
        self->RefreshForegroundCache();
        return 0;
      }
      if (wparam == kPassthroughTimerId) {
        if (self->main_window_ != nullptr) {
          PostMessage(self->main_window_, kMsgUpdatePassthrough, 0, 0);
        }
        return 0;
      }
      if (wparam == kLongPressTimerId) {
        KillTimer(window, kLongPressTimerId);
        if (self->enabled_.load() && self->long_press_vk_ != 0 &&
            self->forward_phase_ == ForwardPhase::kPressed &&
            self->suppressed_vks_.find(self->long_press_vk_) !=
                self->suppressed_vks_.end()) {
          self->forward_phase_ = ForwardPhase::kBoosting;
          PostMessage(self->main_window_, kMsgSpeedStart, 0, 0);
        }
        return 0;
      }
      break;
    case WM_DESTROY:
      PostQuitMessage(0);
      return 0;
    default:
      break;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

void CALLBACK PipController::WinEventProc(HWINEVENTHOOK hook,
                                          DWORD event,
                                          HWND hwnd,
                                          LONG id_object,
                                          LONG id_child,
                                          DWORD event_thread,
                                          DWORD event_time) {
  (void)hook;
  (void)hwnd;
  (void)event_thread;
  (void)event_time;
  if (event == EVENT_SYSTEM_FOREGROUND && id_object == OBJID_WINDOW &&
      id_child == CHILDID_SELF && g_pip_controller != nullptr) {
    g_pip_controller->RefreshForegroundCache();
  }
}

void PipController::RefreshForegroundCache() {
  const HWND foreground = GetForegroundWindow();
  cached_foreground_.store(foreground);

  DWORD pid = 0;
  if (foreground != nullptr) {
    GetWindowThreadProcessId(foreground, &pid);
  }

  const bool self_foreground = pid != 0 && pid == main_pid_;
  const bool previous_self = self_foreground_.exchange(self_foreground);
  if (previous_self != self_foreground && main_window_ != nullptr) {
    // Pass-through depends only on whether this process is foreground, so a
    // foreground change must be applied on the platform thread promptly.
    PostMessage(main_window_, kMsgUpdatePassthrough, 0, 0);
  }
  if (!self_foreground && capture_mode_.exchange(false) &&
      main_window_ != nullptr) {
    // Alt+Tab / clicking another app cancels hotkey capture so the user does
    // not keep swallowing keys in another program.
    PostMessage(main_window_, kMsgCaptureCancelled, 0, 0);
  }

  std::wstring process_name;
  if (pid != 0) {
    process_name = GetProcessBaseName(pid);
  }

  auto config = LoadHotkeyConfig();
  const std::wstring filter = config ? config->foreground_filter : L"";
  foreground_matches_.store(MatchesForegroundFilter(process_name, filter));

  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    foreground_process_ = process_name;
    if (!self_foreground && !process_name.empty()) {
      last_external_foreground_ = process_name;
    }
  }
}

bool PipController::MatchesForegroundFilter(
    const std::wstring& process_name,
    const std::wstring& filter) const {
  if (filter.empty() || filter == L"*") {
    return true;
  }

  const std::wstring lower_process = ToLower(process_name);
  size_t start = 0;
  while (start <= filter.size()) {
    const size_t comma = filter.find(L',', start);
    const size_t end = comma == std::wstring::npos ? filter.size() : comma;
    std::wstring token = Trim(filter.substr(start, end - start));
    if (!token.empty()) {
      token = ToLower(token);
      if (token.size() > 4 &&
          token.compare(token.size() - 4, 4, L".exe") == 0) {
        if (lower_process == token) {
          return true;
        }
      } else if (lower_process == token ||
                 lower_process == token + L".exe") {
        return true;
      }
    }
    if (comma == std::wstring::npos) {
      break;
    }
    start = comma + 1;
  }
  return false;
}

UINT PipController::CurrentModifiers() {
  UINT modifiers = 0;
  if ((GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0) {
    modifiers |= kModCtrl;
  }
  if ((GetAsyncKeyState(VK_MENU) & 0x8000) != 0) {
    modifiers |= kModAlt;
  }
  if ((GetAsyncKeyState(VK_SHIFT) & 0x8000) != 0) {
    modifiers |= kModShift;
  }
  if (((GetAsyncKeyState(VK_LWIN) & 0x8000) != 0) ||
      ((GetAsyncKeyState(VK_RWIN) & 0x8000) != 0)) {
    modifiers |= kModWin;
  }
  return modifiers;
}

bool PipController::IsModifierKey(UINT vk) {
  return vk == VK_CONTROL || vk == VK_LCONTROL || vk == VK_RCONTROL ||
         vk == VK_MENU || vk == VK_LMENU || vk == VK_RMENU ||
         vk == VK_SHIFT || vk == VK_LSHIFT || vk == VK_RSHIFT ||
         vk == VK_LWIN || vk == VK_RWIN;
}

std::wstring PipController::GetProcessBaseName(DWORD pid) {
  HANDLE process =
      OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (process == nullptr) {
    return std::wstring();
  }

  wchar_t path[MAX_PATH] = {};
  DWORD size = MAX_PATH;
  const BOOL ok = QueryFullProcessImageNameW(process, 0, path, &size);
  CloseHandle(process);
  if (!ok) {
    return std::wstring();
  }

  std::wstring full(path, size);
  const size_t slash = full.find_last_of(L"\\/");
  return ToLower(slash == std::wstring::npos ? full : full.substr(slash + 1));
}

std::wstring PipController::ToLower(std::wstring value) {
  std::transform(value.begin(), value.end(), value.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(std::towlower(c)); });
  return value;
}

std::wstring PipController::Trim(std::wstring value) {
  const auto not_space = [](wchar_t c) { return !std::iswspace(c); };
  value.erase(value.begin(),
              std::find_if(value.begin(), value.end(), not_space));
  value.erase(std::find_if(value.rbegin(), value.rend(), not_space).base(),
              value.end());
  return value;
}

void PipController::SetPipMode(bool value) {
  pip_mode_.store(value);
  suspended_until_.store(0);
  if (!value) {
    NotifySpeedEnd();
  }
  PostHookMessage(kMsgUpdateMouseHook, 0, 0);
  UpdatePassthrough();
  NotifyStatus();
}

void PipController::SetWindowVisible(bool value) {
  window_visible_.store(value);
  PostHookMessage(kMsgUpdateMouseHook, 0, 0);
  UpdatePassthrough();
  NotifyStatus();
}

void PipController::SetCaptureMode(bool value) {
  capture_mode_.store(value);
  PostHookMessage(kMsgSetCapture, value ? TRUE : FALSE, 0);
  UpdatePassthrough();
  NotifyStatus();
}

void PipController::Configure(const flutter::EncodableMap& config) {
  auto next = std::make_shared<HotkeyConfig>();
  if (auto current = LoadHotkeyConfig()) {
    *next = *current;
  }

  if (const auto* value = FindMapValue(config, "foregroundProcess")) {
    if (const auto* text = std::get_if<std::string>(value)) {
      next->foreground_filter = Utf8ToWide(*text);
    }
  }

  if (const auto* value = FindMapValue(config, "step")) {
    double step = 0.0;
    if (GetDouble(value, &step)) {
      next->step_seconds = std::clamp(step, 0.5, 60.0);
    }
  }

  int longpress_ms = 0;
  if (GetInt(FindMapValue(config, "longpressMs"), &longpress_ms)) {
    next->longpress_ms = std::clamp(longpress_ms, 100, 2000);
  }

  double long_speed = 0.0;
  if (GetDouble(FindMapValue(config, "longSpeed"), &long_speed) &&
      long_speed >= 1.0) {
    next->long_speed = std::clamp(long_speed, 1.0, 10.0);
  }

  if (const auto* value = FindMapValue(config, "mousePassthrough")) {
    if (const auto* flag = std::get_if<bool>(value)) {
      mouse_passthrough_.store(*flag);
    }
  }

  if (const auto* value = FindMapValue(config, "acceptInjected")) {
    if (const auto* flag = std::get_if<bool>(value)) {
      next->accept_injected = *flag;
    }
  }

  if (const auto* value = FindMapValue(config, "hotkeys")) {
    if (const auto* list = std::get_if<flutter::EncodableList>(value)) {
      const size_t count = std::min(list->size(), next->bindings.size());
      for (size_t i = 0; i < count; ++i) {
        if (const auto* item = std::get_if<flutter::EncodableMap>(&(*list)[i])) {
          int modifiers = 0;
          int vk = 0;
          if (GetInt(FindMapValue(*item, "mods"), &modifiers) &&
              GetInt(FindMapValue(*item, "vk"), &vk)) {
            next->bindings[i].mods =
                static_cast<UINT>(std::max(0, modifiers));
            next->bindings[i].vk = static_cast<UINT>(std::max(0, vk));
          }
        }
      }
    }
  }

  StoreHotkeyConfig(std::move(next));
  PostHookMessage(kMsgRecomputeFilter, 0, 0);
  UpdatePassthrough();
}

flutter::EncodableMap PipController::GetStatus() const {
  std::wstring foreground;
  std::wstring last_external;
  std::wstring error;
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    foreground = foreground_process_;
    last_external = last_external_foreground_;
    error = last_error_;
  }

  flutter::EncodableMap status;
  status[flutter::EncodableValue("hookInstalled")] =
      flutter::EncodableValue(hook_installed_.load());
  status[flutter::EncodableValue("enabled")] =
      flutter::EncodableValue(enabled_.load());
  status[flutter::EncodableValue("pipMode")] =
      flutter::EncodableValue(pip_mode_.load());
  status[flutter::EncodableValue("windowVisible")] =
      flutter::EncodableValue(window_visible_.load());
  status[flutter::EncodableValue("captureMode")] =
      flutter::EncodableValue(capture_mode_.load());
  status[flutter::EncodableValue("mouseHookInstalled")] =
      flutter::EncodableValue(mouse_hook_installed_.load());
  status[flutter::EncodableValue("passthrough")] =
      flutter::EncodableValue(passthrough_active_.load());
  status[flutter::EncodableValue("foreground")] =
      flutter::EncodableValue(WideToUtf8(foreground));
  status[flutter::EncodableValue("lastExternalForeground")] =
      flutter::EncodableValue(WideToUtf8(last_external));
  status[flutter::EncodableValue("lastError")] =
      flutter::EncodableValue(WideToUtf8(error));
  return status;
}

void PipController::DispatchHotkey(int action, bool is_up) {
  if (disposed_.load() || channel_ == nullptr || action < 0 ||
      action >= kActionCount) {
    return;
  }

  static const char* kActionNames[] = {
      "toggle", "pause", "play", "back", "forward", "minimize", "unlock"};

  if (!is_up) {
    // Debug/status event for every matched binding.
    flutter::EncodableMap hotkey;
    hotkey[flutter::EncodableValue("action")] =
        flutter::EncodableValue(std::string(kActionNames[action]));
    channel_->InvokeMethod("onHotkey",
                           std::make_unique<flutter::EncodableValue>(hotkey));

    // Minimize/restore and unlock stay entirely in the native layer.
    if (action == kMinimize) {
      ToggleMinimizeNoActivate();
      return;
    }
    if (action == kUnlock) {
      SuspendPassthrough(kUnlockSuspendMs);
      return;
    }

    // Playback actions run on keydown. Forward waits for keyup so a long hold
    // can become a speed boost instead of a seek.
    if (action == kToggle || action == kPause || action == kPlay ||
        action == kBack) {
      flutter::EncodableMap event;
      event[flutter::EncodableValue("action")] =
          flutter::EncodableValue(std::string(kActionNames[action]));
      channel_->InvokeMethod("onAction",
                             std::make_unique<flutter::EncodableValue>(event));
    }
    return;
  }

  if (action == kForward) {
    auto config = LoadHotkeyConfig();
    const double step = config ? config->step_seconds : 3.0;
    flutter::EncodableMap event;
    event[flutter::EncodableValue("deltaSeconds")] =
        flutter::EncodableValue(step);
    channel_->InvokeMethod("onSeek",
                           std::make_unique<flutter::EncodableValue>(event));
  }
}

void PipController::ToggleMinimizeNoActivate() {
  if (main_window_ == nullptr || !IsWindow(main_window_)) {
    return;
  }
  if (IsIconic(main_window_)) {
    ShowWindow(main_window_, SW_SHOWNOACTIVATE);
  } else {
    ShowWindow(main_window_, SW_SHOWMINNOACTIVE);
  }
  UpdatePassthrough();
}

void PipController::SuspendPassthrough(uint32_t ms) {
  suspended_until_.store(GetTickCount64() + static_cast<uint64_t>(ms));
  UpdatePassthrough();
}

void PipController::NotifySpeedEnd() {
  if (disposed_.load() || channel_ == nullptr) {
    return;
  }
  channel_->InvokeMethod("onSpeedEnd", nullptr);
}

void PipController::UpdatePassthrough() {
  const HWND window = main_window_;
  if (window == nullptr || !IsWindow(window)) {
    passthrough_active_.store(false);
    return;
  }

  const uint64_t suspended_until = suspended_until_.load();
  const bool suspended =
      suspended_until != 0 && GetTickCount64() < suspended_until;
  const bool want = enabled_.load() && pip_mode_.load() &&
                    window_visible_.load() && !capture_mode_.load() &&
                    mouse_passthrough_.load() && !self_foreground_.load() &&
                    !suspended;
  const LONG_PTR owned =
      reinterpret_cast<LONG_PTR>(GetPropW(window, kPassthroughProp));
  if (IsIconic(window)) {
    // Do not run FRAMECHANGED on a minimized window (it can disturb the
    // restore path), but still drop our bits when pass-through must be off
    // so disabling the controller never leaves a transparent window behind.
    if (!want) {
      RemovePassthroughBits(window, owned, false);
    }
    passthrough_active_.store(want);
    return;
  }

  if (want) {
    const LONG_PTR ex = GetWindowLongPtrW(window, GWL_EXSTYLE);
    LONG_PTR add = WS_EX_TRANSPARENT;
    if ((ex & WS_EX_LAYERED) == 0) {
      add |= WS_EX_LAYERED;
    }
    if ((add & ~ex) == 0) {
      // Already transparent, either from us or from an external owner.
      passthrough_active_.store(true);
      return;
    }

    SetWindowLongPtrW(window, GWL_EXSTYLE, ex | add);
    const LONG_PTR actual = GetWindowLongPtrW(window, GWL_EXSTYLE);
    const LONG_PTR added = actual & ~ex;
    if ((added & WS_EX_LAYERED) != 0) {
      // Layered was added here; alpha 255 keeps the picture fully opaque.
      SetLayeredWindowAttributes(window, 0, 255, LWA_ALPHA);
    }
    if (added != 0) {
      SetPropW(window, kPassthroughProp,
               reinterpret_cast<HANDLE>(owned | added));
    }
    SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_FRAMECHANGED);
    passthrough_active_.store(true);
    return;
  }

  if (owned != 0) {
    RemovePassthroughBits(window, owned, true);
  }
  passthrough_active_.store(false);
}

void PipController::NotifyStatus() {
  if (disposed_.load() || !status_subscribed_.load() || channel_ == nullptr) {
    return;
  }
  channel_->InvokeMethod(
      "onStatus", std::make_unique<flutter::EncodableValue>(GetStatus()));
}

void PipController::SetError(const std::wstring& error) {
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    last_error_ = error;
  }
  PostMessage(main_window_, kMsgStatusChanged, 0, 0);
}

void PipController::PostHookMessage(UINT message,
                                    WPARAM wparam,
                                    LPARAM lparam) {
  const HWND hook_window = hook_window_.load();
  if (hook_window != nullptr) {
    PostMessageW(hook_window, message, wparam, lparam);
    return;
  }
  const DWORD thread_id = hook_thread_id_.load();
  if (thread_id != 0) {
    // WM_APP messages posted with PostThreadMessage are not dispatched to the
    // message-only window. If the window does not exist yet, force a real
    // WM_QUIT so the hook thread can still terminate.
    if (message == kMsgForceExit) {
      PostThreadMessageW(thread_id, WM_QUIT, 0, 0);
    } else {
      PostThreadMessageW(thread_id, message, wparam, lparam);
    }
  }
}

void PipController::AcquireSingletonMutex() {
  if (singleton_mutex_ != nullptr) {
    return;
  }
  singleton_mutex_ =
      CreateMutexA(nullptr, FALSE, "PiPControllerSingleton_v13");
  if (singleton_mutex_ == nullptr) {
    SetError(L"创建旧控制器互斥量失败");
    return;
  }
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND old_window = FindWindowA("PiPControllerMainWnd_v13", nullptr);
    if (old_window != nullptr) {
      PostMessageA(old_window, WM_CLOSE, 0, 0);
    }
  }
}

void PipController::ReleaseSingletonMutex() {
  if (singleton_mutex_ != nullptr) {
    CloseHandle(singleton_mutex_);
    singleton_mutex_ = nullptr;
  }
}
