import 'dart:io';

import 'package:PiliPlus/services/pip_controller/pip_controller_config.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

/// Bridge for the in-process Windows PiP controller.
///
/// The native side owns the global keyboard hook, window/foreground gating and
/// mouse pass-through; Dart owns the settings, status display and playback
/// actions.
class PipControllerService {
  PipControllerService._();

  static final PipControllerService instance = PipControllerService._();

  static const MethodChannel _channel =
      MethodChannel('pilinara/pip_controller');

  final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
  final ValueNotifier<Map<String, dynamic>?> status =
      ValueNotifier<Map<String, dynamic>?>(null);
  final ValueNotifier<String?> lastHotkey = ValueNotifier<String?>(null);
  final ValueNotifier<PipControllerConfig> config =
      ValueNotifier<PipControllerConfig>(PipControllerConfig.defaults);

  /// Set by the active PiP player. Cleared when PiP exits.
  void Function(String action)? onAction;
  void Function(double deltaSeconds)? onSeek;
  void Function(double speed)? onSpeedStart;
  void Function()? onSpeedEnd;

  /// Set by the settings page while capturing a hotkey.
  void Function(int modifiers, int vk)? onCaptured;
  void Function()? onCaptureCancelled;

  bool _initialized = false;
  bool _capturing = false;
  String? _captureAction;

  bool get _supported => Platform.isWindows;

  bool get isCapturing => _capturing;
  String? get captureAction => _captureAction;

  double get stepSeconds => config.value.stepSeconds;

  Future<void> init() async {
    if (!_supported || _initialized) {
      return;
    }
    _initialized = true;
    _channel.setMethodCallHandler(_onMethodCall);

    config.value = PipControllerConfig(
      hotkeys: Pref.pipControllerHotkeys,
      longPressMs: Pref.pipControllerLongPressMs,
      stepSeconds: Pref.pipControllerStep,
      longSpeed: Pref.pipControllerLongSpeed,
      foregroundProcess: Pref.pipControllerForeground,
      mousePassthrough: Pref.pipControllerMousePassthrough,
      acceptInjected: Pref.pipControllerAcceptInjected,
    ).normalized();

    final wanted = Pref.pipControllerEnabled;
    enabled.value = wanted;

    try {
      await _applyNativeConfig();
      // Reset transient native state after a Dart hot restart.
      await _channel.invokeMethod<void>('setPipMode', false);
      await _channel.invokeMethod<void>('setWindowVisible', true);
      await _channel.invokeMethod<void>('setCaptureMode', false);
      if (wanted) {
        final ok = await setEnabled(true, persist: false);
        if (!ok) {
          enabled.value = false;
          await Pref.setPipControllerEnabled(false);
        }
      } else {
        await _channel.invokeMethod<bool>('setEnabled', false);
      }
      await refreshStatus();
    } catch (e, stack) {
      if (kDebugMode) {
        debugPrint('PipControllerService.init failed: $e\n$stack');
      }
      enabled.value = false;
    }
  }

  Future<bool> setEnabled(bool value, {bool persist = true}) async {
    if (!_supported) {
      return false;
    }

    if (!value) {
      _cancelCaptureInternal(notify: true);
      onSpeedEnd?.call();
    }

    try {
      if (value) {
        await _applyNativeConfig();
      }
      final ok =
          await _channel.invokeMethod<bool>('setEnabled', value) ?? false;
      if (value && !ok) {
        enabled.value = false;
        if (persist) {
          await Pref.setPipControllerEnabled(false);
        }
        SmartDialog.showToast('画中画控制器启动失败，请查看错误日志');
        await refreshStatus();
        return false;
      }

      enabled.value = value;
      if (persist) {
        await Pref.setPipControllerEnabled(value);
      }
      await refreshStatus();
      return true;
    } catch (e, stack) {
      if (kDebugMode) {
        debugPrint('PipControllerService.setEnabled failed: $e\n$stack');
      }
      enabled.value = false;
      if (persist) {
        await Pref.setPipControllerEnabled(false);
      }
      SmartDialog.showToast('画中画控制器不可用');
      return false;
    }
  }

  /// Persists and applies a settings-page change. Returns the normalized
  /// configuration that was actually stored.
  Future<PipControllerConfig> applyConfig(PipControllerConfig next) async {
    final normalized = next.normalized();
    config.value = normalized;
    await _saveConfig(normalized);
    if (_supported && _initialized) {
      final ok = await _applyNativeConfig();
      if (!ok) {
        SmartDialog.showToast('快捷键配置应用失败，将在下次启动时重试');
      }
    }
    return normalized;
  }

