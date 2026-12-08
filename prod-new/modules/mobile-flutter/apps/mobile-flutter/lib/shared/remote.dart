import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/api_error.dart';
import '../data/cancel_token.dart';

/// The state of one remote value: loading, failed (with the typed error) or ready. Sealed: a `switch` over it is exhaustive.
sealed class Remote<T> {
  const Remote();
}

final class RemoteLoading<T> extends Remote<T> {
  const RemoteLoading();
}

final class RemoteFailure<T> extends Remote<T> {
  const RemoteFailure(this.error);

  final ApiError error;
}

final class RemoteReady<T> extends Remote<T> {
  const RemoteReady(this.value);

  final T value;
}

/// Loads one value and keeps its [Remote] state. A reload cancels the call in flight and ignores any late answer of an older call; the
/// controller cancels its call when it is disposed, so a screen that goes away leaves nothing running.
class RemoteController<T> extends ChangeNotifier {
  RemoteController(this._load);

  final Future<Result<T>> Function(CancelToken cancel) _load;

  Remote<T> _state = const RemoteLoading();
  CancelToken? _inFlight;
  int _generation = 0;
  bool _disposed = false;

  Remote<T> get state => _state;

  bool get isLoading => _state is RemoteLoading<T>;

  /// Starts a load (the first one, or a reload): the state becomes loading at once.
  void reload() {
    _inFlight?.cancel();
    final token = CancelToken();
    _inFlight = token;
    final mine = ++_generation;
    _state = const RemoteLoading();
    notifyListeners();
    unawaited(
      _load(token).then((Result<T> result) {
        if (_disposed || mine != _generation) {
          return;
        }
        _state = switch (result) {
          Ok<T>(:final value) => RemoteReady<T>(value),
          Err<T>(:final error) => RemoteFailure<T>(error),
        };
        notifyListeners();
      }),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _inFlight?.cancel();
    super.dispose();
  }
}
