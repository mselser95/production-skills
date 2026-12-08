import 'package:flutter/foundation.dart';

/// What may be logged: a closed set of events, never a message built from data. A log line can reach a device log, a crash report or a
/// bug report, so nothing from a response, a header, a URL, a user or an exception message is ever put in one. This is the ONLY file that
/// may print (the guard refuses `print`, `debugPrint` and `developer.log` elsewhere), and only in a debug build.
enum LogEvent {
  startupConfigRejected,
  uncaughtFlutterError,
  uncaughtPlatformError,
}

void logEvent(LogEvent event) {
  if (kDebugMode) {
    debugPrint('event: ${event.name}');
  }
}