  Future<void> setPipMode(bool value) async {
    if (!_supported || !_initialized) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('setPipMode', value);
    } catch (_) {}
  }

  Future<void> setWindowVisible(bool value) async {
    if (!_supported || !_initialized) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('setWindowVisible', value);
    } catch (_) {}
  }

  Future<void> setCaptureMode(bool value) async {
    if (!_supported || !_initialized) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('setCaptureMode', value);
    } catch (_) {}
  }

  Future<bool> beginCapture(String action) async {
    if (!_supported || !_initialized || !enabled.value) {
      return false;
    }
    if (status.value?['hookInstalled'] != true) {
      await refreshStatus();
      if (status.value?['hookInstalled'] != true) {
        return false;
      }
    }
    // Set the Dart-side flag before the native call so a very fast key press
    // cannot be dropped between the two.
    _capturing = true;
    _captureAction = action;
    try {
      await _channel.invokeMethod<void>('setCaptureMode', true);
      if (!_capturing) {
        // The dialog was cancelled while the channel call was in flight.
        await _channel.invokeMethod<void>('setCaptureMode', false);
        return false;
      }
      return true;
    } catch (_) {
      _resetCapture();
      return false;
    }
  }

  Future<void> cancelCapture() async {
    _resetCapture();
    if (!_supported || !_initialized) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('setCaptureMode', false);
    } catch (_) {}
  }

  Future<void> subscribeStatus(bool value) async {
    if (!_supported || !_initialized) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('subscribeStatus', value);
    } catch (_) {}
  }

  /// Returns the HWND of the runner's main window.
  ///
  /// The native runner creates the window hidden and expects Dart to show it,
  /// but `WindowManager.getCurrent()` cannot see a window that has never been
  /// active. This channel method is the fallback used to adopt that window.
  Future<int?> getMainWindowHandle() async {
    if (!_supported) {
      return null;
    }
    try {
      return await _channel.invokeMethod<int>('getMainWindowHandle');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('PipControllerService.getMainWindowHandle failed: $e');
      }
      return null;
    }
  }

  Future<void> refreshStatus() async {
    if (!_supported || !_initialized) {
      return;
    }
    try {
      final result = await _channel.invokeMethod<Map<Object?, Object?>>(
        'getStatus',
      );
      if (result != null) {
        status.value = <String, dynamic>{
          for (final entry in result.entries)
            entry.key.toString(): entry.value,
        };
      }
    } catch (_) {}
  }

  Future<void> dispose() async {
    if (!_supported || !_initialized) {
      return;
    }
    _cancelCaptureInternal(notify: true);
    onSpeedEnd?.call();
    onCaptured = null;
    onCaptureCancelled = null;
    onAction = null;
    onSeek = null;
    onSpeedStart = null;
    onSpeedEnd = null;
    try {
      await _channel.invokeMethod<bool>('setEnabled', false);
      await _channel.invokeMethod<void>('dispose');
    } catch (_) {}
    _initialized = false;
  }

  Future<bool> _applyNativeConfig() async {
    if (!_supported || !_initialized) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>(
            'configure',
            config.value.toChannelMap(),
          ) ??
          false;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('PipControllerService.configure failed: $e');
      }
      return false;
    }
  }

  Future<void> _saveConfig(PipControllerConfig value) async {
    await Future.wait([
      Pref.setPipControllerHotkeys(value.hotkeys),
      Pref.setPipControllerLongPressMs(value.longPressMs),
      Pref.setPipControllerStep(value.stepSeconds),
      Pref.setPipControllerLongSpeed(value.longSpeed),
      Pref.setPipControllerForeground(value.foregroundProcess),
      Pref.setPipControllerMousePassthrough(value.mousePassthrough),
      Pref.setPipControllerAcceptInjected(value.acceptInjected),
    ]);
  }

  void _resetCapture() {
    _capturing = false;
    _captureAction = null;
  }

  void _cancelCaptureInternal({required bool notify}) {
    if (!_capturing) return;
    _resetCapture();
    if (notify) {
      onCaptureCancelled?.call();
    }
  }

  Future<void> _onMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'onHotkey': {
        final args = call.arguments;
        final action = args is Map ? args['action']?.toString() : null;
        if (action != null) {
          lastHotkey.value = action;
          if (kDebugMode) {
            debugPrint('PiP controller hotkey: $action');
          }
        }
        break;
      }
      case 'onAction': {
        final args = call.arguments;
        final action = args is Map ? args['action']?.toString() : null;
        if (action != null) {
          onAction?.call(action);
        }
        break;
      }
      case 'onSeek': {
        final args = call.arguments;
        final value = args is Map ? args['deltaSeconds'] : null;
        final delta = value is num ? value.toDouble() : 0.0;
        if (delta != 0) {
          onSeek?.call(delta);
        }
        break;
      }
      case 'onSpeedStart': {
        final args = call.arguments;
        final value = args is Map ? args['speed'] : null;
        final speed = value is num ? value.toDouble() : 0.0;
        if (speed > 0) {
          onSpeedStart?.call(speed);
        }
        break;
      }
      case 'onSpeedEnd': {
        onSpeedEnd?.call();
        break;
      }
      case 'onCapture': {
        if (!_capturing) break;
        final args = call.arguments;
        final mods = args is Map ? args['modifiers'] : null;
        final vk = args is Map ? args['vk'] : null;
        final modifiers = mods is num ? mods.toInt() : 0;
        final key = vk is num ? vk.toInt() : 0;
        _resetCapture();
        onCaptured?.call(modifiers, key);
        break;
      }
      case 'onCaptureCancelled': {
        if (!_capturing) break;
        _resetCapture();
        onCaptureCancelled?.call();
        break;
      }
      case 'onStatus': {
        final args = call.arguments;
        if (args is Map) {
          status.value = <String, dynamic>{
            for (final entry in args.entries)
              entry.key.toString(): entry.value,
          };
        }
        break;
      }
      case 'onError': {
        final args = call.arguments;
        final message = args is Map ? args['message']?.toString() : null;
        if (message != null) {
          SmartDialog.showToast(message);
        }
        break;
      }
    }
  }
}
