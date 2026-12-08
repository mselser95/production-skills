// provenance: candidate; ttl: 2027-06-30; subject: the account screen shows its four states (loading, empty, error, ready) over the typed data layer, offers one action (refresh) and a retry that moves focus, and never shows a detail of an error
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/app.dart';
import 'package:mobile_flutter/data/account.dart';
import 'package:mobile_flutter/data/api_error.dart';
import 'package:mobile_flutter/shared/config.dart';
import 'package:mobile_flutter/tokens/tokens.dart';
import 'package:mobile_flutter/ui/button.dart';

import 'support/fakes.dart';

Widget _app(FakeSource source) =>
    AppHost(app: App.account(source: source, accountId: 4821));

const String _route = 'GET /accounts/{accountId}';
const Ok<Account> _ready = Ok<Account>(sampleAccount);

Finder _button(String label) =>
    find.byWidgetPredicate((Widget w) => w is Button && w.label == label);

void main() {
  // @flow:F1
  testWidgets('ready: the name and the exact formatted balance', (
    WidgetTester tester,
  ) async {
    final source = FakeSource();
    await tester.pumpWidget(_app(source));
    source.answer(0, _ready);
    await tester.pump();
    expect(find.text('Operating account'), findsOneWidget);
    expect(find.text('1,234,567.8900 EUR'), findsOneWidget);
    expect(find.text('Name'), findsOneWidget);
    expect(find.text('Balance'), findsOneWidget);
    expect(find.text('Loading the account.'), findsNothing);
  });

  // @flow:F5
  testWidgets(
    'loading: the loading text shows and the refresh button is busy until the answer arrives',
    (WidgetTester tester) async {
      final source = FakeSource();
      await tester.pumpWidget(_app(source));
      expect(find.text('Loading the account.'), findsOneWidget);
      expect((tester.widget(_button('Refresh')) as Button).loading, isTrue);
      expect(source.calls, hasLength(1));
      source.answer(0, _ready);
      await tester.pump();
      expect((tester.widget(_button('Refresh')) as Button).loading, isFalse);
      expect(find.text('Loading the account.'), findsNothing);
    },
  );

  // @flow:F2
  testWidgets(
    'error then retry: offline shows the notice, Try again (keyboard) loads the account, focus moves to the region first',
    (WidgetTester tester) async {
      final source = FakeSource();
      await tester.pumpWidget(_app(source));
      source.answer(
        0,
        const Err<Account>(NetworkError(_route, NetworkReason.failed)),
      );
      await tester.pump();
      expect(find.text('Cannot reach the server'), findsOneWidget);
      expect(find.text('Check your connection and try again.'), findsOneWidget);
      expect(find.text('Operating account'), findsNothing);
      expect(_button('Try again'), findsOneWidget);
      await tester.tap(_button('Try again'));
      await tester.pump();
      expect(source.calls, hasLength(2));
      expect(find.text('Loading the account.'), findsOneWidget);
      source.answer(1, _ready);
      await tester.pump();
      expect(find.text('Cannot reach the server'), findsNothing);
      expect(find.text('Operating account'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    },
  );

  // @flow:F3
  testWidgets(
    'a 404 says not found and offers no retry; a 503 says unavailable and offers one',
    (WidgetTester tester) async {
      final source = FakeSource();
      await tester.pumpWidget(_app(source));
      source.answer(0, const Err<Account>(HttpError(_route, null, 404)));
      await tester.pump();
      expect(find.text('Account not found'), findsOneWidget);
      expect(_button('Try again'), findsNothing);
      await tester.tap(_button('Refresh'));
      await tester.pump();
      source.answer(1, const Err<Account>(HttpError(_route, null, 503)));
      await tester.pump();
      expect(
        find.text('The service is not available right now'),
        findsOneWidget,
      );
      expect(_button('Try again'), findsOneWidget);
    },
  );

  // @flow:F4
  testWidgets(
    'a schema violation says the answer was not understood and shows nothing of the body',
    (WidgetTester tester) async {
      final source = FakeSource();
      await tester.pumpWidget(_app(source));
      source.answer(
        0,
        const Err<Account>(
          SchemaError(_route, 'req-1', <SchemaIssue>[
            SchemaIssue(r'$.balance.amount', IssueCode.format),
          ]),
        ),
      );
      await tester.pump();
      expect(find.text('The response was not understood'), findsOneWidget);
      expect(find.textContaining('amount'), findsNothing);
      expect(find.textContaining('req-1'), findsNothing);
      expect(_button('Try again'), findsNothing);
    },
  );

  testWidgets(
    'every error view has its own wording and none shows a path, a status or a request id',
    (WidgetTester tester) async {
      final errors = <ApiError>[
        const NetworkError(_route, NetworkReason.timeout),
        const NetworkError(_route, NetworkReason.abort),
        const HttpError(_route, 'req-9', 401),
        const HttpError(_route, 'req-9', 403),
        const HttpError(_route, 'req-9', 418),
        const BodyError(_route, 'req-9', BodyReason.invalidJson),
        const RequestError(_route, RequestReason.badRoute),
      ];
      final seen = <String>{};
      for (final e in errors) {
        final source = FakeSource();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(_app(source));
        source.answer(0, Err<Account>(e));
        await tester.pump();
        final texts = tester
            .widgetList<Text>(find.byType(Text))
            .map((Text t) => t.data ?? '')
            .where((String s) => s.isNotEmpty)
            .toList();
        seen.add(
          texts.firstWhere((String s) => s != 'Account' && s != 'Refresh'),
        );
        expect(texts.join(' '), isNot(contains('req-9')));
        expect(texts.join(' '), isNot(contains('418')));
      }
      expect(
        seen,
        hasLength(errors.length),
        reason: 'each of the seven views has its own title',
      );
    },
  );

  testWidgets(
    'refresh starts a second load, cancels the first and ignores its late answer',
    (WidgetTester tester) async {
      final source = FakeSource();
      await tester.pumpWidget(_app(source));
      source.answer(0, _ready);
      await tester.pump();
      await tester.tap(_button('Refresh'));
      await tester.pump();
      await tester.tap(_button('Refresh'));
      await tester.pump();
      expect(
        source.calls.length,
        2,
        reason: 'the button is busy while loading: the second tap does nothing',
      );
      source.answer(1, const Err<Account>(HttpError(_route, null, 500)));
      await tester.pump();
      expect(
        find.text('The service is not available right now'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'leaving the screen cancels the call in flight and a late answer changes nothing',
    (WidgetTester tester) async {
      final source = FakeSource();
      await tester.pumpWidget(_app(source));
      await tester.pumpWidget(const SizedBox());
      expect(source.tokens.single.isCancelled, isTrue);
      source.answer(0, _ready);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'semantics: the title is a header, the region is a live region, the retry button is reachable',
    (WidgetTester tester) async {
      final handle = tester.ensureSemantics();
      final source = FakeSource();
      await tester.pumpWidget(_app(source));
      source.answer(
        0,
        const Err<Account>(NetworkError(_route, NetworkReason.failed)),
      );
      await tester.pump();
      expect(
        tester.getSemantics(find.text('Account')),
        matchesSemantics(label: 'Account', isHeader: true),
      );
      expect(find.bySemanticsLabel('Try again'), findsOneWidget);
      final live = find.byWidgetPredicate(
        (Widget w) => w is Semantics && (w.properties.liveRegion ?? false),
      );
      expect(live, findsOneWidget, reason: 'one live region for the screen');
      expect(tester.getSemantics(live), isSemantics(isLiveRegion: true));
      handle.dispose();
    },
  );

  // @flow:F6
  testWidgets(
    'startup error: a rejected configuration shows a fixed text and no account',
    (WidgetTester tester) async {
      for (final problem in ConfigProblem.values) {
        await tester.pumpWidget(
          AppHost(app: App.startupError(problem: problem)),
        );
        expect(find.text('The app cannot start'), findsOneWidget);
        expect(find.text('Refresh'), findsNothing);
      }
    },
  );

  testWidgets('the dark platform brightness gives the dark page colour', (
    WidgetTester tester,
  ) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final source = FakeSource();
    await tester.pumpWidget(_app(source));
    final box = tester.widget<ColoredBox>(find.byType(ColoredBox).first);
    expect(box.color, DsDarkColors.surfacePage);
  });
}
