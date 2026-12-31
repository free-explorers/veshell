/// Where the Browser searches what is not an address (`browser.searchEngine`,
/// the enum's names being the stored values).
enum BrowserSearchEngine {
  duckduckgo('DuckDuckGo', 'https://duckduckgo.com/?q='),
  google('Google', 'https://www.google.com/search?q='),
  bing('Bing', 'https://www.bing.com/search?q='),
  brave('Brave Search', 'https://search.brave.com/search?q='),
  startpage('Startpage', 'https://www.startpage.com/do/search?q='),
  ecosia('Ecosia', 'https://www.ecosia.org/search?q='),
  qwant('Qwant', 'https://www.qwant.com/?q=');

  const BrowserSearchEngine(this.label, this.searchUrl);

  /// The engine's own name, the same in every language.
  final String label;

  /// The address a search's words are appended to, encoded.
  final String searchUrl;

  /// The engine stored as [name], DuckDuckGo for anything else.
  static BrowserSearchEngine byName(Object? name) =>
      values.asNameMap()[name] ?? duckduckgo;
}

/// What the address entry loads for [text]: the address it is
/// ([browserAddressFor]), or a search with [engine] for anything else.
String browserUrlFor(
  String text, {
  BrowserSearchEngine engine = BrowserSearchEngine.duckduckgo,
}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  return browserAddressFor(trimmed) ?? browserSearchUrl(trimmed, engine);
}

/// The results of [engine] for [query].
String browserSearchUrl(String query, BrowserSearchEngine engine) =>
    '${engine.searchUrl}${Uri.encodeQueryComponent(query.trim())}';

/// The address [text] is: [text] itself when it has a scheme, `https://`
/// before what looks like a host (a dot or a port, no space), `http://`
/// before `localhost`; null when it is not one.
String? browserAddressFor(String text) {
  final trimmed = text.trim();
  if (_scheme.hasMatch(trimmed)) {
    return trimmed;
  }
  if (!trimmed.contains(' ')) {
    final host = trimmed.split(RegExp('[/?#]')).first;
    if (host == 'localhost' || host.startsWith('localhost:')) {
      return 'http://$trimmed';
    }
    if (_host.hasMatch(host)) {
      return 'https://$trimmed';
    }
  }
  return null;
}

/// The web page [url] is, written one way (`https://example.org` is
/// `https://example.org/`), without the user name and password an address may
/// carry; null when it is not a page of the web (`http`, `https`).
String? browserPageKey(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty) {
    return null;
  }
  return uri
      .replace(userInfo: '', path: uri.path.isEmpty ? '/' : uri.path)
      .toString();
}

/// [url] as a tab shows it while its page has no title: without the
/// `https://` or `http://` before it, nor a lone `/` after the host.
String browserDisplayUrl(String url) {
  var shown = url;
  for (final scheme in const ['https://', 'http://']) {
    if (shown.startsWith(scheme)) {
      shown = shown.substring(scheme.length);
      break;
    }
  }
  if (shown.endsWith('/') && shown.indexOf('/') == shown.length - 1) {
    shown = shown.substring(0, shown.length - 1);
  }
  return shown;
}

/// A scheme with its `:`, as in `https:`, `about:` or `file:`. A host with a
/// port (`example.com:8080`) is not one: a scheme has no dot.
final _scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+\-]*:(?!\d)');

/// A host name with a dot (`example.com`), or with a port
/// (`printer:631`), or an IPv4 address.
final _host = RegExp(r'^[^\s:]+(\.[^\s.:]+)+(:\d+)?$|^[^\s:]+:\d+$');

/// The search [url] shows, when it is a search engine's results page: the
/// engine and the words searched. Null for any other page (an engine's home
/// page included).
({BrowserSearchEngine engine, String query})? browserSearchOf(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) {
    return null;
  }
  for (final engine in BrowserSearchEngine.values) {
    final search = Uri.parse(engine.searchUrl);
    if (uri.host != search.host || uri.path != search.path) {
      continue;
    }
    final query = uri.queryParameters['q']?.trim() ?? '';
    return query.isEmpty ? null : (engine: engine, query: query);
  }
  return null;
}
