import 'package:flutter/widgets.dart';

import '../../shared/config.dart';
import '../../tokens/tokens.dart';
import '../../ui/text.dart';

/// Shown instead of the app when the configuration is rejected: one fixed text per problem, nothing echoed from the configuration, and no
/// request is made. The detail names the define so a developer knows what to pass; the name is public configuration, not a secret.
class StartupErrorScreen extends StatelessWidget {
  const StartupErrorScreen({required this.problem, super.key});

  final ConfigProblem problem;

  @override
  Widget build(BuildContext context) {
    final detail = switch (problem) {
      ConfigProblem.apiBaseUrlMissing => 'This build has no API address. Build it with --dart-define=API_BASE_URL=<an https address>.',
      ConfigProblem.apiBaseUrlInvalid =>
        'The API address given to this build is not a usable web address.',
      ConfigProblem.apiBaseUrlInsecure => 'The API address given to this build is not https. A release build only speaks https.',
    };
    return Padding(
      padding: const EdgeInsets.all(DsSpace.insetLg),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const DsText(
              'The app cannot start',
              role: TextRole.heading,
              header: true,
            ),
            const SizedBox(height: DsSpace.stackSm),
            DsText(detail),
          ],
        ),
      ),
    );
  }
}
