import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../settings/settings_ui_helpers.dart';

/// Only the iOS entry point installs this scope. Keep the fullscreen override
/// separate from the user's normal camera spacing and the system safe area.
final class IOSFullscreenCameraScope
    extends InheritedNotifier<IOSFullscreenCameraPreference> {
  const IOSFullscreenCameraScope({
    super.key,
    required IOSFullscreenCameraPreference preference,
    required super.child,
  }) : super(notifier: preference);

  static bool ignoresSpacing(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<IOSFullscreenCameraScope>()
          ?.notifier
          ?.ignoresSpacing ??
      false;

  static void setFullscreen(BuildContext context, bool fullscreen) {
    context
        .getInheritedWidgetOfExactType<IOSFullscreenCameraScope>()
        ?.notifier
        ?.setFullscreen(fullscreen);
  }
}

final class IOSFullscreenCameraPreference extends ChangeNotifier {
  IOSFullscreenCameraPreference(this._prefs)
    : _enabled = _prefs.get(_key) == true;

  static const _key = 'ios_ignore_camera_avoidance_in_fullscreen';
  final SharedPreferences _prefs;
  bool _enabled;
  bool _fullscreen = false;
  bool _saving = false;

  bool get ignoresSpacing => _enabled && _fullscreen;

  void setFullscreen(bool fullscreen) {
    if (_fullscreen == fullscreen) return;
    _fullscreen = fullscreen;
    if (_enabled) notifyListeners();
  }

  Future<void> _setEnabled(bool enabled) async {
    if (_saving || _enabled == enabled) return;
    _saving = true;
    notifyListeners();
    try {
      if (await _prefs.setBool(_key, enabled)) _enabled = enabled;
    } catch (error) {
      debugPrint('Fullscreen camera preference could not be saved: $error');
    } finally {
      _saving = false;
      notifyListeners();
    }
  }
}

final class IOSFullscreenCameraSetting extends StatelessWidget
    with SettingsUIHelpers {
  const IOSFullscreenCameraSetting({super.key});

  @override
  Widget build(BuildContext context) {
    final preference = context
        .dependOnInheritedWidgetOfExactType<IOSFullscreenCameraScope>()
        ?.notifier;
    if (preference == null) return const SizedBox.shrink();
    final (title, description) = switch (Localizations.localeOf(context)) {
      Locale(languageCode: 'en') => (
        'Ignore camera spacing in fullscreen',
        'Center the game on the entire screen. Your spacing returns when you exit fullscreen.',
      ),
      Locale(languageCode: 'ja') => (
        '全画面時はカメラ側の余白を無視',
        'ゲームを画面の中央に表示します。全画面表示を終了すると元の余白に戻ります。',
      ),
      Locale(languageCode: 'ko') => (
        '전체 화면에서 카메라 여백 무시',
        '게임을 화면 중앙에 표시합니다. 전체 화면을 종료하면 원래 여백이 복원됩니다.',
      ),
      Locale(languageCode: 'zh', scriptCode: 'Hant') => (
        '全螢幕時忽略攝影鏡頭避讓',
        '遊戲畫面會以整個螢幕為中心，離開全螢幕後恢復原本的留白。',
      ),
      _ => ('全屏时忽略摄像头避让', '游戏画面在整个屏幕上居中，退出全屏后恢复原来的留白。'),
    };
    return buildSwitchTile(
      title: title,
      subtitle: description,
      switchKey: const Key('settings-ios-ignore-camera-in-fullscreen'),
      value: preference._enabled,
      onChanged: preference._saving ? null : preference._setEnabled,
    );
  }
}
