import 'dart:io';

/// Why a test that takes away file permissions cannot run here, or false
/// when it can: root ignores permission bits, so the operation it expects to
/// fail would succeed.
final Object permissionTestSkip =
    !Platform.isWindows &&
        (Process.runSync('id', ['-u']).stdout as String).trim() == '0'
    ? 'root ignores file permissions'
    : false;
