import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/common/widgets/view_safe_area.dart';
import 'package:PiliPlus/services/pip_controller/pip_controller_service.dart';
import 'package:material_ui/material_ui.dart';

class PipControllerSettingPage extends StatefulWidget {
  const PipControllerSettingPage({super.key});

  @override
  State<PipControllerSettingPage> createState() =>
      _PipControllerSettingPageState();
}

class _PipControllerSettingPageState extends State<PipControllerSettingPage> {
  final _service = PipControllerService.instance;

  @override
  void initState() {
    super.initState();
    _service.refreshStatus();
    _service.subscribeStatus(true);
  }

  @override
  void dispose() {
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
                return ListTile(
                  leading: const Icon(Icons.picture_in_picture_alt),
                  title: const Text('启用画中画控制器（实验性）'),
                  subtitle: const Text(
                    '启用后会安装一个全局键盘钩子，仅在桌面画中画模式下匹配快捷键；'
                    '不会记录或上传按键内容。',
                  ),
                  trailing: Switch(
                    value: enabled,
                    onChanged: (value) async {
                      await _service.setEnabled(value);
                      await _service.refreshStatus();
                    },
                  ),
                );
              },
            ),
            const Divider(height: 1),
            ValueListenableBuilder<Map<String, dynamic>?>(
              valueListenable: _service.status,
              builder: (context, status, _) {
                return Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.keyboard),
                      title: const Text('钩子状态'),
                      trailing: Text(
                        status?['hookInstalled'] == true ? '已安装' : '未安装',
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
                        _statusText(status, 'lastError') == '-'
                            ? '无'
                            : _statusText(status, 'lastError'),
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
                );
              },
            ),
            const Divider(height: 1),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                '画中画下，PiliNara 不在前台时鼠标会穿透到下层窗口；'
                '按解锁快捷键（默认 `[`）可临时恢复点击 20 秒，再次按下重新计时。',
                style: TextStyle(fontSize: 12),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                'Phase 3：支持播放/暂停、快退/快进、长按倍速、最小化/恢复、鼠标穿透/解锁。'
                '完整快捷键编辑和配置项会在 Phase 4 加入。',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
