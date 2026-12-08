import 'package:flutter/widgets.dart';

import '../data/api_error.dart';
import '../tokens/tokens.dart';
import '../ui/button.dart';
import '../ui/palette.dart';
import '../ui/text.dart';

class _Wording {
  const _Wording(this.title, this.detail);

  final String title;
  final String detail;
}

/// User-facing text per error view, one entry for each (a missing one is a compile error: the `switch` is exhaustive). The wording separates
/// the three families a person acts on differently: could not reach the server (network), the server said no (http), and the answer was
/// not understood (schema, body). Nothing here is read from the response: not a body, not a message.
_Wording _wording(ErrorViewKind view) => switch (view) {
  ErrorViewKind.offline => const _Wording(
    'Cannot reach the server',
    'Check your connection and try again.',
  ),
  ErrorViewKind.timeout => const _Wording(
    'The server took too long to answer',
    'Try again in a moment.',
  ),
  ErrorViewKind.cancelled => const _Wording(
    'The request was cancelled',
    'Nothing was loaded.',
  ),
  ErrorViewKind.serverUnavailable => const _Wording(
    'The service is not available right now',
    'This is on our side. Try again in a moment.',
  ),
  ErrorViewKind.notFound => const _Wording(
    'Account not found',
    'There is no account with that number.',
  ),
  ErrorViewKind.signIn => const _Wording(
    'Sign in to continue',
    'Your session is missing or has ended.',
  ),
  ErrorViewKind.forbidden => const _Wording(
    'No access',
    'You are not allowed to see this account.',
  ),
  ErrorViewKind.rejected => const _Wording(
    'The request was rejected',
    'The service refused it. Trying again will not help.',
  ),
  ErrorViewKind.unexpectedData => const _Wording(
    'The response was not understood',
    'The service answered with data this app cannot read, so nothing is shown. Trying again will not help.',
  ),
  ErrorViewKind.bug => const _Wording(
    'Something went wrong in the app',
    'This is a defect, not a network problem.',
  ),
};

/// The `error` state of a screen. The retry button exists when [retry] does (the data layer says which errors a retry can help).
class ErrorNotice extends StatelessWidget {
  const ErrorNotice({required this.view, required this.retry, super.key});

  final ErrorViewKind view;
  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) {
    final wording = _wording(view);
    final p = Palette.of(context);
    return Semantics(
      container: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: p.feedbackNegativeBg,
          border: Border.all(
            color: p.feedbackNegativeBorder,
            width: DsBorderWidth.thin,
          ),
          borderRadius: BorderRadius.circular(DsRadius.md),
        ),
        child: Padding(
          padding: const EdgeInsets.all(DsSpace.insetMd),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              DsText(wording.title, role: TextRole.label),
              const SizedBox(height: DsSpace.stackXs),
              DsText(wording.detail),
              if (retry != null) ...<Widget>[
                const SizedBox(height: DsSpace.stackSm),
                Button(
                  label: 'Try again',
                  variant: ButtonVariant.secondary,
                  onPressed: retry,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
