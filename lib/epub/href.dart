/// Percent-decodes a relative [href] from an EPUB.
///
/// Books in the wild carry hrefs with a stray `%` or invalid escapes, which
/// make [Uri.decodeFull] throw. The raw text is the best guess then: it still
/// matches an entry stored under that literal name.
String decodeHref(String href) {
  try {
    return Uri.decodeFull(href);
  } on FormatException {
    return href;
  } on ArgumentError {
    return href;
  }
}
