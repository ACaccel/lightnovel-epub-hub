import 'dart:io';

import 'package:test/test.dart';

void main() {
  // Upstream changes then touch one file; see the rules in AGENTS.md.
  test('only the adapter imports the upstream package', () {
    final importers = [
      for (final dir in ['bin', 'lib'])
        for (final file in Directory(
          dir,
        ).listSync(recursive: true).whereType<File>())
          if (file.path.endsWith('.dart') &&
              file.readAsStringSync().contains('package:bili_novel_packer'))
            file.path.replaceAll(r'\', '/'),
    ];
    expect(importers, ['lib/upstream/adapter.dart']);
  });
}
