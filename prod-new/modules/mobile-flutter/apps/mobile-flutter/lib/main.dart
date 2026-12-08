import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'app.dart';
import 'boundary.dart';
import 'log.dart';
import 'shared/config.dart';
import 'wiring.dart';

// Each define is read BY NAME with a compile-time constant: only the names written here are compiled in, never the environment.
// `allowedDefineNames` in config.dart is the allowlist; the module check and the guard keep this file to it.
const String _apiBaseUrl = String.fromEnvironment('API_BASE_URL');

// The account shown is fixed for this slice; taking it from a route needs a router, which is not here yet.
const int _accountId = 4821;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  installErrorBoundary(release: kReleaseMode);
  final config = readConfig(_apiBaseUrl, allowLocalHttp: !kReleaseMode);
  final Widget app;
  switch (config) {
    case ConfigOk(:final value):
      app = App.account(source: createSource(value), accountId: _accountId);
    case ConfigFailed(:final problem):
      logEvent(LogEvent.startupConfigRejected);
      app = App.startupError(problem: problem);
  }
  runApp(AppHost(app: app));
}
