// provenance: candidate; ttl: 2027-06-30; subject: the account flows run through the real widget tree on a device (opt-in lane: compiled and analysed by the gates, never executed by them)
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mobile_flutter/app.dart';
import 'package:mobile_flutter/data/account.dart';
import 'package:mobile_flutter/data/api_error.dart';
import 'package:mobile_flutter/data/cancel_token.dart';
import 'package:mobile_flutter/features/account/account_source.dart';
import 'package:mobile_flutter/shared/config.dart';

/// A source that answers from a script: no network on the device, the flow is about the screen.
final class _Scripted implements AccountSource {
  _Scripted(this._answers);

  final List<Result<Account>> _answers;
  int calls = 0;

  @override
  Future<Result<Account>> getAccount(int id, CancelToken cancel) async =>
      _answers[calls++ % _answers.length];
}

const Account _account = Account(
  id: 4821,
  displayName: 'Operating account',
  balance: Money('1234567.8900', 'EUR'),
  updatedAt: '2026-11-24T09:14:06.512Z',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // @flow:F1
  testWidgets('the account summary shows the name and the exact balance', (
    WidgetTester tester,
  ) async {
    final source = _Scripted(<Result<Account>>[const Ok<Account>(_account)]);
    await tester.pumpWidget(
      AppHost(app: App.account(source: source, accountId: 4821)),
    );
    await tester.pump();
    expect(find.text('Operating account'), findsOneWidget);
    expect(find.text('1,234,567.8900 EUR'), findsOneWidget);
  });

  // @flow:F2
  testWidgets('offline, then Try again shows the account', (
    WidgetTester tester,
  ) async {
    final source = _Scripted(<Result<Account>>[
      const Err<Account>(
        NetworkError('GET /accounts/{accountId}', NetworkReason.failed),
      ),
      const Ok<Account>(_account),
    ]);
    await tester.pumpWidget(
      AppHost(app: App.account(source: source, accountId: 4821)),
    );
    await tester.pump();
    expect(find.text('Cannot reach the server'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Operating account'), findsOneWidget);
  });

  // @flow:F6
  testWidgets('a build without its API address shows the startup error', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const AppHost(
        app: App.startupError(problem: ConfigProblem.apiBaseUrlMissing),
      ),
    );
    expect(find.text('The app cannot start'), findsOneWidget);
  });
}
