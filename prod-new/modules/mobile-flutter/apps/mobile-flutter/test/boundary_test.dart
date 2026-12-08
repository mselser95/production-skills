// provenance: candidate; ttl: 2027-06-30; subject: the top-level error boundary turns every uncaught error into one fixed message, shows nothing of the error and prints no stack in a release build
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/app.dart';
import 'package:mobile_flutter/boundary.dart';
import 'package:mobile_flutter/ui/palette.dart';

void main() {
  late FlutterExceptionHandler? savedOnError;
  late ErrorWidgetBuilder savedBuilder;
  late bool Function(Object, StackTrace)? savedPlatform;

  setUp(() {
    savedOnError = FlutterError.onError;
    savedBuilder = ErrorWidget.builder;
    savedPlatform = PlatformDispatcher.instance.onError;
  });
  tearDown(() {
    FlutterError.onError = savedOnError;
    ErrorWidget.builder = savedBuilder;
    PlatformDispatcher.instance.onError = savedPlatform;
  });

  test('installing the boundary sets all three hooks', () {
    installErrorBoundary(release: true);
    expect(FlutterError.onError, isNotNull);
    expect(PlatformDispatcher.instance.onError, isNotNull);
    expect(
      ErrorWidget.builder(FlutterErrorDetails(exception: StateError('x'))),
      isA<FatalNotice>(),
    );
  });

  test('a platform error is swallowed (handled) and a flutter error does not rethrow', () {
    installErrorBoundary(release: true);
    expect(
      PlatformDispatcher.instance.onError!(
        StateError('secret detail'),
        StackTrace.current,
      ),
      isTrue,
    );
    FlutterError.onError!(
      FlutterErrorDetails(exception: StateError('secret detail')),
    );
  });

  test('in a release build the framework presenter (which prints the stack) is never called', () {
    final printed = <String?>[];
    final original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add(message);
    addTearDown(() => debugPrint = original);
    installErrorBoundary(release: true);
    FlutterError.onError!(
      FlutterErrorDetails(
        exception: StateError('secret detail'),
        stack: StackTrace.current,
      ),
    );
    expect(printed.join(), isNot(contains('secret detail')));
    expect(printed.join(), isNot(contains('StackTrace')));
  });

  testWidgets(
    'a widget that throws while building shows the one fixed message and nothing of the error',
    (WidgetTester tester) async {
      installErrorBoundary(release: true);
      FlutterError.onError = (FlutterErrorDetails _) {};
      await tester.pumpWidget(
        Builder(
          builder: (BuildContext context) =>
              throw StateError('secret detail 4821'),
        ),
      );
      expect(find.text(fatalBuildMessage), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('4821'), findsNothing);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'the fixed notice in ${brightness.name} mode draws the palette pair: page colour behind, text colour in front',
      (WidgetTester tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final palette = brightness == Brightness.dark
            ? Palette.dark
            : Palette.light;
        await tester.pumpWidget(const FatalNotice());
        final page = tester.widget<ColoredBox>(find.byType(ColoredBox).first);
        expect(page.color, palette.surfacePage);
        expect(
          tester.widget<Text>(find.text(fatalBuildMessage)).style!.color,
          palette.textPrimary,
        );
        expect(palette.textPrimary, isNot(palette.surfacePage));
      },
    );

    testWidgets(
      'the app host in ${brightness.name} mode uses the palette pair for the app colour and the default text',
      (WidgetTester tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final palette = brightness == Brightness.dark
            ? Palette.dark
            : Palette.light;
        await tester.pumpWidget(const AppHost(app: Text('x')));
        final app = tester.widget<WidgetsApp>(find.byType(WidgetsApp));
        expect(app.color, palette.surfacePage);
        expect(app.textStyle!.color, palette.textPrimary);
      },
    );
  }

  testWidgets('the app host follows a brightness change while running', (
    WidgetTester tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(const AppHost(app: Text('x')));
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pump();
    expect(
      tester.widget<WidgetsApp>(find.byType(WidgetsApp)).color,
      Palette.dark.surfacePage,
    );
  });

  testWidgets(
    'the fixed notice is a live region with the same message for assistive technology',
    (WidgetTester tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(const FatalNotice());
      expect(find.bySemanticsLabel(fatalBuildMessage), findsOneWidget);
      handle.dispose();
    },
  );
}
