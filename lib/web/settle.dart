import 'dart:async';

/// What a group of lookups produced within a time limit.
typedef Settled<K, V> = ({Map<K, V> values, Map<K, Object> errors});

/// Waits up to [limit] for [lookups] and returns the values and errors that
/// arrived by then. Lookups still running are left out of both maps and keep
/// running; results that arrive later do not change the returned maps.
Future<Settled<K, V>> settleWithin<K, V>(
  Map<K, Future<V>> lookups,
  Duration limit,
) async {
  final values = <K, V>{};
  final errors = <K, Object>{};
  await Future.wait([
    for (final e in lookups.entries)
      e.value.then<void>(
        (v) {
          values[e.key] = v;
        },
        onError: (Object error) {
          errors[e.key] = error;
        },
      ),
  ]).timeout(limit, onTimeout: () => const []);
  return (values: Map.of(values), errors: Map.of(errors));
}
