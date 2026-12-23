import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'cover_match.dart';
import 'href.dart';

/// Gives upstream's web-like EPUB the conventions of a published Chinese
/// ebook. Works on upstream's markup but degrades to a no-op for anything it
/// does not recognise, so an upstream change can only lose an improvement.
///
/// - Adds a stylesheet (indent, line height, illustration pages) linked after
///   upstream's own.
/// - Turns upstream's `div.chapter-title` into a real heading.
/// - Gives standalone images their own page, and moves a volume's colour
///   pages ahead of its front-matter text.
/// - Moves repost credits (scan group, typist, disclaimers) to a page at the
///   end of the book.
/// - Replaces drawn separator lines and half-width punctuation next to
///   Chinese text.
/// - Adds a cover page as the first page, using the full-size scan of the
///   cover when the front matter has one ([readEntry] supplies image bytes).
///
/// Mutates the parsed documents, records changed entries in [changed] and
/// returns the new entries to add to the archive.
Map<String, List<int>> applyLayout({
  required Map<String, XmlDocument> xhtmlDocs,
  required Map<String, XmlDocument> xmlDocs,
  required Set<String> changed,
  required String language,
  List<int>? Function(String path)? readEntry,
}) {
  final opfPath = xmlDocs.keys.where((k) => k.toLowerCase().endsWith('.opf'));
  if (opfPath.isEmpty) return const {};
  return _Book(
    opfPath: opfPath.first,
    xhtmlDocs: xhtmlDocs,
    xmlDocs: xmlDocs,
    changed: changed,
    simplified: language == 'zh-CN',
    readEntry: readEntry,
  ).apply();
}

const _cssName = 'bili-layout.css';
const _coverName = 'bili-cover.xhtml';
const _creditsName = 'bili-credits.xhtml';

final _separator = RegExp(r'^[\s　]*([─━—\-－=＝_＿*＊~～·•◇◆☆★○●※]\s*){3,}$');
final _creditMarker = RegExp(
  r'轉自|转自|錄入|录入|掃圖|扫图|修圖|修图|輕之國度|轻之国度|lightnovel|LKID|轉載|转载|僅供|仅供',
  caseSensitive: false,
);
const _illustrationTitles = {'插圖', '插图', '彩插', '彩頁', '彩页', '插畫', '插画'};

// A run of half-width marks, plus a stray space before a closing bracket.
final _halfPunct = RegExp(r'[?!,;:]+(?: (?=[」』）》〉]))?');
const _fullPunct = {'?': '？', '!': '！', ',': '，', ';': '；', ':': '：'};

class _Book {
  final String opfPath;
  final Map<String, XmlDocument> xhtmlDocs;
  final Map<String, XmlDocument> xmlDocs;
  final Set<String> changed;
  final bool simplified;
  final List<int>? Function(String path)? readEntry;

  late final XmlDocument opf = xmlDocs[opfPath]!;
  late final String opfDir = p.posix.dirname(opfPath);
  late final XmlElement manifest = _child(opf.rootElement, 'manifest')!;
  late final XmlElement spine = _child(opf.rootElement, 'spine')!;
  late final XmlElement metadata = _child(opf.rootElement, 'metadata')!;
  final Map<String, List<int>> added = {};

  _Book({
    required this.opfPath,
    required this.xhtmlDocs,
    required this.xmlDocs,
    required this.changed,
    required this.simplified,
    this.readEntry,
  });

  String get lang => simplified ? 'zh-CN' : 'zh-TW';
  String get cssPath => _inOpfDir(_cssName);

