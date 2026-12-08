import 'package:flutter/widgets.dart';

import '../data/api_error.dart';
import 'error_notice.dart';
import 'remote.dart';

/// The ONLY way the app renders a remote result. All five builders are required: leaving one out does not compile, so a screen cannot
/// forget a state. It owns the live region (changes of the content are announced) and the focus: a retry moves focus to the region first,
/// because the button that was pressed is about to leave the tree.
class DataView<T> extends StatefulWidget {
  const DataView({
    required this.controller,
    required this.isEmpty,
    required this.loading,
    required this.empty,
    required this.error,
    required this.ready,
    super.key,
  });

  final RemoteController<T> controller;

  /// A ready value that has nothing to show. Say it explicitly, even for a value that is never empty: `(_) => false`.
  final bool Function(T value) isEmpty;
  final WidgetBuilder loading;
  final WidgetBuilder empty;

  /// Builds the error state. The default is [ErrorNotice]; `retry` is non-null only when the data layer says a retry can help.
  final Widget Function(
    BuildContext context,
    ErrorViewKind view,
    VoidCallback? retry,
  )
  error;
  final Widget Function(BuildContext context, T value) ready;

  /// The standard error state.
  static Widget notice(
    BuildContext context,
    ErrorViewKind view,
    VoidCallback? retry,
  ) => ErrorNotice(view: view, retry: retry);

  @override
  State<DataView<T>> createState() => _DataViewState<T>();
}

class _DataViewState<T> extends State<DataView<T>> {
  final FocusNode _region = FocusNode(debugLabel: 'data-view-region');

  @override
  void dispose() {
    _region.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (BuildContext context, Widget? _) {
        final Widget content;
        switch (widget.controller.state) {
          case RemoteLoading<T>():
            content = widget.loading(context);
          case RemoteFailure<T>(:final error):
            final view = describeError(error);
            final VoidCallback? retry = view.retryable
                ? () {
                    _region.requestFocus();
                    widget.controller.reload();
                  }
                : null;
            content = widget.error(context, view.view, retry);
          case RemoteReady<T>(:final value):
            content = widget.isEmpty(value)
                ? widget.empty(context)
                : widget.ready(context, value);
        }
        return Focus(
          focusNode: _region,
          child: Semantics(container: true, liveRegion: true, child: content),
        );
      },
    );
  }
}
