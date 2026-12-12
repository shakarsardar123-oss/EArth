import "dart:async";
import "dart:convert";
import "dart:io";

class NewsItem {
  const NewsItem(this.source, this.title, this.published);
  final String source;
  final String title;
  final DateTime? published;
}

/// Top headlines read straight from the official RSS feeds of BBC (world) and
/// Al Jazeera English. Nothing here is written by a model.
class NewsService {
  NewsService._();
  static final NewsService instance = NewsService._();

  static const List<List<String>> _feeds = <List<String>>[
    <String>["BBC", "https://feeds.bbci.co.uk/news/world/rss.xml"],
    <String>["Al Jazeera", "https://www.aljazeera.com/xml/rss/all.xml"],
  ];

  Future<String?> _get(String url) async {
    final HttpClient client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final HttpClientRequest req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, "TEXO/1.0");
      final HttpClientResponse res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      return await res.transform(const Utf8Decoder(allowMalformed: true)).join().timeout(const Duration(seconds: 8));
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String _clean(String s) {
    var t = s.trim();
    final RegExpMatch? cd = RegExp(r"<!\[CDATA\[([\s\S]*?)\]\]>").firstMatch(t);
    if (cd != null) t = cd.group(1)!;
    return t
        .replaceAll("&amp;", "&")
        .replaceAll("&quot;", "\"")
        .replaceAll("&#39;", "\u0027")
        .replaceAll("&apos;", "\u0027")
        .replaceAll("&lt;", "<")
        .replaceAll("&gt;", ">")
        .replaceAll(RegExp(r"<[^>]*>"), "")
        .trim();
  }

  static DateTime? _parseDate(String s) {
    try {
      return HttpDate.parse(s.replaceAll("+0000", "GMT"));
    } catch (_) {
      return null;
    }
  }

  List<NewsItem> _parse(String source, String xml, int max) {
    final List<NewsItem> out = <NewsItem>[];
    for (final RegExpMatch m in RegExp(r"<item>([\s\S]*?)</item>").allMatches(xml)) {
      final String block = m.group(1)!;
      final String title = _clean(RegExp(r"<title>([\s\S]*?)</title>").firstMatch(block)?.group(1) ?? "");
      if (title.isEmpty) continue;
      final String link = _clean(RegExp(r"<link>([\s\S]*?)</link>").firstMatch(block)?.group(1) ?? "");
      if (link.contains("/video/")) continue;
      final String when = _clean(RegExp(r"<pubDate>([\s\S]*?)</pubDate>").firstMatch(block)?.group(1) ?? "");
      out.add(NewsItem(source, title, _parseDate(when)));
      if (out.length >= max) break;
    }
    return out;
  }

  Future<List<NewsItem>> fetchTop({int perSource = 3}) async {
    final List<List<NewsItem>> lists = await Future.wait(
      _feeds.map((List<String> f) async {
        final String? xml = await _get(f[1]);
        if (xml == null) return <NewsItem>[];
        return _parse(f[0], xml, perSource);
      }),
    );
    final DateTime cutoff = DateTime.now().toUtc().subtract(const Duration(hours: 48));
    final List<NewsItem> all = <NewsItem>[];
    for (final List<NewsItem> l in lists) {
      for (final NewsItem n in l) {
        final DateTime? p = n.published;
        if (p != null && p.isBefore(cutoff)) continue;
        all.add(n);
      }
    }
    return all;
  }

  /// Most searched topics in Iraq (Google Trends RSS), not social videos.
  Future<List<String>> trends() async {
    final String? xml = await _get("https://trends.google.com/trending/rss?geo=IQ");
    if (xml == null) return <String>[];
    return _parse("Google Trends", xml, 5).map((NewsItem n) => n.title).toList();
  }

  static String ageOf(NewsItem n) {
    final DateTime? p = n.published;
    if (p == null) return "";
    final int m = DateTime.now().toUtc().difference(p.toUtc()).inMinutes;
    if (m < 60) return "$m minutes ago";
    if (m < 2880) return "${m ~/ 60} hours ago";
    return "${m ~/ 1440} days ago";
  }
}
