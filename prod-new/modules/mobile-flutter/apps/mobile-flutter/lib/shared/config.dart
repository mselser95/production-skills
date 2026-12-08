import '../data/base_url.dart';

/// The `--dart-define` names the app may read: the allowlist the module check and the guard enforce. A define is compiled INTO the binary
/// and readable by anyone who has it, so a name here is public configuration, never a secret. `main.dart` is the only file that reads
/// `String.fromEnvironment`, and only with a name from this list.
const List<String> allowedDefineNames = <String>['API_BASE_URL'];

final class AppConfig {
  const AppConfig(this.apiBaseUrl);

  final String apiBaseUrl;
}

enum ConfigProblem { apiBaseUrlMissing, apiBaseUrlInvalid, apiBaseUrlInsecure }

sealed class ConfigResult {
  const ConfigResult();
}

final class ConfigOk extends ConfigResult {
  const ConfigOk(this.value);

  final AppConfig value;
}

final class ConfigFailed extends ConfigResult {
  const ConfigFailed(this.problem);

  final ConfigProblem problem;
}

/// A missing, empty or malformed value is a problem, never a default: there is NO fallback URL, so a build without the define cannot talk
/// to somebody else's server. The problem never echoes the value. Plain `http` is accepted for a loopback host only, and only when
/// [allowLocalHttp] (the app passes `!kReleaseMode`): a release build speaks https only.
ConfigResult readConfig(String? raw, {required bool allowLocalHttp}) {
  if (raw == null || raw.trim().isEmpty) {
    return const ConfigFailed(ConfigProblem.apiBaseUrlMissing);
  }
  final base = parseBase(raw);
  if (base == null) {
    return const ConfigFailed(ConfigProblem.apiBaseUrlInvalid);
  }
  if (base.scheme != 'https') {
    final loopback =
        base.host == 'localhost' ||
        base.host == '127.0.0.1' ||
        base.host == '10.0.2.2';
    if (!(allowLocalHttp && loopback)) {
      return const ConfigFailed(ConfigProblem.apiBaseUrlInsecure);
    }
  }
  return ConfigOk(AppConfig(raw));
}
