/// The account the API returns, validated at the boundary. STRICT, like the shared api-client's schema: an unknown key is an error, money is
/// a decimal STRING that stays a string, an id is a positive safe integer, the timestamp is an ISO UTC string that stays a string.
library;

import 'api_error.dart';

/// The largest integer a JSON number carries exactly (2^53 - 1): the same bound the web client's safe integers have.
const int maxSafeInt = 9007199254740991;

/// The shared decimal rule with the web client's `format` package: an optional `-`, an integer part with no leading zero, an optional
/// fraction of at least one digit, ASCII only, at most [maxDecimalLength] characters.
const int maxDecimalLength = 128;
final RegExp decimalPattern = RegExp(r'^-?(0|[1-9][0-9]*)(\.[0-9]+)?$');
final RegExp currencyPattern = RegExp(r'^[A-Z]{3}$');
final RegExp _timestamp = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d+)?Z$',
);

const int _maxDisplayName = 200;

final class Money {
  const Money(this.amount, this.currency);

  final String amount;
  final String currency;
}

final class Account {
  const Account({
    required this.id,
    required this.displayName,
    required this.balance,
    required this.updatedAt,
  });

  final int id;
  final String displayName;
  final Money balance;
  final String updatedAt;
}

Map<String, Object?>? _object(Object? value) =>
    value is Map<String, Object?> ? value : null;

bool _validTimestamp(String text) {
  final m = _timestamp.firstMatch(text);
  if (m == null) {
    return false;
  }
  final year = int.parse(m.group(1)!);
  final month = int.parse(m.group(2)!);
  final day = int.parse(m.group(3)!);
  final hour = int.parse(m.group(4)!);
  final minute = int.parse(m.group(5)!);
  final second = int.parse(m.group(6)!);
  final parsed = DateTime.tryParse(text);
  return parsed != null &&
      month >= 1 &&
      month <= 12 &&
      parsed.month == month &&
      parsed.day == day &&
      parsed.year == year &&
      hour < 24 &&
      minute < 60 &&
      second < 60;
}

/// Validates a decoded JSON document. Returns the account, or the list of issues (at most [maxIssues]); never throws.
({Account? account, List<SchemaIssue> issues}) validateAccount(Object? raw) {
  const maxIssues = 20;
  final issues = <SchemaIssue>[];
  void issue(String path, IssueCode code) {
    if (issues.length < maxIssues) {
      issues.add(SchemaIssue(path, code));
    }
  }

  final doc = _object(raw);
  if (doc == null) {
    issue(r'$', IssueCode.type);
    return (account: null, issues: issues);
  }
  for (final key in doc.keys) {
    if (!const {'id', 'displayName', 'balance', 'updatedAt'}.contains(key)) {
      issue(r'$', IssueCode.unknownKey);
      break;
    }
  }
  final id = doc['id'];
  if (id is! int) {
    issue(r'$.id', IssueCode.type);
  } else if (id < 1 || id > maxSafeInt) {
    issue(r'$.id', IssueCode.range);
  }
  final name = doc['displayName'];
  if (name is! String) {
    issue(r'$.displayName', IssueCode.type);
  } else if (name.isEmpty || name.length > _maxDisplayName) {
    issue(r'$.displayName', IssueCode.range);
  }
  final balance = _object(doc['balance']);
  String? amount;
  String? currency;
  if (balance == null) {
    issue(r'$.balance', IssueCode.type);
  } else {
    for (final key in balance.keys) {
      if (key != 'amount' && key != 'currency') {
        issue(r'$.balance', IssueCode.unknownKey);
        break;
      }
    }
    final a = balance['amount'];
    if (a is! String) {
      issue(r'$.balance.amount', IssueCode.type);
    } else if (a.length > maxDecimalLength) {
      issue(r'$.balance.amount', IssueCode.range);
    } else if (!decimalPattern.hasMatch(a)) {
      issue(r'$.balance.amount', IssueCode.format);
    } else {
      amount = a;
    }
    final c = balance['currency'];
    if (c is! String) {
      issue(r'$.balance.currency', IssueCode.type);
    } else if (!currencyPattern.hasMatch(c)) {
      issue(r'$.balance.currency', IssueCode.format);
    } else {
      currency = c;
    }
  }
  final at = doc['updatedAt'];
  if (at is! String) {
    issue(r'$.updatedAt', IssueCode.type);
  } else if (!_validTimestamp(at)) {
    issue(r'$.updatedAt', IssueCode.format);
  }
  if (issues.isNotEmpty ||
      id is! int ||
      name is! String ||
      at is! String ||
      amount == null ||
      currency == null) {
    return (account: null, issues: issues);
  }
  return (
    account: Account(
      id: id,
      displayName: name,
      balance: Money(amount, currency),
      updatedAt: at,
    ),
    issues: issues,
  );
}
