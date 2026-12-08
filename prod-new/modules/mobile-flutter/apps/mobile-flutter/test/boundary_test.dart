// provenance: candidate; ttl: 2027-06-30; subject: the top-level error boundary turns every uncaught error into one fixed message, shows nothing of the error and prints no stack in a release build
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/boundary.dart';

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
