import 'dart:async';

import 'package:flutter/services.dart';

import '../browser/game_frame_rate_port.dart';
import '../diagnostics/diagnostic_event.dart';
import '../diagnostics/diagnostic_recorder.dart';

/// Receives completed game windows independently of the Flutter frame monitor.
final class IOSGameFrameDiagnostics {
  IOSGameFrameDiagnostics(this.recorder);

  final DiagnosticRecorder recorder;
  final _channel = const MethodChannelGameFrameRateRuntimePort().channel;

  void setEnabled(bool enabled) {
    _channel.setMethodCallHandler(enabled ? _onSample : null);
    unawaited(_setNativeRecording(enabled));
  }

  Future<void> _setNativeRecording(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setDiagnosticsEnabled', enabled);
    } on PlatformException {
      // Optional instrumentation must not interrupt game startup.
    } on MissingPluginException {
      // The native bridge may already have detached during engine teardown.
    }
  }

  Future<void> _onSample(MethodCall call) async {
    if (call.method != 'gameLoopSample') throw MissingPluginException();
    final snapshot = call.arguments;
    if (recorder.enabled && snapshot is Map<Object?, Object?>) {
      recorder.record(
        DiagnosticEvent.gameLoopSample(
          occurredAt: DateTime.now(),
          snapshot: snapshot,
        ),
      );
    }
  }

  Future<Map<Object?, Object?>?> missingSnapshot() =>
      _channel.invokeMapMethod<Object?, Object?>('missingDiagnosticSample');
}
