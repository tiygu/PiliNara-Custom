#ifndef RUNNER_PIP_CONTROLLER_H_
#define RUNNER_PIP_CONTROLLER_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <future>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>

#include <windows.h>

// In-process replacement for the external PiliNaraPiPController.exe.
//
// Phase 1: hook thread, MethodChannel, master switch.
// Phase 2: play/pause/seek actions.
// Phase 3: long-press speed, minimize/restore, mouse pass-through/unlock.
//
// The full settings UI and legacy config import are Phase 4.
class PipController {
 public:
  PipController(HWND main_window, flutter::BinaryMessenger* messenger);
  ~PipController();

  PipController(const PipController&) = delete;
  PipController& operator=(const PipController&) = delete;

  // Handles custom WM_APP_* messages. Returns true when |message| was consumed.
  bool OnWindowMessage(HWND window,
                       UINT message,
                       WPARAM wparam,
                       LPARAM lparam,
                       LRESULT* result);

  // Stops the hook thread and releases OS resources. Safe to call twice.
  void Dispose();

 private:
  enum Action : int {
    kToggle = 0,
    kPause,
    kPlay,
    kBack,
    kForward,
    kMinimize,
    kUnlock,
    kActionCount,
  };

  struct HotkeyBinding {
    UINT mods = 0;
    UINT vk = 0;
  };

  struct HotkeyConfig {
    std::array<HotkeyBinding, 7> bindings{};
    std::wstring foreground_filter;
    double step_seconds = 3.0;
    int longpress_ms = 280;
    double long_speed = 2.0;
    // Off by default: another program's SendInput would otherwise be swallowed
    // (macro tools, on-screen keyboards, remote desktop, accessibility input).
    bool accept_injected = false;
  };

  enum class HookDecision { kPass, kSwallow };

  // Messages posted by the hook thread to the platform thread.
  static constexpr UINT kMsgHookExited = WM_APP + 0x510;
  static constexpr UINT kMsgHotkey = WM_APP + 0x511;
  static constexpr UINT kMsgStatusChanged = WM_APP + 0x512;
  static constexpr UINT kMsgUpdatePassthrough = WM_APP + 0x513;
  static constexpr UINT kMsgSpeedStart = WM_APP + 0x514;
  static constexpr UINT kMsgSpeedEnd = WM_APP + 0x515;
  static constexpr UINT kMsgCapture = WM_APP + 0x516;
  static constexpr UINT kMsgCaptureCancelled = WM_APP + 0x517;

  // Messages sent to the hook thread message window.
  static constexpr UINT kMsgSetEnabled = WM_APP + 0x520;
  static constexpr UINT kMsgSetCapture = WM_APP + 0x521;
  static constexpr UINT kMsgRecomputeFilter = WM_APP + 0x522;
  static constexpr UINT kMsgForceExit = WM_APP + 0x523;
  static constexpr UINT kMsgUpdateMouseHook = WM_APP + 0x524;

  static constexpr UINT_PTR kRetireTimerId = 0x5043;
  static constexpr UINT_PTR kPassthroughTimerId = 0x5045;
  static constexpr UINT_PTR kLongPressTimerId = 0x5046;
  static constexpr UINT kRetireTimeoutMs = 1500;
  static constexpr UINT kPassthroughIntervalMs = 1000;
  static constexpr UINT kUnlockSuspendMs = 20000;
  // A tap whose keydown starts this soon after a boost release is switch
  // bounce from the same physical release, not a new short press.
  static constexpr uint64_t kBoostReleaseBounceMs = 200;

  static LRESULT CALLBACK HookProc(int code, WPARAM wparam, LPARAM lparam);
  static LRESULT CALLBACK MouseHookProc(int code, WPARAM wparam, LPARAM lparam);
  static LRESULT CALLBACK HookWindowProc(HWND window,
                                         UINT message,
                                         WPARAM wparam,
                                         LPARAM lparam);
  static void CALLBACK WinEventProc(HWINEVENTHOOK hook,
                                    DWORD event,
                                    HWND hwnd,
                                    LONG id_object,
                                    LONG id_child,
                                    DWORD event_thread,
                                    DWORD event_time);

  LRESULT HandleKeyboardHook(int code, WPARAM wparam, LPARAM lparam);
  LRESULT HandleMouseHook(int code, WPARAM wparam, LPARAM lparam);

  // Shared gating + action dispatch for one physical key press. Returns whether
  // the event must be swallowed (and the hook state updated) or passed on.
  HookDecision HandleKeyDown(UINT vk, bool injected);

  // Finishes an action started on keydown and returns true when the matching
  // keyup must be swallowed too (symmetric swallow, prevents sticky keys).
  bool SwallowKeyUp(UINT vk);

  // Hook thread only. WH_MOUSE_LL fires for every mouse move system-wide, so
  // the hook is only installed while a mouse button is actually bound or while
  // capture mode is waiting for one.
  void UpdateMouseHook();