  Map<String, List<int>> apply() {
    if (_child(opf.rootElement, 'manifest') == null ||
        _child(opf.rootElement, 'spine') == null ||
        _child(opf.rootElement, 'metadata') == null) {
      return const {};
    }
    final credits = <List<XmlElement>>[];
    for (final path in _spinePaths()) {
      final doc = xhtmlDocs[path]!;
      final body = _first(doc.rootElement, 'body');
      if (body == null) continue;
      _headingFromTitleDiv(body);
      _fixPunctuation(body);
      _markIllustrations(body);
      final moved = _takeCredits(body);
      if (moved != null) credits.add(moved);
      _replaceSeparators(body);
      if (moved != null || _illustrationTitles.contains(_title(body))) {
        _illustrationsFirst(body);
      }
      _linkCss(path, doc);
      changed.add(path);
    }
    final navPath = _navPath();
    if (navPath != null) {
      _linkCss(navPath, xhtmlDocs[navPath]!);
      changed.add(navPath);
    }
    if (credits.isNotEmpty) _addCreditsPage(credits, navPath);
    _useFullSizeCover();
    _addCoverPage();
    _addManifestItem('bili-css', _cssName, 'text/css');
    added[cssPath] = utf8.encode(_css);
    changed.add(opfPath);
    return added;
  }

  // ---- chapters ----

  void _headingFromTitleDiv(XmlElement body) {
    for (final div in body.childElements.toList()) {
      if (div.name.local != 'div' || !_hasClass(div, 'chapter-title')) continue;
      div.replace(
        XmlElement(
          XmlName('h2'),
          [for (final a in div.attributes) a.copy()],
          [for (final c in div.children) c.copy()],
        ),
      );
    }
  }

  String _title(XmlElement body) {
    for (final el in body.childElements) {
      if (_hasClass(el, 'chapter-title')) return el.innerText.trim();
    }
    return '';
  }

  void _fixPunctuation(XmlElement body) {
    for (final node in body.descendants.whereType<XmlText>().toList()) {
      if (node is XmlCDATA) continue;
      final v = node.value;
      if (!v.contains(RegExp(r'[?!,;:]'))) continue;
      final fixed = fullWidthPunctuation(v);
      if (fixed != v) node.value = fixed;
    }
  }

  /// Marks blocks that hold only images, wrapping images that sit directly
  /// in the body. Images inside running text are left inline.
  void _markIllustrations(XmlElement body) {
    for (final img in body.descendantElements.toList()) {
      if (img.name.local != 'img') continue;
      final parent = img.parentElement;
      if (parent == null) continue;
      if (parent == body) {
        img.replace(
          XmlElement(
            XmlName('div'),
            [XmlAttribute(XmlName('class'), 'bili-illus')],
            [img.copy()],
          ),
        );
      } else if ((parent.name.local == 'div' || parent.name.local == 'p') &&
          !_hasClass(parent, 'bili-illus') &&
          _onlyImages(parent)) {
        _addClass(parent, 'bili-illus');
      }
    }
  }

  bool _onlyImages(XmlElement el) => el.children.every(
    (c) =>
        (c is XmlElement && c.name.local == 'img') ||
        (c is XmlText && c.value.trim().isEmpty),
  );

  /// Removes a leading block of repost credits that ends at a drawn
  /// separator. Needs two credit markers so ordinary prose is never taken.
  List<XmlElement>? _takeCredits(XmlElement body) {
    final run = <XmlElement>[];
    XmlElement? separator;
    for (final el in body.childElements) {
      if (_hasClass(el, 'chapter-title')) continue;
      if (el.name.local != 'p' || run.length >= 40) return null;
      if (_separator.hasMatch(el.innerText)) {
        separator = el;
        break;
      }
      run.add(el);
    }
    if (separator == null) return null;
    final markers = run.where((e) => _creditMarker.hasMatch(e.innerText));
    if (markers.length < 2) return null;
    for (final el in run) {
      el.remove();
    }
    separator.remove();
    return run;
  }

  void _replaceSeparators(XmlElement body) {
    for (final el in body.childElements.toList()) {
      if (el.name.local != 'p' || !_separator.hasMatch(el.innerText)) continue;
      if (el.descendantElements.any((e) => e.name.local == 'img')) continue;
      el.replace(_separatorElement());
    }
  }

  XmlElement _separatorElement() => XmlElement(
    XmlName('p'),
    [XmlAttribute(XmlName('class'), 'bili-sep')],
    [XmlText('◇　◇　◇')],
  );

