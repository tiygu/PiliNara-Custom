import 'dart:async';
import 'dart:io' show Platform;

import 'package:PiliPlus/common/assets.dart';
import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/pages/setting/pages/pip_controller_setting.dart';
import 'package:PiliPlus/services/pip_controller/pip_controller_service.dart';
import 'package:PiliPlus/utils/desktop/window_controller.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:get/get.dart';
import 'package:tray_manager/tray_manager.dart' as tray_manager show Image;
import 'package:tray_manager/tray_manager.dart';

class TrayController {
  TrayController._();
  static TrayController get instance => _instance;
  static final TrayController _instance = TrayController._();

  TrayIcon? _trayIcon;
  tray_manager.Image? _icon;
  int? _trayListenerId;
  Menu? _trayMenu;
  final List<(MenuItem, int)> _trayMenuItems = <(MenuItem, int)>[];
  MenuItem? _pipControllerItem;

  final bool showTrayIcon = Pref.showTrayIcon;

  void init() {
    if (!showTrayIcon) return;

    assert(_trayIcon == null);

    final trayIcon = TrayIcon.create();
    if (trayIcon == null) return;

    _trayIcon = trayIcon;
    _trayListenerId = trayIcon.addListener(_trayListener);
    _icon = ImageAsset.fromAsset(
      Platform.isWindows ? Assets.logoIco : Assets.logoLarge,
    );
    trayIcon
      ..icon = _icon
      ..setTooltip(Constants.appName);

    final trayMenu = Menu.create();
    if (trayMenu != null) {
      _trayMenu = trayMenu;
      if (Platform.isWindows) {
        _addPipControllerMenu(trayMenu);
        trayMenu.addSeparator();
      }
      _addTrayMenuItem(trayMenu, '显示窗口', WindowController.instance.show);
      trayMenu.addSeparator();
      _addTrayMenuItem(
        trayMenu,
        '退出 ${Constants.appName}',
        WindowController.instance.onClose,
      );
      trayIcon.setContextMenu(_trayMenu);
    }

    trayIcon.setVisible(true);

    // "KDE: Activate on a click, ContextMenu on a right click"。
    if (Platform.isLinux) {
      trayIcon.setContextMenuTrigger(.rightClicked);
    }
  }

  void _addTrayMenuItem(Menu menu, String label, void Function() onTap) {
    final item = MenuItem.createWithLabelAndType(label, .normal);
    if (item == null) return;
    final id = item.addListener((MenuEvent event) {
      if (event is MenuItemClickedEvent) {
        onTap();
      }
    });
    _trayMenuItems.add((item, id));
    menu.addItem(item);
  }

  void _addPipControllerMenu(Menu menu) {
    final service = PipControllerService.instance;
    final item = MenuItem.createWithLabelAndType(
      '画中画控制器：${service.enabled.value ? '开' : '关'}',
      .normal,
    );
    if (item != null) {
      final id = item.addListener((MenuEvent event) {
        if (event is MenuItemClickedEvent) {
          unawaited(_togglePipController());
        }
      });
      _pipControllerItem = item;
      _trayMenuItems.add((item, id));
      menu.addItem(item);
    }
    _addTrayMenuItem(menu, '画中画控制器设置…', _openPipControllerSettings);
    service.enabled.addListener(_onPipControllerEnabledChanged);
  }

  void _onPipControllerEnabledChanged() {
    final item = _pipControllerItem;
    if (item == null) return;
    item.label =
        '画中画控制器：${PipControllerService.instance.enabled.value ? '开' : '关'}';
  }

  Future<void> _togglePipController() async {
    final service = PipControllerService.instance;
    if (service.enabled.value) {
      await service.setEnabled(false);
      return;
    }
    if (!Pref.pipControllerConsentShown) {
      final context = Get.context;
      if (context == null) {
        WindowController.instance.show();
        return;
      }
      WindowController.instance.show();
      final confirmed = await showPipControllerConsentDialog(context);
      if (!confirmed) return;
      await Pref.setPipControllerConsentShown(true);
    }
    await service.setEnabled(true);
  }

  void _openPipControllerSettings() {
    WindowController.instance.show();
    Get.to(() => const PipControllerSettingPage());
  }

  Future<void> _trayListener(TrayIconEvent event) async {
    switch (event) {
      case TrayIconClickedEvent():
        WindowController.instance.toggleVisibility();
      case TrayIconRightClickedEvent():
        _trayIcon!.openContextMenu();
      case TrayIconDoubleClickedEvent():
    }
  }

  void dispose() {
    if (!showTrayIcon) return;

    PipControllerService.instance.enabled.removeListener(
      _onPipControllerEnabledChanged,
    );
    _pipControllerItem = null;
    for (final (item, id) in _trayMenuItems) {
      item
        ..removeListener(id)
        ..dispose();
    }
    _trayMenuItems.clear();

    _trayMenu?.dispose();
    _trayMenu = null;

    _icon?.dispose();
    _icon = null;

    _trayIcon
      ?..removeListener(_trayListenerId!)
      ..dispose();
    _trayIcon = null;
  }
}
