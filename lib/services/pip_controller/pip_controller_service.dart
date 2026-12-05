import 'dart:io';

import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

/// Phase 1 bridge for the in-process Windows PiP controller.
///
/// The native side owns the global keyboard hook and window/foreground gating.
/// Dart owns the settings, status display and (in later phases) player actions.
class PipControllerService {
  PipControllerService._();

  static final PipControllerService instance = PipControllerService._();

  static const MethodChannel _channel =
      MethodChannel('pilinara/pip_controller');

  /// Default seek step for the forward/back hotkeys.
  ///
  /// The native side uses the same 3.0s default and will publish a configured
  /// value through `configure` in a later phase.
  static const double stepSeconds = 3.0;

  final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
  final ValueNotifier<Map<String, dynamic>?> status =
      ValueNotifier<Map<String, dynamic>?>(null);
  final ValueNotifier<String?> lastHotkey = ValueNotifier<String?>(null);

  /// Set by the active PiP player. Cleared when PiP exits.
  void Function(String action)? onAction;
  void Function(double deltaSeconds)? onSeek;
  void Function(double speed)? onSpeedStart;
  void Function()? onSpeedEnd;

  bool _initialized = false;

  bool get _supported => Platform.isWindows;

  Future<void> init() async {
    if (!_supported || _initialized) {
      return;
    }
    _initialized = true;
    _channel.setMethodCallHandler(_onMethodCall);

    final wanted = Pref.pipControllerEnabled;
    enabled.value = wanted;

    try {
      // Reset transient native state after a Dart hot restart.
      await _channel.invokeMethod<void>('setPipMode', false);
      await _channel.invokeMethod<void>('setWindowVisible', true);
      await _channel.invokeMethod<void>('setCaptureMode', false);
      if (wanted) {
        final ok = await setEnabled(true, persist: false);
        if (!ok) {
          enabled.value = false;
          await GStorage.setting.put(
            SettingBoxKey.pipControllerEnabled,
            false,
          );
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
      onSpeedEnd?.call();
    }

    try {
      final ok =
          await _channel.invokeMethod<bool>('setEnabled', value) ?? false;
      if (value && !ok) {
        enabled.value = false;
        if (persist) {
          await GStorage.setting.put(
            SettingBoxKey.pipControllerEnabled,
            false,
          );
        }
        SmartDialog.showToast('画中画控制器启动失败，请查看错误日志');
        await refreshStatus();
        return false;
      }

      enabled.value = value;
      if (persist) {
        await GStorage.setting.put(
          SettingBoxKey.pipControllerEnabled,
          value,
        );
      }
      await refreshStatus();
      return true;
    } catch (e, stack) {
      if (kDebugMode) {
        debugPrint('PipControllerService.setEnabled failed: $e\n$stack');
      }
      enabled.value = false;
      if (persist) {
        await GStorage.setting.put(
          SettingBoxKey.pipControllerEnabled,
          false,
        );
      }
      SmartDialog.showToast('画中画控制器不可用');
      return false;
    }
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

  Future<void> subscribeStatus(bool value) async {
    if (!_supported || !_initialized) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('subscribeStatus', value);
    } catch (_) {}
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
    onSpeedEnd?.call();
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
