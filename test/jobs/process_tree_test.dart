import 'dart:convert';
import 'dart:io';

import 'package:lightnovel_epub_hub/jobs/process_tree.dart';
import 'package:test/test.dart';

import '../support/dart_program.dart';

void main() {
  test('killTree ends a running process', () async {
    final command = await dartProgram('''
import 'dart:async';

Future<void> main() async {
  print('ready');
  await Completer<void>().future;
}
''');
    final process = await Process.start(command.first, command.sublist(1));
    addTearDown(process.kill);
    await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((line) => line == 'ready');

    killTree(process);

    await process.exitCode.timeout(const Duration(seconds: 20));
  });
}