  void _illustrationsFirst(XmlElement body) {
    final pictures = body.childElements
        .where((e) => _hasClass(e, 'bili-illus'))
        .toList();
    if (pictures.isEmpty) return;
    for (final el in pictures) {
      el.remove();
    }
    final children = body.children;
    var at = 0;
    for (var i = 0; i < children.length; i++) {
      final c = children[i];
      if (c is XmlElement && _hasClass(c, 'chapter-title')) at = i + 1;
    }
    children.insertAll(at, pictures);
  }

  void _linkCss(String path, XmlDocument doc) {
    final head = _first(doc.rootElement, 'head');
    if (head == null) return;
    head.children.add(
      XmlElement(XmlName('link'), [
        XmlAttribute(XmlName('rel'), 'stylesheet'),
        XmlAttribute(XmlName('type'), 'text/css'),
        XmlAttribute(XmlName('href'), _rel(cssPath, path)),
      ]),
    );
  }

  // ---- new pages ----

  void _addCreditsPage(List<List<XmlElement>> blocks, String? navPath) {
    final title = simplified ? '转载信息' : '轉載資訊';
    final path = _inOpfDir(_creditsName);
    final inner = StringBuffer(
      '<h2 class="chapter-title">${_escape(title)}</h2>',
    );
    for (var i = 0; i < blocks.length; i++) {
      if (i > 0) inner.write(_separatorElement().toXmlString());
      for (final el in blocks[i]) {
        inner.write(el.toXmlString());
      }
    }
    added[path] = utf8.encode(_page(path, title, '', inner.toString()));
    _addManifestItem('bili-credits', _creditsName, 'application/xhtml+xml');
    spine.children.add(_itemref('bili-credits'));
    if (navPath != null) _addNavEntry(navPath, path, title);
    _addNcxEntry(path, title);
  }

  /// Upstream's cover image is the site's ~400px thumbnail, while the first
  /// pictures of the front matter usually include the scan it was made from.
  /// Moves `cover-image` to that scan when the pixels confirm it.
  void _useFullSizeCover() {
    final read = readEntry;
    if (read == null) return;
    final items = {
      for (final item in manifest.childElements)
        if (item.getAttribute('href') case final href?) _resolve(href): item,
    };
    final cover = items.values
        .where((i) => _props(i).contains('cover-image'))
        .firstOrNull;
    final coverHref = cover?.getAttribute('href');
    if (cover == null || coverHref == null) return;
    final coverBytes = read(_resolve(coverHref));
    if (coverBytes == null) return;
    final coverImage = CoverImage.decode(coverBytes);
    if (coverImage == null) return;

    for (final path in _spinePaths()) {
      final images = xhtmlDocs[path]!.descendantElements
          .where((e) => e.name.local == 'img')
          .map((e) => e.getAttribute('src'))
          .whereType<String>()
          .map(
            (src) => p.posix.normalize(
              p.posix.join(p.posix.dirname(path), decodeHref(src)),
            ),
          )
          .where((image) => items[image] != cover)
          .toList();
      if (images.isEmpty) continue;
      // Only the first page with pictures is front matter worth decoding.
      for (final image in images.take(6)) {
        final item = items[image];
        final bytes = read(image);
        if (item == null || bytes == null) continue;
        if (!coverImage.isSmallerRenderingOf(bytes)) continue;
        _setProps(cover, _props(cover)..remove('cover-image'));
        _setProps(item, _props(item)..add('cover-image'));
        final id = item.getAttribute('id');
        for (final m in metadata.childElements) {
          if (m.name.local == 'meta' && m.getAttribute('name') == 'cover') {
            if (id != null) m.setAttribute('content', id);
          }
        }
        return;
      }
      return;
    }
  }

  /// Whether the first page in reading order shows one image and no text.
  bool _startsWithImagePage() {
    final first = _spinePaths().firstOrNull;
    final body = first == null
        ? null
        : _first(xhtmlDocs[first]!.rootElement, 'body');
    if (body == null) return false;
    final images = body.descendantElements.where(
      (e) => e.name.local == 'img' || e.name.local == 'image',
    );
    return images.length == 1 && body.innerText.trim().isEmpty;
  }

