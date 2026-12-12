import "dart:convert";
import "dart:io";

import "package:audioplayers/audioplayers.dart";

class MediaPlayerService {
  MediaPlayerService._();
  static final MediaPlayerService instance = MediaPlayerService._();

  final AudioPlayer _player = AudioPlayer(playerId: "texo_media");
  bool _ready = false;
  String nowPlaying = "";

  static const List<String> _radioHosts = <String>["de1.api.radio-browser.info", "nl1.api.radio-browser.info", "at1.api.radio-browser.info"];

  Future<void> _init() async {
    if (_ready) return;
    _ready = true;
    try {
      await _player.setAudioContext(AudioContext(android: AudioContextAndroid(stayAwake: true)));
    } catch (_) {}
  }

  Future<bool> playUrl(String url, String title) async {
    try {
      await _init();
      await _player.stop();
      await _player.play(UrlSource(url));
      nowPlaying = title;
      return true;
    } catch (_) {
      nowPlaying = "";
      return false;
    }
  }

  Future<bool> playFile(String path, String title) async {
    try {
      await _init();
      await _player.stop();
      await _player.play(DeviceFileSource(path));
      nowPlaying = title;
      return true;
    } catch (_) {
      nowPlaying = "";
      return false;
    }
  }

  Future<void> stop() async {
    nowPlaying = "";
    try {
      await _player.stop();
    } catch (_) {}
  }

  Future<List<Map<String, String>>> searchRadio(String query) async {
    final String q = query.replaceAll("/", " ").trim();
    if (q.isEmpty) return <Map<String, String>>[];
    for (final String host in _radioHosts) {
      final HttpClient client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
      try {
        final Uri uri = Uri.https(host, "/json/stations/byname/$q", <String, String>{"limit": "8", "hidebroken": "true", "order": "clickcount", "reverse": "true"});
        final HttpClientRequest req = await client.getUrl(uri);
        req.headers.set(HttpHeaders.userAgentHeader, "TEXO/1.0");
        final HttpClientResponse res = await req.close().timeout(const Duration(seconds: 8));
        if (res.statusCode != 200) continue;
        final String body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
        final dynamic data = jsonDecode(body);
        if (data is! List) continue;
        final List<Map<String, String>> out = <Map<String, String>>[];
        for (final dynamic s in data) {
          if (s is! Map) continue;
          final String u = "${s["url_resolved"] ?? ""}".trim();
          if (u.isEmpty) continue;
          out.add(<String, String>{"name": "${s["name"] ?? ""}".trim(), "url": u});
        }
        if (out.isNotEmpty) return out;
      } catch (_) {
      } finally {
        client.close(force: true);
      }
    }
    return <Map<String, String>>[];
  }

  Future<String?> playRadio(String query) async {
    final List<Map<String, String>> found = await searchRadio(query);
    for (final Map<String, String> s in found.take(3)) {
      if (await playUrl(s["url"]!, s["name"] ?? query)) return s["name"];
    }
    return null;
  }

  Future<String?> _getText(Uri uri) async {
    final HttpClient client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final HttpClientRequest req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, "TEXO/1.0");
      final HttpClientResponse res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      return await res.transform(const Utf8Decoder(allowMalformed: true)).join().timeout(const Duration(seconds: 10));
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<String?> playPodcast(String query) async {
    final String q = query.trim();
    if (q.isEmpty) return null;
    final String? body = await _getText(Uri.https("itunes.apple.com", "/search", <String, String>{"term": q, "media": "podcast", "entity": "podcast", "limit": "3"}));
    if (body == null) return null;
    try {
      final dynamic data = jsonDecode(body);
      final List<dynamic> results = (data is Map && data["results"] is List) ? (data["results"] as List<dynamic>) : <dynamic>[];
      for (final dynamic r in results) {
        if (r is! Map) continue;
        final String feed = "${r["feedUrl"] ?? ""}".trim();
        if (feed.isEmpty) continue;
        final String name = "${r["collectionName"] ?? q}".trim();
        final String? xml = await _getText(Uri.parse(feed));
        if (xml == null) continue;
        final RegExpMatch? m = RegExp(r"<enclosure[^>]*url=[\x22\x27]([^\x22\x27]+)").firstMatch(xml);
        if (m == null) continue;
        final String ep = m.group(1)!.replaceAll("&amp;", "&");
        if (await playUrl(ep, name)) return name;
      }
    } catch (_) {}
    return null;
  }
}
