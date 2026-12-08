import 'package:flutter/widgets.dart';

import '../../data/account.dart';
import '../../format/money.dart';
import '../../shared/data_view.dart';
import '../../shared/remote.dart';
import '../../tokens/tokens.dart';
import '../../ui/button.dart';
import '../../ui/text.dart';
import 'account_source.dart';

/// One account: its display name and its balance, over the four states (loading, empty, error, ready) and one action, Refresh. The balance
/// arrives as a decimal STRING and a currency code and is shown exactly as [formatMoney] returns it. EMPTY: one account is either there or
/// it is an error, so this screen has no empty state in practice; `isEmpty` says so and `empty` is still written out.
class AccountScreen extends StatefulWidget {
  const AccountScreen({
    required this.source,
    required this.accountId,
    super.key,
  });

  final AccountSource source;
  final int accountId;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  late final RemoteController<Account> _remote = RemoteController<Account>(
    (cancel) => widget.source.getAccount(widget.accountId, cancel),
  )..reload();

  @override
  void dispose() {
    _remote.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(DsSpace.insetLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const DsText('Account', role: TextRole.heading, header: true),
          const SizedBox(height: DsSpace.stackSm),
          ListenableBuilder(
            listenable: _remote,
            builder: (BuildContext context, Widget? _) => Button(
              label: 'Refresh',
              variant: ButtonVariant.secondary,
              loading: _remote.isLoading,
              onPressed: _remote.reload,
            ),
          ),
          const SizedBox(height: DsSpace.stackSm),
          DataView<Account>(
            controller: _remote,
            isEmpty: (Account _) => false,
            loading: (BuildContext _) => const DsText('Loading the account.'),
            empty: (BuildContext _) =>
                const DsText('There is no account to show.'),
            error: DataView.notice,
            ready: (BuildContext _, Account account) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const DsText('Name', role: TextRole.label),
                DsText(account.displayName),
                const SizedBox(height: DsSpace.stackXs),
                const DsText('Balance', role: TextRole.label),
                DsText(
                  formatMoney(account.balance.amount, account.balance.currency),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
