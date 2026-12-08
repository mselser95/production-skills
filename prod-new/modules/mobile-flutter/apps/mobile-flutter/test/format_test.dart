// provenance: candidate; ttl: 2027-06-30; subject: money is formatted from the decimal string with no binary float, grouped by thousands, and anything invalid is the placeholder
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/format/money.dart';

void main() {
  test('groups the integer part and keeps the fraction exactly', () {
    expect(formatMoney('1234567.8900', 'EUR'), '1,234,567.8900 EUR');
    expect(formatMoney('0', 'JPY'), '0 JPY');
    expect(formatMoney('-0.05', 'USD'), '-0.05 USD');
    expect(formatMoney('999', 'USD'), '999 USD');
    expect(formatMoney('1000', 'USD'), '1,000 USD');
    expect(formatMoney('-1000000.5', 'USD'), '-1,000,000.5 USD');
  });

  test('a value a binary float would round survives unchanged', () {
    expect(
      formatMoney('9007199254740993.000000000001', 'EUR'),
      '9,007,199,254,740,993.000000000001 EUR',
    );
    expect(formatMoney('0.1', 'EUR'), '0.1 EUR');
  });

  test('an invalid amount or currency is the placeholder, never a guess', () {
    for (final bad in <List<String>>[
      <String>['', 'EUR'],
      <String>['01', 'EUR'],
      <String>['1e3', 'EUR'],
      <String>['1,000', 'EUR'],
      <String>['12.', 'EUR'],
      <String>[' 12', 'EUR'],
      <String>['12', 'eur'],
      <String>['12', 'EU'],
      <String>['1' * 129, 'EUR'],
    ]) {
      expect(formatMoney(bad[0], bad[1]), placeholder, reason: bad.join('|'));
    }
  });
}
