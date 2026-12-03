import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../diagnostics/diagnostic_event.dart';
import '../settings/settings_ui_helpers.dart';
import '../widgets/top_notice.dart';

/// The native bridge owns the saved preference and installs it at document start.
class IOSGameRendererPreference extends ValueNotifier<DiagnosticGameRenderer> {
  IOSGameRendererPreference(this._reloadGame)
    : super(DiagnosticGameRenderer.unknown);

  final Future<void> Function() _reloadGame;

  static const channel = MethodChannel(
    'app.yahagi.kancollebrowser/webview_runtime',
  );
  bool changing = false;

  void setFromNative(bool canvas) {
    value = canvas
        ? DiagnosticGameRenderer.canvas
        : DiagnosticGameRenderer.webgl;
  }

  Future<void> read() async {
    if (value != DiagnosticGameRenderer.unknown) return;
    final canvas = await channel.invokeMethod<bool>('getCanvasRenderer');
    if (canvas != null && value == DiagnosticGameRenderer.unknown) {
      setFromNative(canvas);
    }
  }

  Future<void> change(bool canvas) async {
    if (changing) return;
    changing = true;
    notifyListeners();
    try {
      final reload = await channel.invokeMethod<bool>(
        'setCanvasRenderer',
        canvas,
      );
      setFromNative(canvas);
      if (reload == true) await _reloadGame();
    } finally {
      changing = false;
      notifyListeners();
    }
  }
}

class IOSGameRendererScope
    extends InheritedNotifier<IOSGameRendererPreference> {
  const IOSGameRendererScope({
    super.key,
    required IOSGameRendererPreference preference,
    required super.child,
  }) : super(notifier: preference);

  static IOSGameRendererPreference? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<IOSGameRendererScope>()
      ?.notifier;
}

class IOSGameRendererSetting extends StatelessWidget with SettingsUIHelpers {
  const IOSGameRendererSetting({super.key, required this.isBattleActive});
  final bool isBattleActive;

  @override
  Widget build(BuildContext context) {
    final preference = IOSGameRendererScope.of(context);
    final l10n = AppLocalizations.of(context)!;
    final (description, reloadNotice) = switch (Localizations.localeOf(
      context,
    )) {
      Locale(languageCode: 'en') => (
        'WebGL is the default. Try Canvas 2D if graphics appear corrupted.',
        'Switching reloads the game page. Finish your current action first.',
      ),
      Locale(languageCode: 'ja') => (
        '標準は WebGL です。画面が乱れる場合は Canvas 2D をお試しください。',
        '切り替えるとゲームページを再読み込みします。現在の操作を終えてから切り替えてください。',
      ),
      Locale(languageCode: 'ko') => (
        '기본값은 WebGL입니다. 화면이 깨지면 Canvas 2D를 사용해 보세요.',
        '전환하면 게임 페이지를 다시 불러옵니다. 진행 중인 조작을 먼저 마치세요.',
      ),
      Locale(languageCode: 'zh', scriptCode: 'Hant') => (
        '預設使用 WebGL。畫面出現花屏時可試用 Canvas 2D。',
        '切換會重新載入遊戲頁面，請先完成目前的操作。',
      ),
      _ => ('默认使用 WebGL。画面出现花屏时可试用 Canvas 2D。', '切换会重新载入游戏页面，请先完成当前操作。'),
    };
    return buildActionTile(
      title: l10n.gameRenderingModeTitle,
      subtitle: description,
      trailing: DropdownButton<DiagnosticGameRenderer>(
        value: preference?.value == DiagnosticGameRenderer.unknown
            ? null
            : preference?.value,
        items: const [
          DropdownMenuItem(
            value: DiagnosticGameRenderer.webgl,
            child: Text('WebGL'),
          ),
          DropdownMenuItem(
            value: DiagnosticGameRenderer.canvas,
            child: Text('Canvas 2D'),
          ),
        ],
        onChanged: preference == null || preference.changing
            ? null
            : (target) async {
                if (target == null || target == preference.value) return;
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: Text(l10n.gameRenderingModeConfirmTitle),
                    content: Text(
                      isBattleActive
                          ? '$reloadNotice\n\n${l10n.gameRenderingModeBattleWarning}'
                          : reloadNotice,
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: Text(l10n.cancel),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: Text(l10n.confirm),
                      ),
                    ],
                  ),
                );
                if (confirmed != true || !context.mounted) return;
                try {
                  await preference.change(
                    target == DiagnosticGameRenderer.canvas,
                  );
                } catch (_) {
                  if (context.mounted) {
                    TopNotice.show(
                      context,
                      message: preference.value == target
                          ? l10n.browserFailed
                          : l10n.gameRenderingModeFailed,
                      tone: TopNoticeTone.error,
                    );
                  }
                }
              },
      ),
    );
  }
}
