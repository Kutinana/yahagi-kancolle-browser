import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../ios/ios_duo_layouts.dart';
import 'display_mode_controller.dart';
import 'display_mode_store.dart';
import 'settings_ui_helpers.dart';

class DisplayModeSection extends StatelessWidget {
  const DisplayModeSection({super.key, required this.controller});

  final DisplayModeController controller;

  @override
  Widget build(BuildContext context) {
    final l10n =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('zh'));
    final duo = IOSDuoLayoutScope.of(context);

    Widget row(
      String title,
      DisplayMode mode,
      ValueChanged<DisplayMode> save,
    ) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: SettingsControlRow(
        label: Text(title, style: SettingsTileTypography.title),
        controlBuilder: (stacked) => DropdownButton<DisplayMode>(
          barrierDismissible: false,
          isExpanded: stacked,
          value: mode,
          underline: const SizedBox(),
          alignment: AlignmentDirectional.centerEnd,
          items: [
            DropdownMenuItem(
              value: DisplayMode.auto,
              child: Text(l10n.displayAuto),
            ),
            DropdownMenuItem(
              value: DisplayMode.landscape,
              child: Text(l10n.displayLandscape),
            ),
            DropdownMenuItem(
              value: DisplayMode.portrait,
              child: Text(l10n.displayPortrait),
            ),
          ],
          onChanged: (value) {
            if (value != null) save(value);
          },
        ),
      ),
    );

    if (duo != null && duo.pose != null) {
      final locale = Localizations.localeOf(context);
      return Column(
        children: [
          for (final pose in DuoPose.values)
            row(
              pose.label(locale, active: pose == duo.pose),
              duo.modeFor(pose),
              (value) => duo.setMode(pose, value),
            ),
        ],
      );
    }
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => row(
        l10n.displayMode,
        controller.displayMode,
        controller.setDisplayMode,
      ),
    );
  }
}
