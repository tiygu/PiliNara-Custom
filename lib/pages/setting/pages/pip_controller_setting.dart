import 'dart:async';

import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/common/widgets/view_safe_area.dart';
import 'package:PiliPlus/services/pip_controller/pip_controller_config.dart';
import 'package:PiliPlus/services/pip_controller/pip_controller_service.dart';
import 'package:PiliPlus/services/pip_controller/pip_hotkey.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

Future<bool> showPipControllerConsentDialog(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('启用画中画控制器？'),
      content: const Text(
        '启用后会安装一个全局键盘钩子，仅在桌面画中画模式下匹配下面设置的快捷键；'
        '不会记录或上传按键内容。\n\n'
        '全局钩子可能被安全软件提示，如不需要可随时关闭。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('启用'),
        ),
      ],
    ),
  );
  return result ?? false;
}

class PipControllerSettingPage extends StatefulWidget {
  const PipControllerSettingPage({super.key});

  @override
  State<PipControllerSettingPage> createState() =>
      _PipControllerSettingPageState();
}

class _PipControllerSettingPageState extends State<PipControllerSettingPage> {
  final _service = PipControllerService.instance;

  late PipControllerConfig _config;

  @override
  void initState() {
    super.initState();
    _config = _service.config.value;
    _service.config.addListener(_syncConfig);
    _service.refreshStatus();
    _service.subscribeStatus(true);
  }

  void _syncConfig() {
    if (!mounted) return;
    setState(() => _config = _service.config.value);
  }

  @override
  void dispose() {
    _service.config.removeListener(_syncConfig);
    _service.onCaptured = null;
    _service.onCaptureCancelled = null;
    unawaited(_service.cancelCapture());
    _service.subscribeStatus(false);
    super.dispose();
  }

  String _statusText(Map<String, dynamic>? status, String key) {
    final value = status?[key];
    if (value == null || value.toString().isEmpty) {
      return '-';
    }
    return value.toString();
  }

  String _boolText(Map<String, dynamic>? status, String key) {
    return status?[key] == true ? '是' : '否';
  }

  Future<void> _apply(PipControllerConfig next) async {
    try {
      final result = await _service.applyConfig(next);
      if (!mounted) return;
      setState(() => _config = result);
    } catch (_) {
      SmartDialog.showToast('保存配置失败');
    }
  }

  Future<void> _onEnabledChanged(bool value) async {
    if (!value) {
      await _service.setEnabled(false);
      return;
    }
    if (!Pref.pipControllerConsentShown) {
      final confirmed = await showPipControllerConsentDialog(context);
      if (!confirmed || !mounted) return;
      await Pref.setPipControllerConsentShown(true);
    }
    if (!mounted) return;
    await _service.setEnabled(true);
  }

  Future<void> _captureHotkey(String action) async {
    if (!_service.enabled.value) {
      SmartDialog.showToast('请先开启总开关');
      return;
    }
    if (_service.status.value?['hookInstalled'] != true) {
      await _service.refreshStatus();
      if (!mounted) return;
      if (_service.status.value?['hookInstalled'] != true) {
        SmartDialog.showToast('键盘钩子未安装，请查看下方错误信息');
        return;
      }
    }

    final captured = await showDialog<PipHotkey>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _CaptureHotkeyDialog(
        action: action,
        service: _service,
      ),
    );
    if (!mounted || captured == null || captured.isEmpty) return;

