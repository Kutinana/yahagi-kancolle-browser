import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../settings/display_mode_controller.dart';
import '../settings/display_mode_store.dart';

enum DuoPose {
  folded,
  unfolded;

  String get preferenceKey => 'ios.duo.displayMode.$name';

  String label(Locale locale, {required bool active}) {
    final (closed, open, current) = switch (locale) {
      Locale(languageCode: 'en') => (
        'Folded layout',
        'Unfolded layout',
        'Current',
      ),
      Locale(languageCode: 'ja') => ('閉じた時のレイアウト', '開いた時のレイアウト', '現在'),
      Locale(languageCode: 'ko') => ('접었을 때 레이아웃', '펼쳤을 때 레이아웃', '현재'),
      Locale(languageCode: 'zh', scriptCode: 'Hant') => (
        '摺疊時佈局',
        '展開時佈局',
        '目前',
      ),
      _ => ('折叠时布局', '展开时布局', '当前'),
    };
    final title = this == folded ? closed : open;
    return active ? '$title · $current' : title;
  }
}

/// Only the active pose changes the workspace. Editing the other dropdown
/// updates this notifier without triggering game fits or orientation requests.
final class IOSDuoLayouts extends ChangeNotifier {
  IOSDuoLayouts(this._controller, this._prefs);

  final DisplayModeController _controller;
  final SharedPreferences _prefs;
  DuoPose? _pose;
  DuoPose? get pose => _pose;

  DisplayMode modeFor(DuoPose pose) {
    final value = _prefs.get(pose.preferenceKey);
    return DisplayMode.values.firstWhere(
      (mode) => mode.name == value,
      orElse: () => _controller.generalDisplayMode,
    );
  }

  void updateHinge(bool? open) {
    final next = switch (open) {
      true => DuoPose.unfolded,
      false => DuoPose.folded,
      null => null,
    };
    if (next == _pose) return;
    _pose = next;
    _controller.setDisplayModeOverride(next == null ? null : modeFor(next));
    notifyListeners();
  }

  Future<void> setMode(DuoPose pose, DisplayMode mode) async {
    if (mode == modeFor(pose)) return;
    await _prefs.setString(pose.preferenceKey, mode.name);
    if (_pose == pose) _controller.setDisplayModeOverride(modeFor(pose));
    notifyListeners();
  }
}

final class IOSDuoLayoutScope extends InheritedNotifier<IOSDuoLayouts> {
  const IOSDuoLayoutScope({
    super.key,
    required super.notifier,
    required super.child,
  });

  static IOSDuoLayouts? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<IOSDuoLayoutScope>()?.notifier;

  static IOSDuoLayouts? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<IOSDuoLayoutScope>()?.notifier;
}
