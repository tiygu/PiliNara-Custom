/// Hotkey parsing/formatting for the in-process PiP controller.
///
/// The string format matches the legacy controller's config.ini:
/// `Ctrl+Alt+Left`, `Backtick`, `F5`, `VK0D`, ...
library;

class PipHotkey {
  const PipHotkey(this.mods, this.vk);

  final int mods;
  final int vk;

  bool get isEmpty => vk == 0;

  bool sameAs(PipHotkey other) => mods == other.mods && vk == other.vk;

  @override
  bool operator ==(Object other) => other is PipHotkey && sameAs(other);

  @override
  int get hashCode => Object.hash(mods, vk);

  @override
  String toString() => formatPipHotkey(this);
}

const int pipModCtrl = 1;
const int pipModAlt = 2;
const int pipModShift = 4;
const int pipModWin = 8;

/// VK -> canonical display name. Names match the legacy controller so
/// config.ini round-trips without surprises.
final Map<int, String> pipVkNames = _buildVkNames();

Map<int, String> _buildVkNames() {
  final map = <int, String>{};
  for (var c = 0x30; c <= 0x39; c++) {
    map[c] = String.fromCharCode(c);
  }
  for (var c = 0x41; c <= 0x5A; c++) {
    map[c] = String.fromCharCode(c);
  }
  for (var i = 0; i < 24; i++) {
    map[0x70 + i] = 'F${i + 1}';
  }
  for (var i = 0; i < 10; i++) {
    map[0x60 + i] = 'Numpad$i';
  }
  map.addAll(const {
    0x08: 'Backspace',
    0x09: 'Tab',
    0x0D: 'Enter',
    0x1B: 'Esc',
    0x20: 'Space',
    0x21: 'PageUp',
    0x22: 'PageDown',
    0x23: 'End',
    0x24: 'Home',
    0x25: 'Left',
    0x26: 'Up',
    0x27: 'Right',
    0x28: 'Down',
    0x2D: 'Insert',
    0x2E: 'Delete',
    0x6A: 'Multiply',
    0x6B: 'Add',
    0x6D: 'Subtract',
    0x6E: 'Decimal',
    0x6F: 'Divide',
    0xB0: 'MediaNext',
    0xB1: 'MediaPrev',
    0xB2: 'MediaStop',
    0xB3: 'MediaPlayPause',
    0xBA: 'Semicolon',
    0xBB: 'Equal',
    0xBC: 'Comma',
    0xBD: 'Minus',
    0xBE: 'Period',
    0xBF: 'Slash',
    0xC0: 'Backtick',
    0xDB: 'LeftBracket',
    0xDC: 'Backslash',
    0xDD: 'RightBracket',
    0xDE: 'Quote',
    0xDF: 'OEM8',
    0x01: 'LButton',
    0x02: 'RButton',
    0x04: 'MButton',
    0x05: 'XButton1',
    0x06: 'XButton2',
  });
  return map;
}

final Map<String, int> _keyNameToVk = () {
  final map = <String, int>{};
  for (final entry in pipVkNames.entries) {
    map[entry.value.toLowerCase()] = entry.key;
  }
  // Aliases accepted by the legacy parser.
  map['escape'] = 0x1B;
  map['return'] = 0x0D;
  map['plus'] = 0xBB;
  return map;
}();

PipHotkey parsePipHotkey(String text) {
  if (text.trim().isEmpty) {
    return const PipHotkey(0, 0);
  }
  var mods = 0;
  var vk = 0;
  for (final raw in text.split('+')) {
    final token = raw.trim();
    if (token.isEmpty) continue;
    switch (token.toLowerCase()) {
      case 'ctrl':
      case 'control':
        mods |= pipModCtrl;
        continue;
      case 'alt':
        mods |= pipModAlt;
        continue;
      case 'shift':
        mods |= pipModShift;
        continue;
      case 'win':
      case 'windows':
        mods |= pipModWin;
        continue;
    }
    vk = _parseKeyToken(token);
  }
  return PipHotkey(mods, vk);
}

int _parseKeyToken(String token) {
  if (token.length == 1) {
    final code = token.toUpperCase().codeUnitAt(0);
    if ((code >= 0x30 && code <= 0x39) || (code >= 0x41 && code <= 0x5A)) {
      return code;
    }
  }
  final fKey = RegExp(r'^[fF](\d{1,2})$').firstMatch(token);
  if (fKey != null) {
    final n = int.tryParse(fKey.group(1)!);
    if (n != null && n >= 1 && n <= 24) {
      return 0x70 + n - 1;
    }
  }
  final hex = RegExp(r'^(?:[vV][kK]|0[xX])([0-9a-fA-F]{1,2})$')
      .firstMatch(token);
  if (hex != null) {
    final value = int.tryParse(hex.group(1)!, radix: 16);
    if (value != null && value > 0 && value < 0x100) {
      return value;
    }
  }
  return _keyNameToVk[token.toLowerCase()] ?? 0;
}

String formatPipHotkey(PipHotkey hotkey) {
  if (hotkey.vk == 0) {
    return '';
  }
  final parts = <String>[];
  if ((hotkey.mods & pipModCtrl) != 0) parts.add('Ctrl');
  if ((hotkey.mods & pipModAlt) != 0) parts.add('Alt');
  if ((hotkey.mods & pipModShift) != 0) parts.add('Shift');
  if ((hotkey.mods & pipModWin) != 0) parts.add('Win');
  final name = pipVkNames[hotkey.vk] ??
      'VK${hotkey.vk.toRadixString(16).toUpperCase().padLeft(2, '0')}';
  parts.add(name);
  return parts.join('+');
}

String pipHotkeyLabel(String text) {
  final hotkey = parsePipHotkey(text);
  return hotkey.isEmpty ? '未设置' : formatPipHotkey(hotkey);
}