  Set<String> _props(XmlElement item) => {
    for (final v in (item.getAttribute('properties') ?? '').split(' '))
      if (v.isNotEmpty) v,
  };

  void _setProps(XmlElement item, Set<String> props) => props.isEmpty
      ? item.removeAttribute('properties')
      : item.setAttribute('properties', props.join(' '));

  void _addCoverPage() {
    XmlElement? cover;
    for (final item in manifest.childElements) {
      final props = item.getAttribute('properties') ?? '';
      if (props.split(' ').contains('cover-image')) cover = item;
    }
    final href = cover?.getAttribute('href');
    final id = cover?.getAttribute('id');
    if (cover == null || href == null || id == null) return;
    // Engines other than bili_novel_packer may already open with a cover.
    if (_startsWithImagePage()) return;
    final path = _inOpfDir(_coverName);
    final image = _rel(_resolve(href), path);
    added[path] = utf8.encode(
      _page(
        path,
        '封面',
        'bili-cover',
        '<div class="bili-illus"><img src="${_escape(image)}" alt="封面"/></div>',
      ),
    );
    _addManifestItem('bili-cover', _coverName, 'application/xhtml+xml');
    spine.children.insert(0, _itemref('bili-cover'));
    if (!metadata.childElements.any(
      (m) => m.name.local == 'meta' && m.getAttribute('name') == 'cover',
    )) {
      _setMeta('cover', id);
    }
  }

  String _page(String path, String title, String bodyClass, String inner) {
    final cls = bodyClass.isEmpty ? '' : ' class="$bodyClass"';
    return '<?xml version="1.0" encoding="utf-8"?>\n<!DOCTYPE html>\n'
        '<html xmlns="http://www.w3.org/1999/xhtml" lang="$lang" '
        'xml:lang="$lang"><head><link rel="stylesheet" type="text/css" '
        'href="${_rel(cssPath, path)}"/><title>${_escape(title)}</title>'
        '</head><body$cls>$inner</body></html>';
  }

  void _addNavEntry(String navPath, String target, String label) {
    final nav = xhtmlDocs[navPath]!;
    final navs = nav.descendantElements.where((e) => e.name.local == 'nav');
    final toc = navs.where((e) => e.getAttribute('epub:type') == 'toc');
    final list = (toc.isNotEmpty ? toc.first : navs.firstOrNull)?.childElements
        .where((e) => e.name.local == 'ol')
        .firstOrNull;
    if (list == null) return;
    list.children.add(
      XmlElement(XmlName('li'), const [], [
        XmlElement(
          XmlName('a'),
          [XmlAttribute(XmlName('href'), _rel(target, navPath))],
          [XmlText(label)],
        ),
      ]),
    );
  }

  void _addNcxEntry(String target, String label) {
    final ncxPath = xmlDocs.keys.where((k) => k.toLowerCase().endsWith('.ncx'));
    if (ncxPath.isEmpty) return;
    final ncx = xmlDocs[ncxPath.first]!;
    final navMap = _first(ncx.rootElement, 'navMap');
    if (navMap == null) return;
    final orders = ncx.descendantElements
        .where((e) => e.name.local == 'navPoint')
        .map((e) => int.tryParse(e.getAttribute('playOrder') ?? ''))
        .whereType<int>();
    navMap.children.add(
      XmlElement(
        XmlName('navPoint'),
        [
          XmlAttribute(XmlName('id'), 'bili-credits'),
          if (orders.isNotEmpty)
            XmlAttribute(
              XmlName('playOrder'),
              '${orders.reduce((a, b) => a > b ? a : b) + 1}',
            ),
        ],
        [
          XmlElement(XmlName('navLabel'), const [], [
            XmlElement(XmlName('text'), const [], [XmlText(label)]),
          ]),
          XmlElement(XmlName('content'), [
            XmlAttribute(XmlName('src'), _rel(target, ncxPath.first)),
          ]),
        ],
      ),
    );
    changed.add(ncxPath.first);
  }

  // ---- opf ----

