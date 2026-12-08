import 'package:flutter/widgets.dart';

import 'features/account/account_screen.dart';
import 'features/account/account_source.dart';
import 'features/startup/startup_error_screen.dart';
import 'shared/config.dart';
import 'tokens/tokens.dart';
import 'ui/palette.dart';

/// The root of the app: one palette scope over one screen. No router and no state container: the slice has one fixed screen (adding them
/// is the next step, not a template cost).
class App extends StatelessWidget {
  const App.account({
    required AccountSource this.source,
    required int this.accountId,
    super.key,
  }) : problem = null;

  const App.startupError({required ConfigProblem this.problem, super.key})
    : source = null,
      accountId = null;

  final AccountSource? source;
  final int? accountId;
  final ConfigProblem? problem;

  @override
  Widget build(BuildContext context) {
    final palette = Palette.forContext(context);
    final src = source;
    final id = accountId;
    final problem = this.problem;
    final Widget screen = problem != null
        ? StartupErrorScreen(problem: problem)
        : AccountScreen(source: src!, accountId: id!);
    return PaletteScope(
      palette: palette,
      child: ColoredBox(
        color: palette.surfacePage,
        child: SafeArea(
          child: Align(
            alignment: Alignment.topLeft,
            child: SingleChildScrollView(child: screen),
          ),
        ),
      ),
    );
  }
}

/// Wraps [App] in the widgets app that supplies directionality, text style, media query and the navigator the framework expects. It follows
/// the platform brightness, so the app colour and the default text colour are the palette's pair in both modes.
class AppHost extends StatefulWidget {
  const AppHost({required this.app, super.key});

  final Widget app;

  @override
  State<AppHost> createState() => _AppHostState();
}

class _AppHostState extends State<AppHost> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final palette = Palette.forBrightness(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    );
    return WidgetsApp(
      color: palette.surfacePage,
      title: 'Account',
      textStyle: TextStyle(color: palette.textPrimary, fontSize: DsFontSize.md),
      pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
          PageRouteBuilder<T>(
            settings: settings,
            pageBuilder: (
              BuildContext c,
              Animation<double> a,
              Animation<double> s,
            ) => builder(c),
          ),
      home: widget.app,
    );
  }
}
