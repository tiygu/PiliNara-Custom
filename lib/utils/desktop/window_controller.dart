import 'dart:async' show Timer;
import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/services/logger.dart';
import 'package:PiliPlus/services/pip_controller/pip_controller_service.dart';
import 'package:PiliPlus/utils/desktop/tray_controller.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:nativeapi/nativeapi.dart' as nativeapi;
import 'package:window_manager/window_manager.dart';

class WindowController {
  WindowController._();
  static WindowController get instance => _instance;
  static final WindowController _instance = WindowController._();

  int? _windowId;
  nativeapi.Window? _window;
  nativeapi.Window? get window => _window;

  Future<nativeapi.Window?>? _resolveFuture;
  bool _disposed = false;

  double? _opacity;

  final _setting = GStorage.setting;
  bool _isMaximized = false;
  set windowMaximizedPref(bool value) {
    _setting.put(SettingBoxKey.isWindowMaximized, value);
  }

  Timer? _moveTimer;
  Timer? _resizeTimer;
  static const _kDuration = Duration(milliseconds: 200);

  late bool minimizeOnExit = Pref.minimizeOnExit;
  late bool pauseOnMinimize = Pref.pauseOnMinimize;
  late bool isPlaying = false;

  void init() {
    if (_window == null) {
      ensureWindow();
    }
  }

  /// Resolves and binds the current window, at most once.
  ///
  /// [WindowManager.getCurrent] is backed by `GetActiveWindow()` on Windows,
  /// which cannot see a window that is still hidden at startup — and the
  /// Windows runner deliberately leaves showing the window to Dart. Fall back
  /// to the HWND exposed by the in-process PiP controller, so startup, the tray
  /// menu and `bilibili://` links always have a window to act on.
  Future<nativeapi.Window?> ensureWindow() {
    if (_window != null) {
      return Future<nativeapi.Window?>.value(_window);
    }
    return _resolveFuture ??= _resolveWindow();
  }

  Future<nativeapi.Window?> _resolveWindow() async {
    try {
      nativeapi.Window? window = WindowManager.instance.getCurrent();
      if (window == null && Platform.isWindows) {
        final handle = await PipControllerService.instance
            .getMainWindowHandle();
        if (handle != null && handle != 0) {
          window = nativeapi.Window.createWithNativeWindow(
            ffi.Pointer<ffi.Void>.fromAddress(handle),
          );
        }
      }
      if (window == null) {
        logger.w(
          'Desktop window unavailable: could not resolve the main window'
          '${Platform.isWindows ? ' (including the native HWND fallback)' : ''}. '
          'The main window cannot be shown.',
        );
        return null;
      }
      _bindWindow(window);
      return window;
    } catch (e, stack) {
      logger.e(
        'Failed to resolve the desktop window',
        error: e,
        stackTrace: stack,
      );
      return null;
    }
  }

  void _bindWindow(nativeapi.Window window) {
    if (_disposed || identical(_window, window)) {
      return;
    }
    _window = window;
    _windowId = window.addListener(_windowListener);
    _isMaximized = window.isMaximized;
  }

  void _windowListener(WindowEvent event) {
    switch (event) {
      case WindowFocusedEvent():
        // https://github.com/leanflutter/window_manager/issues/571
        _setOpacityOnWindows(1.0);
        break;
      case WindowBlurredEvent():
        break;
      case WindowMinimizedEvent():
        break;
      case WindowMaximizedEvent():
        windowMaximizedPref = _isMaximized = true;
        break;
      case WindowRestoredEvent():
        if (_isMaximized) {
          windowMaximizedPref = _isMaximized = false;
        }
        break;
      case WindowMovedEvent():
        _moveTimer?.cancel();
        _moveTimer = Timer(_kDuration, onWindowMoved);
        break;
      case WindowResizedEvent():
        _resizeTimer?.cancel();
        _resizeTimer = Timer(_kDuration, onWindowResized);
        break;
      case WindowCreatedEvent():
        break;
      case WindowClosedEvent():
        break;
      case WindowEnteredFullScreenEvent():
        break;
      case WindowExitedFullScreenEvent():
        break;
      case WindowCloseRequestedEvent():
        event.request.cancel();
        if (TrayController.instance.showTrayIcon && minimizeOnExit) {
          _hide();
        } else {
          onClose();
        }
        break;
      case WindowPropertyChangedEvent():
        break;
      case WindowOcclusionChangedEvent():
        break;
      case nativeapi.WindowDockedEvent():
        break;
      case nativeapi.WindowUndockedEvent():
        break;
    }
  }