  static bool IsMouseVk(UINT vk) {
    return vk == VK_LBUTTON || vk == VK_RBUTTON || vk == VK_MBUTTON ||
           vk == VK_XBUTTON1 || vk == VK_XBUTTON2;
  }

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool SetEnabled(bool enabled);
  bool StartHookThread();
  void StopHookThread(bool force);
  void HookThreadMain(uint64_t generation,
                      std::shared_ptr<std::promise<bool>> ready);
  void OnHookExited(uint64_t generation);
  void DispatchHotkey(int action, bool is_up);

  void ToggleMinimizeNoActivate();
  void SuspendPassthrough(uint32_t ms);
  void UpdatePassthrough();
  void NotifySpeedEnd();

  void SetPipMode(bool value);
  void SetWindowVisible(bool value);
  void SetCaptureMode(bool value);
  void Configure(const flutter::EncodableMap& config);

  void RefreshForegroundCache();
  bool MatchesForegroundFilter(const std::wstring& process_name,
                               const std::wstring& filter) const;
  static UINT CurrentModifiers();
  static bool IsModifierKey(UINT vk);
  static std::wstring GetProcessBaseName(DWORD pid);
  static std::wstring ToLower(std::wstring value);
  static std::wstring Trim(std::wstring value);

  std::shared_ptr<const HotkeyConfig> LoadHotkeyConfig() const {
    std::lock_guard<std::mutex> lock(config_mutex_);
    return hotkey_config_;
  }
  void StoreHotkeyConfig(std::shared_ptr<const HotkeyConfig> config) {
    std::lock_guard<std::mutex> lock(config_mutex_);
    hotkey_config_ = std::move(config);
  }

  void PostHookMessage(UINT message, WPARAM wparam, LPARAM lparam);
  flutter::EncodableMap GetStatus() const;
  void NotifyStatus();
  void SetError(const std::wstring& error);
  void AcquireSingletonMutex();
  void ReleaseSingletonMutex();
  bool IsHookThreadAlive() const { return hook_running_.load(); }

  HWND main_window_ = nullptr;
  DWORD main_pid_ = 0;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::atomic<bool> status_subscribed_{false};
  std::atomic<bool> disposed_{false};

  // Published to the hook thread; read on every key event.
  std::atomic<bool> enabled_{false};
  std::atomic<bool> pip_mode_{false};
  std::atomic<bool> window_visible_{true};
  std::atomic<bool> capture_mode_{false};
  std::atomic<bool> self_foreground_{false};
  std::atomic<bool> foreground_matches_{true};
  std::atomic<HWND> cached_foreground_{nullptr};

  std::atomic<bool> mouse_passthrough_{true};
  std::atomic<bool> passthrough_active_{false};
  std::atomic<uint64_t> suspended_until_{0};

  mutable std::mutex config_mutex_;
  std::shared_ptr<const HotkeyConfig> hotkey_config_;

  mutable std::mutex status_mutex_;
  std::wstring foreground_process_;
  std::wstring last_external_foreground_;
  std::wstring last_error_;

  // Hook thread state.
  std::thread hook_thread_;
  std::atomic<bool> hook_running_{false};
  std::atomic<bool> hook_installed_{false};
  std::atomic<HWND> hook_window_{nullptr};
  std::atomic<DWORD> hook_thread_id_{0};
  uint64_t hook_generation_ = 0;
  std::atomic<uint64_t> generation_counter_{0};

  // Singleton mutex shared with the legacy external controller.
  HANDLE singleton_mutex_ = nullptr;

  // Hook-thread-only state (never read from the platform thread).
  // VK -> action index, kept until the matching keyup is swallowed.
  std::unordered_map<UINT, int> suppressed_vks_;
  std::unordered_set<UINT> active_vks_;
  // A forward press is either a tap seek or a long-press boost, never both.
  // This phase is the single authority for that mutual exclusion: the timer
  // can only enter kBoosting from kPressed, and a release in kBoosting only
  // posts kMsgSpeedEnd. The alternates can never both fire for one press.
  enum class ForwardPhase {
    kIdle,      // no forward press is being tracked
    kPressed,   // down, long-press timer pending: a release is a tap seek
    kBoosting,  // the timer fired: a release only ends the boost
  };
  ForwardPhase forward_phase_ = ForwardPhase::kIdle;
  UINT long_press_vk_ = 0;
  // When the current forward hold began, used to classify the release even if
  // the low-priority WM_TIMER delivery lost the race against the keyup.
  uint64_t long_press_start_tick_ = 0;
  UINT long_press_threshold_ms_ = 0;
  // When the last forward speed boost ended. Used to drop a bounce tap that
  // arrives just after the release instead of turning it into a seek.
  uint64_t boost_end_tick_ = 0;
  bool retiring_ = false;
  HHOOK keyboard_hook_ = nullptr;
  // Hook thread only.
  HHOOK mouse_hook_ = nullptr;
  // Mirrors mouse_hook_ for GetStatus(), which runs on the platform thread.
  std::atomic<bool> mouse_hook_installed_{false};
  HWINEVENTHOOK win_event_hook_ = nullptr;
  HINSTANCE instance_ = nullptr;
};

#endif  // RUNNER_PIP_CONTROLLER_H_
