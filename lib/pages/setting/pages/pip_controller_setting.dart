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
      SmartDialog.showToast('请先开启画中画控制器');
      return;
    }
    if (_service.status.value?['hookInstalled'] != true) {
      await _service.refreshStatus();
      if (!mounted) return;
      if (_service.status.value?['hookInstalled'] != true) {
        SmartDialog.showToast('键盘钩子未安装，请查看上方运行状态');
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
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SimpleScaffold(
      appBar: AppBar(title: const Text('画中画控制器')),
      body: ViewSafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                _buildControlCard(theme),
                const SizedBox(height: 12),
                _buildHotkeyCard(theme),
                const SizedBox(height: 12),
                _buildBehaviorCard(theme),
                const SizedBox(height: 12),
                _buildUtilitiesCard(theme),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '全局键盘钩子可能被安全软件提示；不需要时关闭开关即可。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildControlCard(ThemeData theme) {
    final colors = theme.colorScheme;
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: colors.outline,
    );

    return Card(
      clipBehavior: Clip.antiAlias,
      child: ValueListenableBuilder<bool>(
        valueListenable: _service.enabled,
        builder: (context, enabled, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MergeSemantics(
              child: InkWell(
                onTap: () => _onEnabledChanged(!enabled),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
                  child: Row(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: enabled
                              ? colors.primaryContainer
                              : colors.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.keyboard,
                          size: 22,
                          color: enabled
                              ? colors.onPrimaryContainer
                              : colors.outline,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  '总开关',
                                  style: theme.textTheme.titleMedium,
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: colors.outlineVariant,
                                    ),
                                  ),
                                  child: Text(
                                    '实验性',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.outline,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '桌面画中画下用键盘控制播放，无需切回 PiliNara。',
                              style: subtitleStyle,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Switch(value: enabled, onChanged: _onEnabledChanged),
                    ],
                  ),
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: enabled
                  ? _buildLiveStatus(theme)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      child: Text(
                        '开启后，这里会显示键盘钩子、前台进程和最近触发的快捷键。',
                        style: subtitleStyle,
                      ),
                    ),
            ),
            // 启动失败会把开关退回关闭状态，错误在两种状态下都要能看到。
            ValueListenableBuilder<Map<String, dynamic>?>(
              valueListenable: _service.status,
              builder: (context, status, _) {
                final error = status?['lastError']?.toString() ?? '';
                if (error.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: _ErrorBanner(message: error),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveStatus(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 1, indent: 16, endIndent: 16),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: ValueListenableBuilder<Map<String, dynamic>?>(
            valueListenable: _service.status,
            builder: (context, status, _) {
              final colors = theme.colorScheme;
              final error = status?['lastError']?.toString() ?? '';
              final hookInstalled = status?['hookInstalled'] == true;
              final foreground = status?['foreground']?.toString() ?? '';
              final lastExternal =
                  status?['lastExternalForeground']?.toString() ?? '';
              String boolLabel(String key, String yes, String no) {
                final value = status?[key];
                if (value == null) return '检查中';
                return value == true ? yes : no;
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _StatusPill(
                        label: '键盘钩子',
                        value: status == null
                            ? '检查中'
                            : hookInstalled
                            ? '已安装'
                            : (error.isEmpty ? '未安装' : '安装失败'),
                        indicator: status == null
                            ? colors.outline
                            : hookInstalled
                            ? colors.primary
                            : (error.isEmpty ? colors.outline : colors.error),
                      ),
                      _StatusPill(
                        label: '鼠标钩子',
                        value: status == null
                            ? '检查中'
                            : status['mouseHookInstalled'] == true
                            ? '已安装'
                            : '未安装',
                        indicator: status == null
                            ? colors.outline
                            : status['mouseHookInstalled'] == true
                            ? colors.primary
                            : colors.outline,
                      ),
                      _StatusPill(
                        label: '画中画',
                        value: boolLabel('pipMode', '已进入', '未进入'),
                      ),
                      _StatusPill(
                        label: '窗口',
                        value: boolLabel('windowVisible', '可见', '隐藏'),
                      ),
                      _StatusPill(
                        label: '鼠标穿透',
                        value: boolLabel('passthrough', '开', '关'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _StatusLine(
                    label: '前台进程',
                    value: foreground.isEmpty ? '未获取' : foreground,
                  ),
                  if (lastExternal.isNotEmpty)
                    _StatusLine(label: '上一个前台', value: lastExternal),
                  ValueListenableBuilder<String?>(
                    valueListenable: _service.lastHotkey,
                    builder: (context, lastAction, _) => lastAction == null
                        ? const SizedBox.shrink()
                        : _StatusLine(
                            label: '最近触发',
                            value: pipActionLabels[lastAction] ?? lastAction,
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildHotkeyCard(ThemeData theme) {
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.outline,
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
            child: Text('快捷键', style: theme.textTheme.titleMedium),
          ),
          for (final action in pipActionOrder) _hotkeyRow(action, theme),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
            child: Text(
              '点击一行即可重新捕获；Esc 取消，Delete 可作为主键。'
              'Win 组合键可能被系统优先处理（如 Win+L / Win+D）。',
              style: subtitleStyle,
            ),
          ),
        ],
      ),
    );
  }

  Widget _hotkeyRow(String action, ThemeData theme) {
    final hotkey = parsePipHotkey(_config.hotkeys[action] ?? '');
    return InkWell(
      onTap: () => _captureHotkey(action),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 10, 8),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: Text(
                pipActionLabels[action] ?? action,
                style: theme.textTheme.bodyLarge,
              ),
            ),
            const SizedBox(width: 12),
            Flexible(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: _HotkeyKeycaps(hotkey: hotkey),
              ),
            ),
            SizedBox(
              width: 34,
              height: 34,
              child: hotkey.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清除',
                      onPressed: () => _clearHotkey(action),
                      icon: const Icon(Icons.close),
                      iconSize: 16,
                      color: theme.colorScheme.outline,
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(
                        width: 34,
                        height: 34,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBehaviorCard(ThemeData theme) {
    final colors = theme.colorScheme;
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: colors.outline,
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Text('按键行为', style: theme.textTheme.titleMedium),
          ),
          const SizedBox(height: 4),
          _SliderRow(
            title: '长按阈值',
            value: _config.longPressMs.toDouble(),
            min: 100,
            max: 2000,
            divisions: 190,
            display: (value) => '${value.round()} ms',
            helper: '按住前进键超过该时长后转为倍速，松开即恢复。',
            onChangeEnd: (value) =>
                _apply(_config.copyWith(longPressMs: value.round())),
          ),
          _SliderRow(
            title: '前进 / 后退步长',
            value: _config.stepSeconds,
            min: 1,
            max: 30,
            divisions: 58,
            display: (value) => '${value.toStringAsFixed(1)} 秒',
            helper: '短按前进 / 后退键时每次跳转的时长。',
            onChangeEnd: (value) =>
                _apply(_config.copyWith(stepSeconds: value)),
          ),
          _SliderRow(
            title: '长按倍速',
            value: _config.longSpeed,
            min: 1,
            max: 5,
            divisions: 40,
            display: (value) => '${value.toStringAsFixed(1)}x',
            helper: '长按前进键时临时切换到的倍速。',
            onChangeEnd: (value) =>
                _apply(_config.copyWith(longSpeed: value)),
          ),
          const SizedBox(height: 6),
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            title: const Text('前台进程限制'),
            subtitle: Text(
              _config.foregroundProcess.isEmpty
                  ? '不限制，任何程序在前台时都会响应'
                  : _config.foregroundProcess,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: subtitleStyle,
            ),
            trailing: Icon(
              Icons.chevron_right,
              size: 20,
              color: colors.outline,
            ),
            onTap: _editForeground,
          ),
          SwitchListTile(
            title: const Text('画中画失焦时鼠标穿透'),
            subtitle: Text(
              '不在前台时点击穿透到下层窗口；按「临时解除鼠标穿透」'
              '快捷键可恢复点击 20 秒，再次按下重新计时。',
              style: subtitleStyle,
            ),
            value: _config.mousePassthrough,
            onChanged: (value) =>
                _apply(_config.copyWith(mousePassthrough: value)),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          SwitchListTile(
            title: const Text('接受宏工具等模拟按键'),
            subtitle: Text(
              '打开后，其它程序（RMT、AutoHotkey、屏幕键盘、远程桌面）'
              '用 SendInput 发出的按键也能触发画中画快捷键。\n'
              '代价是这些程序按下的同名按键会被吞掉、不再传给游戏或其它窗口。',
              style: subtitleStyle,
            ),
            value: _config.acceptInjected,
            onChanged: (value) =>
                _apply(_config.copyWith(acceptInjected: value)),
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }

  Widget _buildUtilitiesCard(ThemeData theme) {
    final colors = theme.colorScheme;
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: colors.outline,
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: Icon(
              Icons.file_open_outlined,
              color: colors.onSurfaceVariant,
            ),
            title: const Text('从旧版控制器导入'),
            subtitle: Text(
              '读取旧版 config.ini 的快捷键与选项',
              style: subtitleStyle,
            ),
            onTap: _importLegacyConfig,
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          ListTile(
            leading: Icon(Icons.settings_backup_restore, color: colors.error),
            title: Text('恢复默认设置', style: TextStyle(color: colors.error)),
            subtitle: Text(
              '仅重置画中画控制器，不影响播放器其它设置',
              style: subtitleStyle,
            ),
            onTap: _restoreDefaults,
          ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.value,
    this.indicator,
  });

  final String label;
  final String value;
  final Color? indicator;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (indicator != null) ...[
            SizedBox.square(
              dimension: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: indicator,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.outline,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            value,
            style: theme.textTheme.labelMedium?.copyWith(
              color: colors.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.outline,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.error_outline,
              size: 16,
              color: colors.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SliderRow extends StatefulWidget {
  const _SliderRow({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.onChangeEnd,
    this.helper,
  });

  final String title;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String Function(double value) display;
  final String? helper;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_SliderRow> createState() => _SliderRowState();
}

class _SliderRowState extends State<_SliderRow> {
  late double _value;

  @override
  void initState() {
    super.initState();
    _value = widget.value;
  }

  @override
  void didUpdateWidget(covariant _SliderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) {
      _value = widget.value;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final value = _value.clamp(widget.min, widget.max).toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(widget.title, style: theme.textTheme.bodyLarge),
              ),
              // 固定宽度 + 右对齐：拖动滑块时数字位数变化不会顶动标题。
              SizedBox(
                width: 76,
                child: Text(
                  widget.display(value),
                  textAlign: TextAlign.right,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(
            height: 36,
            child: Slider(
              value: value,
              min: widget.min,
              max: widget.max,
              divisions: widget.divisions,
              label: widget.display(value),
              onChanged: (value) => setState(() => _value = value),
              onChangeEnd: widget.onChangeEnd,
            ),
          ),
          if (widget.helper case final helper?)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                helper,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.outline,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _HotkeyKeycaps extends StatelessWidget {
  const _HotkeyKeycaps({required this.hotkey});

  final PipHotkey hotkey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (hotkey.isEmpty) {
      return const _Keycap('未设置', ghost: true);
    }
    final parts = formatPipHotkey(hotkey).split('+');
    return Wrap(
      spacing: 3,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var i = 0; i < parts.length; i++) ...[
          if (i > 0)
            Text(
              '+',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          _Keycap(_keycapLabel(parts[i])),
        ],
      ],
    );
  }
}

class _Keycap extends StatelessWidget {
  const _Keycap(this.label, {this.ghost = false, this.large = false});

  final String label;
  final bool ghost;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // 小键帽不要设 alignment：有界约束下它会撑满可用宽度，
    // 放进 Wrap 后每个键帽都会独占一行。对话框里的大键帽由 Column 拉伸，
    // 需要 alignment 让文字居中。
    return Container(
      alignment: large ? Alignment.center : null,
      padding: large
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 14)
          : const EdgeInsets.fromLTRB(7, 2, 7, 3),
      decoration: BoxDecoration(
        color: ghost ? null : colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(large ? 10 : 6),
        border: Border.all(color: colors.outlineVariant),
        // 底缘硬阴影模拟键帽厚度；按下反馈由外层 InkWell 提供。
        boxShadow: ghost
            ? null
            : [
                BoxShadow(
                  color: colors.outlineVariant.withValues(alpha: .7),
                  offset: const Offset(0, 2),
                  blurRadius: 0,
                ),
              ],
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        style:
            (large
                    ? theme.textTheme.titleSmall
                    : theme.textTheme.labelMedium)
                ?.copyWith(
                  fontWeight: FontWeight.w600,
                  height: 1.15,
                  color: ghost ? colors.outline : colors.onSurface,
                ),
      ),
    );
  }
}

/// Maps canonical hotkey names to their physical key legends.
String _keycapLabel(String name) {
  switch (name) {
    case 'Backtick':
      return '`';
    case 'LeftBracket':
      return '[';
    case 'RightBracket':
      return ']';
    case 'Backslash':
      return '\\';
    case 'Semicolon':
      return ';';
    case 'Quote':
      return "'";
    case 'Comma':
      return ',';
    case 'Period':
      return '.';
    case 'Slash':
      return '/';
    case 'Minus':
      return '-';
    case 'Equal':
      return '=';
    case 'Left':
      return '←';
    case 'Right':
      return '→';
    case 'Up':
      return '↑';
    case 'Down':
      return '↓';
    case 'PageUp':
      return 'PgUp';
    case 'PageDown':
      return 'PgDn';
    case 'Space':
      return '空格';
    case 'MButton':
      return '中键';
    case 'XButton1':
      return '侧键1';
    case 'XButton2':
      return '侧键2';
    case 'LButton':
      return '左键';
    case 'RButton':
      return '右键';
    default:
      return name;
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
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('修改快捷键'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            pipActionLabels[widget.action] ?? widget.action,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          const SizedBox(height: 12),
          _Keycap(
            _started ? '请按下新的快捷键' : '正在进入捕获模式…',
            ghost: !_started,
            large: true,
          ),
          const SizedBox(height: 14),
          Text(
            'Esc 取消；Delete 可以作为主键。\n'
            '鼠标中键 / 侧键也可以直接绑定。\n'
            'Win 组合键可能被系统优先处理。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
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