  void onWindowMoved() {
    final window = _window;
    if (window == null) return;
    // 全屏/最大化时窗口几何由合成器决定，写进配置会在下次启动被当成
    // 普通窗口尺寸恢复（phosh 等面板会因此被压住）。
    if (window.isFullScreen || window.isMaximized) return;
    if (PlPlayerController.instance?.updatePipBounds(window) ?? false) {
      return;
    }
    final position = window.position;
    _setting.put(SettingBoxKey.windowPosition, [position.x, position.y]);
  }

  void onWindowResized() {
    final window = _window;
    if (window == null) return;
    // 同上：全屏/最大化的尺寸不是用户设定的窗口尺寸。
    if (window.isFullScreen || window.isMaximized) return;
    if (PlPlayerController.instance?.updatePipBounds(window) ?? false) {
      return;
    }
    final bounds = window.bounds;
    _setting.putAll({
      SettingBoxKey.windowSize: [bounds.width, bounds.height],
      SettingBoxKey.windowPosition: [bounds.x, bounds.y],
    });
  }

  void _playIfNeeded() {
    if (pauseOnMinimize && isPlaying) {
      PlPlayerController.instance?.play();
    }
  }

  void _pauseIfNeeded() {
    if (pauseOnMinimize) {
      if (PlPlayerController.instance case final player?) {
        if (isPlaying = player.playerStatus.isPlaying) {
          player.pause();
        }
      } else {
        isPlaying = false;
      }
    }
  }

  Future<void> onClose() async {
    await PipControllerService.instance.dispose();
    await GStorage.compact();
    await GStorage.close();
    TrayController.instance.dispose();
    DeviceUtils.exitApp();
  }

  void _setOpacityOnWindows(double opacity) {
    if (Platform.isWindows && _opacity != opacity) {
      _opacity = opacity;
      _window?.opacity = opacity;
    }
  }

  void _hide() {
    _pauseIfNeeded();
    PipControllerService.instance.setWindowVisible(false);
    // https://github.com/leanflutter/window_manager/issues/571
    _setOpacityOnWindows(0.0);
    _window?.hide();
  }

  void show() {
    // _hide() 在 Windows 上会把窗口 opacity 设为 0（规避白屏闪烁）。
    // 这里必须显式恢复，不能只依赖 WindowFocusedEvent：当前台是独占全屏
    // 游戏时 SetForegroundWindow 可能失败，窗口会可见但完全透明。
    _setOpacityOnWindows(1.0);
    _window
      ?..show()
      ..focus();
    PipControllerService.instance.setWindowVisible(true);
    _playIfNeeded();
  }

  void toggleVisibility() {
    final window = _window;
    if (window == null) return;
    // 窗口可能处于“可见但 opacity=0”的异常状态；此时应直接 show()
    // 恢复透明度，而不是再 hide() 一次。
    if (window.isVisible && _opacity != 0.0) {
      _hide();
    } else {
      show();
    }
  }

  void dispose() {
    _disposed = true;
    _moveTimer?.cancel();
    _resizeTimer?.cancel();
    final window = _window;
    final windowId = _windowId;
    if (window != null && windowId != null) {
      window.removeListener(windowId);
    }
    _window = null;
    _windowId = null;
  }
}
