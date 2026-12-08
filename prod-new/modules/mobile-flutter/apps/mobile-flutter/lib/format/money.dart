import '../data/account.dart';

/// What is shown when an amount cannot be formatted.
const String placeholder = '—';

/// A decimal string and an ISO currency code as text, WITHOUT a binary float: the integer part is grouped by thousands, the fraction is kept
/// exactly as given (`1234567.8900` -> `1,234,567.8900 EUR`). There is no locale data in this slice, so there is no currency symbol and no
/// locale-specific separator; a team that needs them adds a formatting package on purpose. Anything that is not a valid decimal or code
/// is the [placeholder], never a guess.
String formatMoney(String amount, String currency) {
  if (amount.length > maxDecimalLength ||
      !decimalPattern.hasMatch(amount) ||
      !currencyPattern.hasMatch(currency)) {
    return placeholder;
  }
  final negative = amount.startsWith('-');
  final unsigned = negative ? amount.substring(1) : amount;
  final dot = unsigned.indexOf('.');
  final whole = dot < 0 ? unsigned : unsigned.substring(0, dot);
  final fraction = dot < 0 ? '' : unsigned.substring(dot);
  final grouped = StringBuffer();
  for (var i = 0; i < whole.length; i++) {
    if (i > 0 && (whole.length - i) % 3 == 0) {
      grouped.write(',');
    }
    grouped.write(whole[i]);
  }
  return '${negative ? '-' : ''}$grouped$fraction $currency';
}
