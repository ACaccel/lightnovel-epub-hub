import 'dart:async';

import 'package:lightnovel_epub_hub/web/settle.dart';
import 'package:test/test.dart';

void main() {
  test('returns values and errors that arrive in time', () async {
    final result = await settleWithin({
      'a': Future.value(1),
      'b': Future<int>.error(StateError('down')),
    }, const Duration(seconds: 1));
    expect(result.values, {'a': 1});
    expect(result.errors.keys, ['b']);
  });

  test('leaves out lookups still running at the limit', () async {
    final slow = Completer<int>();
    final result = await settleWithin({
      'a': Future.value(1),
      'b': slow.future,
    }, const Duration(milliseconds: 10));
    expect(result.values, {'a': 1});
    expect(result.errors, isEmpty);

    // A late result neither changes the returned maps nor goes unhandled.
    slow.completeError(StateError('late'));
    await Future<void>.delayed(Duration.zero);
    expect(result.values, {'a': 1});
    expect(result.errors, isEmpty);
  });
}
