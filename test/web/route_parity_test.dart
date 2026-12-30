import 'dart:io';

import 'package:test/test.dart';

// The browser tests run against web/dev/mock.js: every route it serves must
// exist in the server, or they pass against an API that is not there. Both
// files are read as text.

/// A path the mock serves: the [methods] it names, and whether it answers
/// [every] method. [path] is a sample of it, with made-up ids.
typedef _Served = ({Set<String> methods, bool every, String path, int line});

typedef _Route = ({String method, String path, RegExp pattern});

/// Fewer routes than this in either file means its parser no longer reads it.
const _atLeast = 20;

List<_Served> _mockRoutes(List<String> lines) {
  // A prefix is read as the path of its own name.
  final literal = RegExp(
    r"(?:(?:\bp|pathname) === |\bp\.startsWith\()'(/api/[^']*)'",
  );
  final pattern = RegExp(r'\bp\.match\(/\^(.*?)\$/\)');
  final method = RegExp(r"method === '([A-Z]+)'");
  final routes = <_Served>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final paths = [
      for (final m in literal.allMatches(line)) m[1]!,
      for (final m in pattern.allMatches(line)) _sample(m[1]!),
    ];
    if (paths.isEmpty) {
      // A way of matching a path that this parser does not know.
      final unread =
          line.contains('p.match(') ||
          RegExp(r'\bp\.(endsWith|includes)\(|\bcase .*/api/').hasMatch(line);
      expect(unread, isFalse, reason: 'mock.js:${i + 1} is not understood');
      continue;
    }
    var methods = {for (final m in method.allMatches(line)) m[1]!};
    var every = methods.isEmpty;
    // The methods inside a prefix block belong to the paths it tells apart.
    if (methods.isEmpty &&
        line.trimRight().endsWith('{') &&
        !line.contains('p.startsWith(')) {
      // Methods the block of this condition tells apart.
      final indent = line.length - line.trimLeft().length;
      for (var j = i + 1; j < lines.length; j++) {
        if (lines[j].trimRight() == '${' ' * indent}}') break;
        methods.addAll(method.allMatches(lines[j]).map((m) => m[1]!));
      }
      // With methods told apart, the others are answered only by a return
      // at the end of the block.
      every =
          methods.isEmpty ||
          lines
              .skip(i + 1)
              .takeWhile((l) => l.trimRight() != '${' ' * indent}}')
              .any((l) => l.startsWith('${' ' * (indent + 2)}return json('));
    }
    for (final path in paths) {
      routes.add((methods: methods, every: every, path: path, line: i + 1));
    }
  }
  return routes;
}

/// A path that the body of a mock.js regular expression matches.
String _sample(String source) {
  final path = source
      .replaceAll(r'\/', '/')
      .replaceAll(RegExp(r'\(?\[a-z0-9\]\+\)?'), 'wenku8')
      .replaceAll(RegExp(r'\(?\\d\+\)?'), '12');
  expect(
    path,
    matches(RegExp(r'^/api/[a-z0-9/-]+$')),
    reason: 'mock.js pattern $source is not understood',
  );
  return path;
}

List<_Route> _apiRoutes(String source) {
  final call = RegExp(r"\.\.(get|post|put|delete|patch|head)\(\s*'([^']*)'");
  return [
    for (final m in call.allMatches(source))
      if (m[2]!.startsWith('/api/'))
        (
          method: m[1]!.toUpperCase(),
          path: m[2]!,
          pattern: RegExp(
            '^${m[2]!.replaceAll(r'$_id', r'\d{1,18}').replaceAll(r'$_src', '[a-z0-9]+')}\$',
          ),
        ),
  ];
}

void main() {
  late List<_Served> mock;
  late List<_Route> api;
  setUpAll(() {
    mock = _mockRoutes(File('web/dev/mock.js').readAsLinesSync());
    api = _apiRoutes(File('lib/web/api.dart').readAsStringSync());
  });

  test('both route tables are read', () {
    expect(mock.length, greaterThanOrEqualTo(_atLeast));
    expect(api.length, greaterThanOrEqualTo(_atLeast));
  });

  test('every route of the mock exists in the API', () {
    final missing = <String>[];
    for (final served in mock) {
      final methods = [
        for (final route in api)
          if (route.pattern.hasMatch(served.path)) route.method,
      ];
      final absent = served.methods.difference(methods.toSet());
      if (methods.isEmpty || absent.isNotEmpty) {
        missing.add(
          'mock.js:${served.line} ${absent.join('/')} ${served.path}',
        );
      }
    }
    expect(missing, isEmpty);
  });

  // Informational: the browser tests cannot exercise these.
  test('lists the API routes the mock lacks', () {
    final lacking = [
      for (final route in api)
        if (!mock.any(
          (s) =>
              route.pattern.hasMatch(s.path) &&
              (s.every || s.methods.contains(route.method)),
        ))
          '${route.method} ${route.path}',
    ];
    if (lacking.isNotEmpty) {
      // ignore: avoid_print
      print('API routes without a mock:\n  ${lacking.join('\n  ')}');
    }
  });
}
