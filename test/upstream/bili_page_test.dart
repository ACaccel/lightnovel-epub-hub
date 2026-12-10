import 'package:lightnovel_epub_hub/upstream/adapter.dart';
import 'package:test/test.dart';

String _img(int n) =>
    '<img src="/images/sloading.svg" '
    'data-src="https://img.example/1/$n.jpg" class="imagecontent lazyload">';

void main() {
  test('counts illustrations hidden on the illustration page', () {
    final page = parseBiliChapterPage(
      '<html><body><div id="acontent" class="contente">'
      '<div class="csgo"><ins class="adsbygoogle"></ins></div>'
      '<p>台版 转自 某录入组</p>'
      '${_img(1)}${_img(2)}'
      '<div id="hidden-images" style="display:none;">${_img(3)}${_img(4)}'
      '${_img(5)}</div>'
      '<div class="decoy">${_img(9)}</div>'
      '</div></body></html>',
    );

    expect(page.images, [
      for (final n in [1, 2, 3, 4, 5]) 'https://img.example/1/$n.jpg',
    ]);
    expect(page.creditLines, ['台版 转自 某录入组']);
  });

  test('passes on every line that may credit the edition', () {
    final page = parseBiliChapterPage(
      '<div id="acontent"><p>网译版</p><p>翻译：某人</p>'
      '<p>台版 转载 某论坛</p><p>他走进了房间。</p></div>',
    );
    expect(page.creditLines, ['网译版', '翻译：某人', '台版 转载 某论坛']);
  });

  test('a cut-off page is an error, not a volume without pictures', () {
    expect(
      () => parseBiliChapterPage(
        '<div id="acontent"><p>台版 转自 某录入组</p>'
        '<p>代表作……（內容加載失敗！請刷新或更換瀏覽器）</p></div>',
      ),
      throwsFormatException,
    );
  });

  group('chapter links', () {
    String page({required String prev, required String next, String? path}) =>
        '<html><body><div id="acontent"><p>text</p></div>'
        '<script>var ReadParams={url_previous:\'${path ?? '/novel/1/10.html'}\','
        'url_next:\'/novel/1/12.html\'}</script>'
        '<div id="footlink"><a class="prevlink">$prev</a>'
        '<a class="indexlink">目录</a><a class="nextlink">$next</a></div>'
        '</body></html>';

    test('tell pages from chapters and skip the catalog link', () {
      final links = parseBiliPageLinks(page(prev: '插图', next: '下一页'));
      expect(links.prevChapter, endsWith('/novel/1/10.html'));
      expect(links.prevPage, isNull);
      expect(links.nextPage, endsWith('/novel/1/12.html'));
      expect(links.nextChapter, isNull);

      final first = parseBiliPageLinks(page(prev: '返回目录', next: '第二章'));
      expect(first.prevChapter, isNull);
      expect(first.nextChapter, endsWith('/novel/1/12.html'));
    });

    test('recover a missing URL from the next chapter', () async {
      final fetched = <String>[];
      final url = await recoverChapterUrl(['a', null, 'c'], 1, (u) async {
        fetched.add(u);
        return page(prev: '插图', next: '第二章', path: '/novel/1/11.html');
      });
      expect(url, endsWith('/novel/1/11.html'));
      expect(fetched, ['c']);
    });

    test('or from the last page of the previous chapter', () async {
      // The previous chapter spans two pages; the second links onward.
      final replies = [
        page(prev: '返回目录', next: '下一页'),
        page(prev: '上一页', next: '插图'),
      ];
      final fetched = <String>[];
      final url = await recoverChapterUrl(['a', null], 1, (u) async {
        fetched.add(u);
        return replies[fetched.length - 1];
      });
      expect(fetched.first, 'a');
      expect(fetched.last, endsWith('/novel/1/12.html'));
      expect(url, endsWith('/novel/1/12.html'));
    });

    test('gives up without neighbours', () async {
      expect(
        await recoverChapterUrl([null], 0, (_) async => fail('no fetch')),
        isNull,
      );
    });
  });

  test('reads a catalog that lists chapters without volume lists', () {
    const flat =
        '<div id="volumes" class="chapter-ol">'
        '<li class="chapter-li jsChapter"><a href="/novel/9/1.html">'
        '<span class="chapter-index">初见魔N</span></a></li>'
        '<li class="chapter-li jsChapter"><a href="javascript:cid(0)">'
        '<span class="chapter-index">第二章</span></a></li></div>';
    final volume = parseFlatCatalog(flat)!.single;
    expect(volume.name, '');
    expect([for (final c in volume.chapters) c.name], ['初见魔N', '第二章']);
    expect(volume.chapters.first.url, endsWith('/novel/9/1.html'));
    expect(volume.chapters.last.url, isNull);

    final withBars = parseFlatCatalog(
      '<div id="volumes"><li class="chapter-bar">第一卷</li>'
      '<li class="jsChapter"><a href="/novel/9/1.html">一</a></li>'
      '<li class="chapter-bar">第二卷</li>'
      '<li class="jsChapter"><a href="/novel/9/2.html">二</a></li></div>',
    )!;
    expect([for (final v in withBars) v.name], ['第一卷', '第二卷']);
    expect(parseFlatCatalog('<div id="volumes"></div>'), isNull);
  });
}
