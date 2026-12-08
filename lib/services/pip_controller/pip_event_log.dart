import 'dart:async' show unawaited;
import 'dart:io';

import 'package:PiliPlus/utils/path_utils.dart';
import 'package:path/path.dart' as path;

/// Append-only diagnostic log for the in-process PiP controller.
///
/// Only low-frequency events are written (hotkey seeks, speed-boost start/end,
/// SponsorBlock jumps), so the file stays small. It exists because a reported
/// "release a long press and the video jumps forward" bug could not be
/// reproduced: if it happens again, the log shows whether the seek came from
/// the native controller or from SponsorBlock.
abstract final class PipEventLog {
  static const _fileName = 'pip_events.log';
  static const _maxBytes = 512 * 1024;
  static bool _sizeChecked = false;

  static void log(String message) {
    if (!Platform.isWindows) return;
    try {
      final file = File(path.join(appSupportDirPath, _fileName));
      if (!_sizeChecked) {
        _sizeChecked = true;
        if (file.existsSync() && file.lengthSync() > _maxBytes) {
          file.deleteSync();
        }
      }
      final ts = DateTime.now().toIso8601String();
      unawaited(
        file.writeAsString('$ts $message\n', mode: FileMode.append).catchError(
          (_) => file,
        ),
      );
    } catch (_) {
      // Diagnostics must never break playback.
    }
  }
}