    final hotkeys = Map<String, String>.of(_config.hotkeys);
    for (final other in pipActionOrder) {
      if (other == action) continue;
      if (parsePipHotkey(hotkeys[other] ?? '').sameAs(captured)) {
        hotkeys[other] = '';
      }
    }
    hotkeys[action] = formatPipHotkey(captured);
    await _apply(_config.copyWith(hotkeys: hotkeys));
  }

  Future<void> _clearHotkey(String action) async {
    final hotkeys = Map<String, String>.of(_config.hotkeys);
    hotkeys[action] = '';
    await _apply(_config.copyWith(hotkeys: hotkeys));
  }

  Future<void> _editForeground() async {
    final controller = TextEditingController(text: _config.foregroundProcess);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('前台进程限制'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('留空表示不限制；多个进程用逗号分隔；.exe 可省略。'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: '例如：game.exe, notepad.exe',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(controller.text.trim()),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || result == null) return;
    await _apply(_config.copyWith(foregroundProcess: result));
  }

  Future<void> _restoreDefaults() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('恢复默认设置？'),
        content: const Text('只重置画中画控制器的快捷键和选项，不会影响其他播放器设置。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _apply(PipControllerConfig.defaults);
    }
  }

  Future<void> _importLegacyConfig() async {
    try {
      final result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['ini'],
      );
      if (result == null) return;
      final text = await result.xFile.readAsString();
      final parsed = PipControllerConfig.parseLegacy(text);
      if (parsed == null) {
        SmartDialog.showToast('未找到可识别的旧控制器配置');
        return;
      }
      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('导入旧控制器配置？'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final action in pipActionOrder)
                  Text(
                    '${pipActionLabels[action]}：'
                    '${pipHotkeyLabel(parsed.hotkeys[action] ?? '')}',
                  ),
                const SizedBox(height: 8),
                Text('步长：${parsed.stepSeconds.toStringAsFixed(1)} 秒'),
                Text('长按阈值：${parsed.longPressMs} ms'),
                Text('长按倍速：${parsed.longSpeed.toStringAsFixed(1)}x'),
                Text(
                  '前台限制：'
                  '${parsed.foregroundProcess.isEmpty ? '不限制' : parsed.foregroundProcess}',
                ),
                Text('鼠标穿透：${parsed.mousePassthrough ? '开' : '关'}'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('导入'),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        await _apply(parsed);
        SmartDialog.showToast('已导入旧控制器配置');
      }
    } catch (e) {
      SmartDialog.showToast('导入失败：$e');
    }
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  Widget _hotkeyRow(String action) {
    final binding = _config.hotkeys[action] ?? '';
    return ListTile(
      title: Text(pipActionLabels[action] ?? action),
      subtitle: Text(pipHotkeyLabel(binding)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '修改',
            onPressed: () => _captureHotkey(action),
            icon: const Icon(Icons.keyboard_outlined),
          ),
          IconButton(
            tooltip: '清除',
            onPressed: binding.isEmpty ? null : () => _clearHotkey(action),
            icon: const Icon(Icons.backspace_outlined),
          ),
        ],
      ),
      onTap: () => _captureHotkey(action),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SimpleScaffold(
      appBar: AppBar(title: const Text('画中画控制器')),
      body: ViewSafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 100),
          children: [
            ValueListenableBuilder<bool>(
              valueListenable: _service.enabled,
              builder: (context, enabled, _) {
                return SwitchListTile(
                  title: const Text('启用画中画控制器（实验性）'),
                  subtitle: const Text(
                    '启用后会安装一个全局键盘钩子，仅在桌面画中画模式下匹配快捷键；'
                    '不会记录或上传按键内容。',
                  ),
                  value: enabled,
                  onChanged: _onEnabledChanged,
                );
              },
            ),
            const Divider(height: 1),

            _sectionTitle('状态'),
            ValueListenableBuilder<Map<String, dynamic>?>(
              valueListenable: _service.status,
              builder: (context, status, _) {
                final error = _statusText(status, 'lastError');
                return Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.keyboard),
                      title: const Text('钩子状态'),
                      trailing: Text(
                        status?['hookInstalled'] == true
                            ? '已安装'
                            : (error == '-' ? '未安装' : '安装失败'),
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.picture_in_picture),
                      title: const Text('画中画'),
                      trailing: Text(_boolText(status, 'pipMode')),
                    ),
                    ListTile(
                      leading: const Icon(Icons.visibility),
                      title: const Text('窗口可见'),
                      trailing: Text(_boolText(status, 'windowVisible')),
                    ),
                    ListTile(
                      leading: const Icon(Icons.touch_app),
                      title: const Text('鼠标穿透'),
                      trailing: Text(_boolText(status, 'passthrough')),
                    ),
                    ListTile(
                      leading: const Icon(Icons.window),
                      title: const Text('当前前台'),
                      subtitle: Text(_statusText(status, 'foreground')),
                    ),
                    ListTile(
                      leading: const Icon(Icons.history),
                      title: const Text('上一个非 PiliNara 前台'),
                      subtitle: Text(
                        _statusText(status, 'lastExternalForeground'),
                      ),
                    ),
                    ValueListenableBuilder<String?>(
                      valueListenable: _service.lastHotkey,
                      builder: (context, action, _) {
                        return ListTile(
                          leading: const Icon(Icons.bolt),
                          title: const Text('最近触发的快捷键'),
                          subtitle: Text(action ?? '-'),
                        );
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.error_outline),
                      title: const Text('最后错误'),
                      subtitle: Text(
                        error == '-' ? '无' : error,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
                );
              },
            ),
            const Divider(height: 1),

            _sectionTitle('快捷键'),
            for (final action in pipActionOrder) _hotkeyRow(action),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                '捕获时按 Esc 取消，Delete 可以作为主键；'
                'Win 组合键可能被系统优先处理（如 Win+L/Win+D）。',
                style: TextStyle(fontSize: 12),
              ),
            ),
            const Divider(height: 1),

            _sectionTitle('行为'),
            _SliderTile(
              title: '长按阈值',
              value: _config.longPressMs.toDouble(),
              min: 100,
              max: 2000,
              divisions: 190,
              display: (value) => '${value.round()} ms',
              onChangeEnd: (value) =>
                  _apply(_config.copyWith(longPressMs: value.round())),
            ),
            _SliderTile(
              title: '前进/后退步长',
              value: _config.stepSeconds,
              min: 1,
              max: 30,
              divisions: 58,
              display: (value) => '${value.toStringAsFixed(1)} 秒',
              onChangeEnd: (value) =>
                  _apply(_config.copyWith(stepSeconds: value)),
            ),
            _SliderTile(
              title: '长按倍速',
              value: _config.longSpeed,
              min: 1,
              max: 5,
              divisions: 40,
              display: (value) => '${value.toStringAsFixed(1)}x',
              onChangeEnd: (value) =>
                  _apply(_config.copyWith(longSpeed: value)),
            ),
            ListTile(
              title: const Text('前台进程限制'),
              subtitle: Text(
                _config.foregroundProcess.isEmpty
                    ? '不限制'
                    : _config.foregroundProcess,
              ),
              onTap: _editForeground,
            ),
            SwitchListTile(
              title: const Text('画中画失焦时鼠标穿透'),
              subtitle: const Text('PiliNara 不在前台时，点击穿透到下层窗口'),
              value: _config.mousePassthrough,
              onChanged: (value) =>
                  _apply(_config.copyWith(mousePassthrough: value)),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                '画中画下 PiliNara 不在前台时鼠标会穿透到下层窗口；'
                '按解锁快捷键（默认 `[`）可恢复点击 20 秒，再次按下重新计时。',
                style: TextStyle(fontSize: 12),
              ),
            ),
            const Divider(height: 1),

            ListTile(
              leading: const Icon(Icons.file_download_outlined),
              title: const Text('从旧控制器导入 config.ini'),
              subtitle: const Text('选择旧版 PiliNaraPiPController 的配置文件'),
              onTap: _importLegacyConfig,
            ),
            ListTile(
              leading: const Icon(Icons.restore),
              title: const Text('恢复默认设置'),
              subtitle: const Text('只重置画中画控制器，不影响播放器其它设置'),
              onTap: _restoreDefaults,
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                '全局键盘钩子可能被安全软件提示；不需要时可在上方关闭总开关。'
                '长按前进键超过阈值会加速，短按则快进。',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SliderTile extends StatefulWidget {
  const _SliderTile({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.onChangeEnd,
  });

  final String title;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String Function(double value) display;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_SliderTile> createState() => _SliderTileState();
}

class _SliderTileState extends State<_SliderTile> {
  late double _value;

  @override
  void initState() {
    super.initState();
    _value = widget.value;
  }

  @override
  void didUpdateWidget(covariant _SliderTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) {
      _value = widget.value;
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = _value.clamp(widget.min, widget.max).toDouble();
    return ListTile(
      title: Text(widget.title),
      trailing: Text(widget.display(value)),
      subtitle: Slider(
        value: value,
        min: widget.min,
        max: widget.max,
        divisions: widget.divisions,
        label: widget.display(value),
        onChanged: (value) => setState(() => _value = value),
        onChangeEnd: widget.onChangeEnd,
      ),
    );
  }
}

class _CaptureHotkeyDialog extends StatefulWidget {
  const _CaptureHotkeyDialog({
    required this.action,
    required this.service,
  });

  final String action;
  final PipControllerService service;

  @override
  State<_CaptureHotkeyDialog> createState() => _CaptureHotkeyDialogState();
}

class _CaptureHotkeyDialogState extends State<_CaptureHotkeyDialog> {
  bool _started = false;

  @override
  void initState() {
    super.initState();
    widget.service.onCaptured = (modifiers, vk) {
      if (!mounted) return;
      Navigator.of(context).pop(PipHotkey(modifiers, vk));
    };
    widget.service.onCaptureCancelled = () {
      if (!mounted) return;
      Navigator.of(context).pop();
    };
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final started = await widget.service.beginCapture(widget.action);
      if (!mounted) {
        unawaited(widget.service.cancelCapture());
        return;
      }
      if (!started) {
        Navigator.of(context).pop();
        SmartDialog.showToast('无法进入快捷键捕获模式');
        return;
      }
      setState(() => _started = true);
    });
  }

  @override
  void dispose() {
    widget.service.onCaptured = null;
    widget.service.onCaptureCancelled = null;
    unawaited(widget.service.cancelCapture());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('修改快捷键：${pipActionLabels[widget.action] ?? widget.action}'),
      content: Text(
        _started
            ? '请按下新的快捷键。\nEsc 取消；Delete 可以作为主键。'
            : '正在进入捕获模式…',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
