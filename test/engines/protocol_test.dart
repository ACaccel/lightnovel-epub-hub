import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:test/test.dart';

void main() {
  test('NovelInfo reads ids as strings or numbers and drops empty values', () {
    final info = NovelInfo.fromJson({
      'id': 12,
      'title': '书',
      'tags': ['a', '', 3, 'b'],
      'publisher': '',
      'description': '简介',
      'volumes': [
        {'name': '第1卷', 'chapterCount': 2.0, 'key': 'k'},
      ],
    });
    expect(info.id, 12);
    expect(info.author, '');
    expect(info.tags, ['a', 'b']);
    expect(info.publisher, isNull);
    expect(info.description, '简介');
    expect(info.coverUrl, isNull);
    expect(info.blocked, isFalse);
    expect(info.volumes.single.chapterCount, 2);
    expect(NovelInfo.fromJson({'id': '12'}).volumes, isEmpty);
    expect(() => NovelInfo.fromJson({'title': 'x'}), throwsFormatException);
  });

  test('NovelInfo and VolumeInfo round-trip through JSON', () {
    final info = NovelInfo.fromJson({
      'id': '5',
      'title': '书',
      'author': '某',
      'status': '连载',
      'tags': ['a'],
      'publisher': 'P',
      'description': 'D',
      'coverUrl': 'https://x/y.jpg',
      'blocked': true,
      'volumes': [
        {
          'name': '第1卷',
          'chapterCount': 4,
          'key': 'k',
          'hasIllustrations': true,
        },
      ],
    });
    final again = NovelInfo.fromJson(info.toJson());
    expect(again.toJson(), info.toJson());
    expect(info.toJson()['id'], '5');
    expect(again.volumes.single.hasIllustrations, isTrue);
    expect(VolumeInfo.fromJson({'name': 'v'}).key, '');
  });

  test('ProbeEntry defaults every absent field', () {
    final e = ProbeEntry.fromJson({'id': '9', 'words': 1200});
    expect(e.id, 9);
    expect(e.words, '1200');
    expect(e.title, '');
    expect(e.missing, isFalse);
    expect(e.error, isNull);
    expect(e.tags, isEmpty);
    final full = ProbeEntry.fromJson({
      'id': 1,
      'title': 't',
      'tags': ['x', ''],
      'blocked': true,
      'error': 'boom',
      'coverUrl': 'u',
    });
    expect(full.tags, ['x']);
    expect(full.blocked, isTrue);
    expect(full.error, 'boom');
    expect(full.coverUrl, 'u');
  });

  test('VolumeInspection with an error carries nothing else', () {
    final v = VolumeInspection.fromJson({
      'volume': '第1卷',
      'error': 'missing',
      'creditLines': ['x'],
    });
    expect(v.toJson(), {'volume': '第1卷', 'error': 'missing'});
    final ok = VolumeInspection.fromJson({
      'volume': '第1卷',
      'creditLines': ['台版', ''],
      'illustrations': 3,
      'illustrationsPartial': true,
      'imagesChecked': 2,
      'imagesDead': 1,
      'sampleChars': 800.0,
      'blocked': true,
    });
    expect(ok.creditLines, ['台版']);
    expect(ok.sampleChars, 800);
    expect(VolumeInspection.fromJson(ok.toJson()).toJson(), ok.toJson());
  });

  test('errorText drops Dart type prefixes', () {
    expect(errorText(StateError('bad')), 'bad');
    expect(errorText(const FormatException('worse')), 'worse');
    expect(errorText(ArgumentError('arg')), 'arg');
    expect(errorText(Exception('plain')), 'plain');
    expect(errorText(ArgumentError()), 'Invalid argument(s)');
    expect(errorText(42), '42');
  });
}
