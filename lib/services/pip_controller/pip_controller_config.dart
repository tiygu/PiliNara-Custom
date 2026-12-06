import 'pip_hotkey.dart';

/// Action order must match the native `PipController::Action` enum.
const List<String> pipActionOrder = <String>[
  'toggle',
  'pause',
  'play',
  'back',
  'forward',
  'minimize',
  'unlock',
];

const Map<String, String> pipActionLabels = <String, String>{
  'toggle': '播放/暂停切换',
  'pause': '暂停',
  'play': '播放',
  'back': '后退',
  'forward': '前进 / 长按倍速',
  'minimize': '最小化/恢复画中画',
  'unlock': '临时解除鼠标穿透',
};

/// Defaults match the legacy controller's shipped config.ini.
const Map<String, String> pipDefaultHotkeys = <String, String>{
  'toggle': 'Backtick',
  'pause': '',
  'play': '',
  'back': 'Left',
  'forward': 'Right',
  'minimize': 'RightBracket',
  'unlock': 'LeftBracket',
};

class PipControllerConfig {
  const PipControllerConfig({
    required this.hotkeys,
    required this.longPressMs,
    required this.stepSeconds,
    required this.longSpeed,
    required this.foregroundProcess,
    required this.mousePassthrough,
    this.acceptInjected = false,
  });

  final Map<String, String> hotkeys;
  final int longPressMs;
  final double stepSeconds;
  final double longSpeed;
  final String foregroundProcess;
  final bool mousePassthrough;

  /// Also match synthetic input produced by other programs (macro tools,
  /// on-screen keyboards, remote desktop). Off by default because it lets any
  /// SendInput be swallowed by the PiP controller.
  final bool acceptInjected;

  static const PipControllerConfig defaults = PipControllerConfig(
    hotkeys: pipDefaultHotkeys,
    longPressMs: 280,
    stepSeconds: 3.0,
    longSpeed: 2.0,
    foregroundProcess: '',
    mousePassthrough: true,
  );

  PipControllerConfig copyWith({
    Map<String, String>? hotkeys,
    int? longPressMs,
    double? stepSeconds,
    double? longSpeed,
    String? foregroundProcess,
    bool? mousePassthrough,
    bool? acceptInjected,
  }) {
    return PipControllerConfig(
      hotkeys: hotkeys ?? this.hotkeys,
      longPressMs: longPressMs ?? this.longPressMs,
      stepSeconds: stepSeconds ?? this.stepSeconds,
      longSpeed: longSpeed ?? this.longSpeed,
      foregroundProcess: foregroundProcess ?? this.foregroundProcess,
      mousePassthrough: mousePassthrough ?? this.mousePassthrough,
      acceptInjected: acceptInjected ?? this.acceptInjected,
    );
  }

  /// Clamps ranges, drops invalid bindings and clears later duplicates.
  PipControllerConfig normalized() {
    final result = <String, String>{};
    final used = <(int, int)>{};
    for (final action in pipActionOrder) {
      final hotkey = parsePipHotkey(hotkeys[action] ?? '');
      if (hotkey.isEmpty) {
        result[action] = '';
        continue;
      }
      final key = (hotkey.mods, hotkey.vk);
      if (used.contains(key)) {
        result[action] = '';
        continue;
      }
      used.add(key);
      result[action] = formatPipHotkey(hotkey);
    }
    return PipControllerConfig(
      hotkeys: result,
      longPressMs: longPressMs.clamp(100, 2000).toInt(),
      stepSeconds: stepSeconds.clamp(1.0, 30.0).toDouble(),
      longSpeed: longSpeed.clamp(1.0, 5.0).toDouble(),
      foregroundProcess: foregroundProcess.trim(),
      mousePassthrough: mousePassthrough,
      acceptInjected: acceptInjected,
    );
  }

  Map<String, dynamic> toChannelMap() {
    final bindings = <Map<String, int>>[];
    for (final action in pipActionOrder) {
      final hotkey = parsePipHotkey(hotkeys[action] ?? '');
      bindings.add({'mods': hotkey.mods, 'vk': hotkey.vk});
    }
    return {
      'hotkeys': bindings,
      'foregroundProcess': foregroundProcess,
      'step': stepSeconds,
      'longpressMs': longPressMs,
      'longSpeed': longSpeed,
      'mousePassthrough': mousePassthrough,
      'acceptInjected': acceptInjected,
    };
  }

  /// Parses the legacy `config.ini` ([hotkeys] / [options]).
  ///
  /// Returns null when no known key was found.
  static PipControllerConfig? parseLegacy(String text) {
    final hotkeys = Map<String, String>.of(pipDefaultHotkeys);
    var longPressMs = defaults.longPressMs;
    var stepSeconds = defaults.stepSeconds;
    var longSpeed = defaults.longSpeed;
    var foregroundProcess = defaults.foregroundProcess;
    var mousePassthrough = defaults.mousePassthrough;
    var acceptInjected = defaults.acceptInjected;
    var found = false;
    String? section;

    for (var line in text.replaceFirst('\uFEFF', '').split(RegExp(r'\r?\n'))) {
      line = line.trim();
      if (line.isEmpty || line.startsWith(';') || line.startsWith('#')) {
        continue;
      }
      if (line.startsWith('[') && line.endsWith(']')) {
        section = line.substring(1, line.length - 1).trim().toLowerCase();
        continue;
      }
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final key = line.substring(0, eq).trim().toLowerCase();
      var value = line.substring(eq + 1).trim();
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
              (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1).trim();
      }

      if (section == 'hotkeys') {
        if (!pipActionOrder.contains(key)) continue;
        final hotkey = parsePipHotkey(value);
        hotkeys[key] = hotkey.isEmpty ? '' : formatPipHotkey(hotkey);
        found = true;
      } else if (section == 'options') {
        switch (key) {
          case 'longpress_ms':
            longPressMs = int.tryParse(value) ?? longPressMs;
            found = true;
          case 'step':
            stepSeconds = double.tryParse(value) ?? stepSeconds;
            found = true;
          case 'longspeed':
            longSpeed = double.tryParse(value) ?? longSpeed;
            found = true;
          case 'foreground_process':
            foregroundProcess = value;
            found = true;
          case 'mouse_passthrough':
            mousePassthrough = _parseBool(value, mousePassthrough);
            found = true;
        }
      }
    }

    if (!found) return null;
    return PipControllerConfig(
      hotkeys: hotkeys,
      longPressMs: longPressMs,
      stepSeconds: stepSeconds,
      longSpeed: longSpeed,
      foregroundProcess: foregroundProcess,
      mousePassthrough: mousePassthrough,
      acceptInjected: acceptInjected,
    ).normalized();
  }

  static bool _parseBool(String value, bool fallback) {
    switch (value.trim().toLowerCase()) {
      case '1':
      case 'true':
      case 'yes':
      case 'on':
        return true;
      case '0':
      case 'false':
      case 'no':
      case 'off':
        return false;
      default:
        return fallback;
    }
  }
}