  List<String> _spinePaths() {
    final hrefs = <String?, String?>{
      for (final item in manifest.childElements)
        item.getAttribute('id'): item.getAttribute('href'),
    };
    return [
      for (final ref in spine.childElements)
        if (hrefs[ref.getAttribute('idref')] case final href?)
          if (xhtmlDocs.containsKey(_resolve(href))) _resolve(href),
    ];
  }

  String? _navPath() {
    for (final item in manifest.childElements) {
      final props = item.getAttribute('properties') ?? '';
      final href = item.getAttribute('href');
      if (href != null && props.split(' ').contains('nav')) {
        final path = _resolve(href);
        if (xhtmlDocs.containsKey(path)) return path;
      }
    }
    return null;
  }

  void _addManifestItem(String id, String href, String type) {
    manifest.children.add(
      XmlElement(XmlName('item'), [
        XmlAttribute(XmlName('id'), id),
        XmlAttribute(XmlName('href'), href),
        XmlAttribute(XmlName('media-type'), type),
      ]),
    );
  }

  XmlElement _itemref(String id) =>
      XmlElement(XmlName('itemref'), [XmlAttribute(XmlName('idref'), id)]);

  void _setMeta(String name, String content) {
    metadata.children.add(
      XmlElement(XmlName('meta'), [
        XmlAttribute(XmlName('name'), name),
        XmlAttribute(XmlName('content'), content),
      ]),
    );
  }

  String _resolve(String href) => p.posix.normalize(
    p.posix.join(opfDir, decodeHref(href.split('#').first)),
  );

  String _inOpfDir(String name) =>
      opfDir == '.' ? name : p.posix.join(opfDir, name);

  String _rel(String target, String from) =>
      p.posix.relative(target, from: p.posix.dirname(from));
}

XmlElement? _child(XmlElement el, String local) =>
    el.childElements.where((e) => e.name.local == local).firstOrNull;

XmlElement? _first(XmlElement el, String local) =>
    el.descendantElements.where((e) => e.name.local == local).firstOrNull;

bool _hasClass(XmlElement el, String cls) =>
    (el.getAttribute('class') ?? '').split(RegExp(r'\s+')).contains(cls);

void _addClass(XmlElement el, String cls) {
  final current = el.getAttribute('class');
  el.setAttribute(
    'class',
    current == null || current.isEmpty ? cls : '$current $cls',
  );
}

/// Converts half-width `?!,;:` next to Chinese text to full width, so
/// `嗶～!? 」` becomes `嗶～！？」`. Marks between Latin text or digits stay.
String fullWidthPunctuation(String v) => v.replaceAllMapped(_halfPunct, (m) {
  // Wider than isCjkIdeograph: CJK and full-width punctuation, the ellipsis
  // and the em dash count as Chinese text too, since `!?` after `」` or `…`
  // is still Chinese punctuation.
  bool cjk(int i) {
    if (i < 0 || i >= v.length) return false;
    final c = v.codeUnitAt(i);
    return (c >= 0x3400 && c <= 0x9fff) ||
        (c >= 0x3000 && c <= 0x303f) ||
        (c >= 0xff01 && c <= 0xff60) ||
        c == 0x2026 ||
        c == 0x2014;
  }

  if (!cjk(m.start - 1) && !cjk(m.end)) return m[0]!;
  return [for (final c in m[0]!.trimRight().split('')) _fullPunct[c]!].join();
});

String _escape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

const _css = '''
body { line-height: 1.75; text-align: justify; }
p { margin: 0; text-indent: 2em; }
h2.chapter-title {
  margin: 0.5em 0 1.5em; text-indent: 0; text-align: center;
  font-size: 1.25em; font-weight: 800;
}
.bili-illus {
  margin: 0; text-indent: 0; text-align: center;
  page-break-before: always; break-before: page;
  page-break-after: always; break-after: page;
  page-break-inside: avoid; break-inside: avoid;
}
.bili-illus img { max-width: 100%; max-height: 95vh; height: auto; }
p.bili-sep { margin: 1em 0; text-indent: 0; text-align: center; }
body.bili-cover { margin: 0; padding: 0; }
body.bili-cover .bili-illus img { max-height: 100vh; }
''';
