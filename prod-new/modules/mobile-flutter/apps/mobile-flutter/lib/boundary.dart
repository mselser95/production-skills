import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';

import 'log.dart';
import 'tokens/tokens.dart';
import 'ui/palette.dart';

/// The text the user sees whenever the framework fails to build a widget. One fixed message: nothing of the error is shown, because it can
/// hold anything.
const String fatalBuildMessage = 'Something went wrong in the app.';

/// The top-level error boundary: every uncaught error of the framework (`FlutterError.onError`), of the platform dispatcher
/// (`PlatformDispatcher.onError`) and every widget that fails to build (`ErrorWidget.builder`) ends here. The user sees [fatalBuildMessage];
/// the log gets an event name and nothing else; in a debug build the framework's own presenter still prints the details to the console, in a
/// release build NO stack trace is printed or kept. The price: no error reporting at all (a crash reporter is a decision for the team).
void installErrorBoundary({required bool release}) {
  FlutterError.onError = (FlutterErrorDetails details) {
    logEvent(LogEvent.uncaughtFlutterError);
    if (!release) {
      FlutterError.presentError(details);
    }
  };
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    logEvent(LogEvent.uncaughtPlatformError);
    return true;
  };
  ErrorWidget.builder = (FlutterErrorDetails details) => const FatalNotice();
}

/// The widget that replaces one that failed to build. It takes nothing from the error. Its colours are the palette of the platform's
/// brightness (the page colour behind the text too: an error widget may be the whole screen).
class FatalNotice extends StatelessWidget {
  const FatalNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = Palette.forContext(context);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: palette.surfacePage,
        child: Semantics(
          liveRegion: true,
          container: true,
          label: fatalBuildMessage,
          child: ExcludeSemantics(
            child: Center(
              child: Text(
                fatalBuildMessage,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: DsFontSize.md,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
