import 'package:lightnovel_epub_hub/db.dart';
import 'package:lightnovel_epub_hub/engines/protocol.dart';
import 'package:lightnovel_epub_hub/epub/quality.dart';
import 'package:lightnovel_epub_hub/probe/probe_store.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const _v1 = VolumeInfo('第一卷', 5, 'k1', hasIllustrations: true);
const _v2 = VolumeInfo('第二卷', 5, 'k2', hasIllustrations: true);
const _v3 = VolumeInfo('第三卷', 5, 'k3');
const _volumes = [_v1, _v2, _v3];

VolumeInspection _tw(String volume, {int? pictures = 10, int? chars}) =>
    VolumeInspection(
      volume: volume,
      creditLines: const ['台版 转自 轻之国度'],
      illustrations: pictures,
      imagesChecked: 1,
      sampleChars: chars,
    );

void main() {
  late Database db;
  late ProbeStore store;

  setUp(() {
    db = openMemoryDatabase();
    store = ProbeStore(db);
  });
  tearDown(() => db.close());

  void download(
    String volume, {
    String editions = 'fan',
    int images = 3,
    int missing = 1,
    String? key,
  }) => db.execute(
    'INSERT INTO downloads (source, book_id, book_title, volume_name, '
    'volume_key, chapter_count, variant, file_path, created_at, editions, '
    "sources, images, missing_images) VALUES ('s', 1, 'b', ?, ?, 5, "
    "'tw', ?, 'x', ?, '百度貼吧', ?, ?)",
    [
      volume,
      key ?? _volumes.firstWhere((v) => v.name == volume).key,
      '$volume.epub',
      editions,
      images,
      missing,
    ],
  );

  test('stores parsed credits and reports them per volume', () {
    store.save(
      's',
      1,
      _v1,
      const VolumeInspection(
        volume: '第一卷',
        creditLines: ['台版 转自 轻之国度'],
        illustrations: 10,
        illustrationsPartial: true,
        sampleChars: 120,
      ),
    );
    final view = store.views('s', 1, _volumes)['第一卷']!;
    expect(view.illustrationsPartial, isTrue);
    expect(view.editions, [Edition.taiwan]);
    expect(view.groups, ['轻之国度']);
    expect(view.illustrations, 10);
    expect(view.sampled, isTrue);
    expect(view.short, isTrue);
    expect(view.inferred, isFalse);
    expect(view.toJson().keys, containsAll(['imagesDead', 'fromDownload']));
  });

  test('reads credits the way downloaded files are read', () {
    VolumeInspection credits(String volume, List<String> lines) =>
        VolumeInspection(volume: volume, creditLines: lines, sampleChars: 900);
    store.save('s', 1, _v1, credits('第一卷', ['网译版', '翻译：某人']));
    store.save('s', 1, _v2, credits('第二卷', ['翻译：某人']));
    store.save('s', 1, _v3, credits('第三卷', ['他说这是翻译的问题，对吧？']));
    var views = store.views('s', 1, _volumes);
    expect(views['第一卷']!.editions, [Edition.fan]);
    expect(views['第一卷']!.editionInferred, isFalse);
    expect(views['第二卷']!.editions, [Edition.fan]);
    expect(views['第二卷']!.editionInferred, isTrue);
    expect(views['第二卷']!.toJson()['editionInferred'], isTrue);
    expect(views['第三卷']!.editions, isEmpty);

    // A book the source files as a web novel gets web版 instead.
    db.execute(
      'INSERT INTO books (source, id, title, title_norm, indexed_at, web) '
      "VALUES ('s', 1, 'b', 'b', 'x', 1)",
    );
    store.save('s', 1, _v2, credits('第二卷', ['翻译：某人']));
    views = store.views('s', 1, _volumes);
    expect(views['第二卷']!.editions, [Edition.web]);
    expect(views['第二卷']!.editionInferred, isTrue);
  });

  test('a download keeps its inferred edition mark', () {
    download('第一卷');
    db.execute('UPDATE downloads SET edition_inferred = 1');
    final view = store.views('s', 1, _volumes)['第一卷']!;
    expect(view.fromDownload, isTrue);
    expect(view.editionInferred, isTrue);
  });

  test('a new volume key replaces the old probe', () {
    store.save('s', 1, _v1, _tw('第一卷'));
    const changed = VolumeInfo('第一卷', 6, 'k1b');
    expect(store.stale('s', 1, [changed]), [changed]);
    store.save('s', 1, changed, _tw('第一卷', pictures: null));
    expect(
      db.select('SELECT volume_key FROM probes').single['volume_key'],
      'k1b',
    );
  });

  test('fresh probes and downloaded volumes are not stale', () {
    final now = DateTime.utc(2026, 12, 7);
    store.save('s', 1, _v1, _tw('第一卷'), at: now);
    store.save(
      's',
      1,
      _v2,
      const VolumeInspection(volume: '第二卷', error: 'boom'),
      at: now,
    );
    download('第三卷');
    expect(store.stale('s', 1, _volumes, now: now), isEmpty);
    // Errors are retried after an hour, successes after 30 days.
    expect(
      store.stale('s', 1, _volumes, now: now.add(const Duration(hours: 2))),
      [_v2],
    );
    expect(
      store.stale('s', 1, _volumes, now: now.add(const Duration(days: 31))),
      [_v1, _v2],
    );
  });

  test('downloads win over probes and feed the inference', () {
    download('第一卷', editions: 'tw');
    store.save('s', 1, _v1, _tw('第一卷', pictures: 99));
    store.save('s', 1, _v2, _tw('第二卷'));
    final views = store.views('s', 1, _volumes, pending: {'第三卷'});
    expect(views['第一卷']!.fromDownload, isTrue);
    expect(views['第一卷']!.illustrations, 3);
    expect(views['第一卷']!.imagesDead, 1);
    final third = views['第三卷']!;
    expect(third.inferred, isTrue);
    expect(third.pending, isTrue);
    expect(third.sampled, isFalse);
    expect(third.editions, [Edition.taiwan]);
    // Groups differ between the download and the probe.
    expect(third.groups, isEmpty);
  });

  test('no inference when probed volumes disagree or lack credits', () {
    store.save('s', 1, _v1, _tw('第一卷'));
    download('第二卷', editions: 'fan');
    expect(store.views('s', 1, _volumes).containsKey('第三卷'), isFalse);

    db.execute('DELETE FROM downloads');
    store.save('s', 1, _v2, const VolumeInspection(volume: '第二卷'));
    expect(store.views('s', 1, _volumes).containsKey('第三卷'), isFalse);
  });

  test('a failed probe keeps its error and gets the inferred edition', () {
    store.save('s', 1, _v1, _tw('第一卷'));
    store.save('s', 1, _v2, const VolumeInspection(volume: '第二卷', error: 'x'));
    final second = store.views('s', 1, _volumes, bookBlocked: true)['第二卷']!;
    expect(second.error, 'x');
    expect(second.inferred, isTrue);
    expect(second.blocked, isTrue);
  });

  test('a download of an older chapter list does not describe the volume', () {
    download('第一卷', editions: 'tw', key: 'k1-before');
    expect(store.stale('s', 1, _volumes), [_v1, _v2, _v3]);
    expect(store.views('s', 1, _volumes), isEmpty);
  });

  test('a download whose pictures all failed still has illustrations', () {
    download('第一卷', images: 0, missing: 4);
    final view = store.views('s', 1, _volumes)['第一卷']!;
    expect(view.illustrations, 0);
    expect(view.imagesDead, 4);
  });
}
