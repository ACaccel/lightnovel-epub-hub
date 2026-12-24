import 'dart:io';

import 'package:lightnovel_epub_hub/config.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Map<String, String> base;
  late List<String> warnings;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('config_test');
    for (final dir in ['web', 'engines']) {
      Directory(p.join(tmp.path, dir)).createSync();
    }
    File(p.join(tmp.path, 'job')).writeAsStringSync('');
    // A complete environment, as the image sets it.
    base = {
      'DATA_DIR': p.join(tmp.path, 'data'),
      'WEB_DIR': p.join(tmp.path, 'web'),
      'ENGINES_DIR': p.join(tmp.path, 'engines'),
      'JOB_BIN': p.join(tmp.path, 'job'),
    };
    warnings = [];
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Config read(
    Map<String, String> env, {
    String? bundleRoot,
    String? Function(String bin)? checkOpencc,
  }) => Config.read(
    {...base, ...env},
    bundleRoot: bundleRoot,
    warn: warnings.add,
    checkOpencc: checkOpencc ?? (_) => null,
  );

  List<String> errorsOf(
    Map<String, String> env, {
    String? bundleRoot,
    String? Function(String bin)? checkOpencc,
  }) {
    try {
      read(env, bundleRoot: bundleRoot, checkOpencc: checkOpencc);
    } on ConfigException catch (e) {
      return e.errors;
    }
    return const [];
  }

  test('defaults apply when nothing else is set', () {
    final config = read({});
    expect(config.host, '127.0.0.1');
    expect(config.port, 8445);
    expect(config.dataDir, p.join(tmp.path, 'data'));
    expect(config.openccBin, 'opencc');
    expect(config.upstreamVersion, 'unknown');
    expect(config.upstreamCheck, isTrue);
    expect(config.appVersion, isNull);
    expect(config.readerPort, isNull);
    expect(config.allowedHosts, isEmpty);
    expect(config.importMaxBytes, isNull);
    expect(p.isAbsolute(config.catalogSeed), isTrue);
    expect(warnings, isEmpty);
    // The data folder is created, so a first start needs no preparation.
    expect(Directory(config.dataDir).existsSync(), isTrue);
  });

  test('an empty value counts as unset for every variable', () {
    final config = read({
      for (final name in [
        'HOST',
        'PORT',
        'OPENCC_BIN',
        'CATALOG_SEED',
        'UPSTREAM_VERSION',
        'UPSTREAM_VERSION_FILE',
        'UPSTREAM_CHECK',
        'APP_UPDATE_URL',
        'OPDS_PORT',
        'OPDS_PASSWORD',
        'OPDS_URL',
        'ALLOWED_HOSTS',
        'IMPORT_MAX_BYTES',
      ])
        name: '',
    });
    expect(config.host, '127.0.0.1');
    expect(config.port, 8445);
    expect(config.openccBin, 'opencc');
    expect(config.upstreamCheck, isTrue);
    expect(config.readerPort, isNull);
    expect(config.importMaxBytes, isNull);
  });

  test('valid settings are read', () {
    final seed = File(p.join(tmp.path, 'seed.json.gz'))..writeAsStringSync('');
    final version = File(p.join(tmp.path, 'UPSTREAM_VERSION'))
      ..writeAsStringSync('v0.2.52\n');
    final config = read({
      'HOST': '0.0.0.0',
      'PORT': '9000',
      'CATALOG_SEED': seed.path,
      'UPSTREAM_VERSION_FILE': version.path,
      'UPSTREAM_CHECK': '0',
      'OPDS_PORT': '9001',
      'OPDS_PASSWORD': 'long enough',
      'OPDS_URL': 'http://192.168.1.10:9001/',
      'ALLOWED_HOSTS': 'Box.Tailnet.ts.net, nas',
      'IMPORT_MAX_BYTES': '1073741824',
    });
    expect(config.host, '0.0.0.0');
    expect(config.port, 9000);
    expect(config.catalogSeed, seed.path);
    expect(config.upstreamVersion, 'v0.2.52');
    expect(config.upstreamCheck, isFalse);
    expect(config.readerPort, 9001);
    expect(config.readerPassword, 'long enough');
    expect(config.readerUrl, 'http://192.168.1.10:9001');
    expect(config.allowedHosts, {'box.tailnet.ts.net', 'nas'});
    expect(config.importMaxBytes, 1073741824);
    expect(read({'UPSTREAM_CHECK': '1'}).upstreamCheck, isTrue);
    // The variable wins over the file.
    expect(
      read({
        'UPSTREAM_VERSION': 'v9',
        'UPSTREAM_VERSION_FILE': version.path,
      }).upstreamVersion,
      'v9',
    );
  });

  test('every problem is reported, all at once', () {
    final errors = errorsOf({
      'HOST': 'not a host!',
      'PORT': '70000',
      'DATA_DIR': p.join(tmp.path, 'job', 'data'),
      'WEB_DIR': p.join(tmp.path, 'absent-web'),
      'ENGINES_DIR': p.join(tmp.path, 'absent-engines'),
      'JOB_BIN': p.join(tmp.path, 'absent-job'),
      'OPENCC_BIN': '/nowhere/opencc',
      'CATALOG_SEED': p.join(tmp.path, 'absent-seed.json.gz'),
      'UPSTREAM_VERSION_FILE': p.join(tmp.path, 'absent-version'),
      'UPSTREAM_CHECK': 'off',
      'APP_UPDATE_URL': 'ftp://example.org/feed',
      'ALLOWED_HOSTS': 'box.ts.net:8445',
      'IMPORT_MAX_BYTES': '2GB',
    }, checkOpencc: (bin) => 'No such file or directory');
    for (final name in [
      'HOST',
      'PORT',
      'DATA_DIR',
      'WEB_DIR',
      'ENGINES_DIR',
      'JOB_BIN',
      'OPENCC_BIN',
      'CATALOG_SEED',
      'UPSTREAM_VERSION_FILE',
      'UPSTREAM_CHECK',
      'APP_UPDATE_URL',
      'ALLOWED_HOSTS',
      'IMPORT_MAX_BYTES',
    ]) {
      expect(
        errors.where((e) => e.startsWith('$name ') || e.startsWith('$name:')),
        hasLength(1),
        reason: '$name in $errors',
      );
    }
    expect(errors, hasLength(13));
  });

  test('values that would only fail later are refused', () {
    for (final (name, value) in [
      ('HOST', '999.1.1.1'),
      ('HOST', 'a b'),
      ('PORT', '0'),
      ('PORT', 'web'),
      ('UPSTREAM_CHECK', 'false'),
      ('UPSTREAM_CHECK', 'true'),
      ('IMPORT_MAX_BYTES', '0'),
      ('IMPORT_MAX_BYTES', '-5'),
      ('ALLOWED_HOSTS', 'http://box.ts.net'),
      ('OPDS_PORT', '8445'),
      ('OPDS_PASSWORD', 'long enough'),
      ('OPDS_URL', 'http://192.168.1.10:9001'),
    ]) {
      expect(errorsOf({name: value}), isNotEmpty, reason: '$name=$value');
    }
    for (final host in ['::', '::1', 'localhost', 'nas.lan', '192.168.1.5']) {
      expect(errorsOf({'HOST': host}), isEmpty, reason: host);
    }
  });

  test('the data folder must take new files', () {
    final file = File(p.join(tmp.path, 'a-file'))..writeAsStringSync('');
    expect(
      errorsOf({'DATA_DIR': file.path}).single,
      startsWith('DATA_DIR ${file.path} cannot be written'),
    );
    final existing = Directory(p.join(tmp.path, 'kept'))..createSync();
    File(p.join(existing.path, 'app.db')).writeAsStringSync('x');
    read({'DATA_DIR': existing.path});
    // The check leaves nothing behind.
    expect(existing.listSync().map((e) => p.basename(e.path)), ['app.db']);
  });

  test('a snapshot or version file is only required when named', () {
    // The default ones may be absent (see the Windows build below, whose
    // folder here has neither). One the deployment names must exist.
    expect(read({}).catalogSeed, p.absolute('seed/catalog.json.gz'));
    expect(
      errorsOf({'CATALOG_SEED': p.join(tmp.path, 'none.gz')}).single,
      contains('CATALOG_SEED'),
    );
    expect(
      errorsOf({'UPSTREAM_VERSION_FILE': p.join(tmp.path, 'none')}).single,
      contains('UPSTREAM_VERSION_FILE'),
    );
  });

  test('the OpenCC tool is run once', () {
    final asked = <String>[];
    read(
      {'OPENCC_BIN': '/opt/opencc/bin/opencc'},
      checkOpencc: (bin) {
        asked.add(bin);
        return null;
      },
    );
    expect(asked, ['/opt/opencc/bin/opencc']);
    expect(
      errorsOf({}, checkOpencc: (_) => 'exited with 1').single,
      'OPENCC_BIN opencc cannot run: exited with 1',
    );
    // A relative path would stop resolving once the server leaves its
    // starting directory, so it is refused before it is run.
    expect(
      errorsOf({'OPENCC_BIN': 'tools/opencc'}).single,
      'OPENCC_BIN tools/opencc must be a command name or an absolute path',
    );
    // The real check: the tool the tests run with (the test image has
    // OpenCC installed; the Windows checks name the bundled copy), then one
    // that is not there.
    final installed = Platform.environment['OPENCC_BIN'];
    expect(
      Config.read({
        ...base,
        'OPENCC_BIN': ?installed,
      }, warn: warnings.add).openccBin,
      installed ?? 'opencc',
    );
    expect(
      () => Config.read({...base, 'OPENCC_BIN': p.join(tmp.path, 'no-opencc')}),
      throwsA(
        isA<ConfigException>().having(
          (e) => e.errors.single,
          'error',
          startsWith('OPENCC_BIN'),
        ),
      ),
    );
  });

  test('the shared readers resolve what the job and smoke test need', () {
    expect(openccBinOf(const {}), 'opencc');
    expect(openccBinOf(const {'OPENCC_BIN': ''}), 'opencc');
    expect(openccBinOf(const {'OPENCC_BIN': '/x/opencc'}), '/x/opencc');
    expect(enginesDirOf(const {}), 'engines');
    expect(catalogSeedOf(const {}), (
      path: 'seed/catalog.json.gz',
      chosen: false,
    ));
    expect(catalogSeedOf(const {'CATALOG_SEED': '/s.gz'}), (
      path: '/s.gz',
      chosen: true,
    ));
    expect(envValue(const {'A': ''}, 'A'), isNull);
    expect(envValue(const {}, 'A'), isNull);
    expect(envValue(const {'A': 'b'}, 'A'), 'b');
  });

  group('Windows build', () {
    late String root;

    setUp(() {
      // The folder's layout; paths with `\` are single names off Windows,
      // which is enough for a folder that only has to exist.
      root = p.join(tmp.path, 'bundle');
      Directory(p.join(root, 'web')).createSync(recursive: true);
      Directory(p.join(root, 'engines')).createSync();
      File(p.join(root, r'bin\job.exe')).createSync(recursive: true);
      base = {};
    });

    test('defaults resolve inside the folder', () {
      File(p.join(root, 'VERSION')).writeAsStringSync('0.4.0\n');
      File(p.join(root, 'UPSTREAM_VERSION')).writeAsStringSync('v0.2.52\n');
      final asked = <String>[];
      final config = read(
        {},
        bundleRoot: root,
        checkOpencc: (bin) {
          asked.add(bin);
          return null;
        },
      );
      expect(config.dataDir, p.join(root, 'data'));
      expect(config.webDir, p.join(root, 'web'));
      expect(config.enginesDir, p.join(root, 'engines'));
      expect(config.jobCommand.executable, p.join(root, r'bin\job.exe'));
      expect(config.catalogSeed, p.join(root, r'seed\catalog.json.gz'));
      expect(asked, [p.join(root, r'opencc\bin\opencc.exe')]);
      expect(config.appVersion, '0.4.0');
      expect(config.upstreamVersion, 'v0.2.52');
      // It serves this computer only and announces no engine updates.
      expect(config.host, '127.0.0.1');
      expect(config.upstreamCheck, isFalse);
      expect(warnings, isEmpty);
    });

    test('empty paths fall back to the folder, not the current one', () {
      File(p.join(root, 'VERSION')).writeAsStringSync('0.4.0');
      final config = read({
        'DATA_DIR': '',
        'WEB_DIR': '',
        'ENGINES_DIR': '',
        'JOB_BIN': '',
      }, bundleRoot: root);
      expect(config.dataDir, p.join(root, 'data'));
      expect(config.webDir, p.join(root, 'web'));
      expect(config.enginesDir, p.join(root, 'engines'));
      expect(config.jobCommand.executable, p.join(root, r'bin\job.exe'));
      // The snapshot and the upstream version file are not there, and
      // neither was named: no error.
      expect(File(config.catalogSeed).existsSync(), isFalse);
      expect(config.upstreamVersion, 'unknown');
    });

    test('a missing VERSION is reported, not silently 0.0.0', () {
      final config = read({}, bundleRoot: root);
      expect(config.appVersion, '0.0.0');
      expect(warnings.single, contains('VERSION'));
      expect(warnings.single, contains('0.0.0'));
    });

    test('settings the build ignores are named', () {
      File(p.join(root, 'VERSION')).writeAsStringSync('0.4.0');
      final config = read({
        'HOST': '0.0.0.0',
        'OPDS_PORT': '8446',
        'OPDS_PASSWORD': 'x',
        'OPDS_URL': 'not a url',
        'UPSTREAM_CHECK': '1',
      }, bundleRoot: root);
      expect(config.host, '127.0.0.1');
      expect(config.readerPort, isNull);
      expect(config.readerPassword, isNull);
      expect(config.upstreamCheck, isFalse);
      expect(warnings.single, contains('HOST'));
      for (final name in ['OPDS_PORT', 'OPDS_PASSWORD', 'OPDS_URL']) {
        expect(warnings.single, contains(name));
      }
      expect(warnings.single, contains('UPSTREAM_CHECK'));
    });
  });
}
