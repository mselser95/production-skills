#!/usr/bin/env bash
# steps.sh STEP: the steps that run INSIDE the toolchain container, on its working copy (/work/app); called as
# `gates/in-flutter.sh bash gates/steps.sh STEP`. No network except where the Makefile asks for it (deps). Analytics are off (the wrapper's
# environment). Every step first restores the packages OFFLINE from the pub cache that `deps` filled, and refuses a lock file that does not
# match pubspec.yaml (--enforce-lockfile).
set -euo pipefail
step="${1:?usage: steps.sh format|analyze|test|guard|build|selftest-tools|deps|lock}"
restore() { flutter pub get --offline --enforce-lockfile >/dev/null; }
case "$step" in
  deps) flutter pub get --enforce-lockfile ;;
  lock) flutter pub get ;; # the maintainers' step: writes pubspec.lock in the working copy (/work/app, host: .cache/work/app)
  format) restore; dart format --output=none --set-exit-if-changed lib test integration_test tool ;;
  analyze) restore; flutter analyze --fatal-infos --fatal-warnings ;;
  test) restore; flutter test --machine | dart tool/test_report.dart ;;
  guard) restore; flutter test --machine test/guard_test.dart | dart tool/test_report.dart ;;
  selftest-tools) dart tool/test_report.dart --self-check && dart tool/bundle_check.dart --self-check ;;
  build)
    restore
    # The working copy gets a throwaway web scaffold (never committed): `flutter build web` needs web/index.html. The mobile folders the unit
    # ships (android/, ios/) are untouched by it.
    flutter create --no-pub --platforms web --project-name mobile_flutter . >/dev/null
    flutter build web --no-pub --release --no-web-resources-cdn --dart-define=API_BASE_URL=https://api.example.test/v1
    dart tool/bundle_check.dart build/web budget.json
    ;;
  *) echo "steps.sh: unknown step $step" >&2; exit 2 ;;
esac
