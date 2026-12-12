import "dart:async";
import "dart:convert";
import "dart:io";

import "package:geolocator/geolocator.dart";
import "package:shared_preferences/shared_preferences.dart";

/// Weather data by Open-Meteo.com (CC BY 4.0). The sentence is fixed text,
/// no model is involved.
class WeatherService {
  WeatherService._();
  static final WeatherService instance = WeatherService._();

  /// Asks for permission only once, then reuses the last saved place.
  Future<List<double>?> _place() async {
    final SharedPreferences sp = await SharedPreferences.getInstance();
    try {
      LocationPermission p = await Geolocator.checkPermission();
      final bool asked = sp.getBool("weather.asked") ?? false;
      if (p == LocationPermission.denied && asked == false) {
        await sp.setBool("weather.asked", true);
        p = await Geolocator.requestPermission();
      }
      if (p == LocationPermission.whileInUse || p == LocationPermission.always) {
        Position? pos;
        try {
          pos = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.low,
              timeLimit: Duration(seconds: 6),
            ),
          );
        } catch (_) {
          pos = await Geolocator.getLastKnownPosition();
        }
        if (pos == null) {
          // keep the saved place
        } else {
          await sp.setDouble("weather.lat", double.parse(pos.latitude.toStringAsFixed(2)));
          await sp.setDouble("weather.lon", double.parse(pos.longitude.toStringAsFixed(2)));
        }
      }
    } catch (_) {}
    final double? lat = sp.getDouble("weather.lat");
    final double? lon = sp.getDouble("weather.lon");
    if (lat == null || lon == null) return null;
    return <double>[lat, lon];
  }

  static String _sky(int c) {
    if (c == 0) return "ساماڵە";
    if (c <= 2) return "کەمێک هەورە";
    if (c == 3) return "هەورە";
    if (c <= 48) return "تەمومژە";
    if (c <= 67) return "بارانە";
    if (c <= 77) return "بەفرە";
    if (c <= 82) return "ڕێژنە بارانە";
    if (c <= 86) return "بەفرە";
    return "هەورەتریشقەیە";
  }

  /// Returns null on any failure.
  Future<String?> briefing() async {
    final HttpClient client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final List<double>? at = await _place();
      if (at == null) return null;
      final Uri url = Uri.https("api.open-meteo.com", "/v1/forecast", <String, String>{
        "latitude": "${at[0]}",
        "longitude": "${at[1]}",
        "current": "temperature_2m,weather_code",
        "daily": "temperature_2m_max,temperature_2m_min,precipitation_probability_max",
        "timezone": "auto",
        "forecast_days": "1",
      });
      final HttpClientRequest req = await client.getUrl(url);
      final HttpClientResponse res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final String body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
        final dynamic j = jsonDecode(body);
        final num now = j["current"]["temperature_2m"] as num;
        final num code = j["current"]["weather_code"] as num;
        final num hi = j["daily"]["temperature_2m_max"][0] as num;
        final num lo = j["daily"]["temperature_2m_min"][0] as num;
        final num? rain = j["daily"]["precipitation_probability_max"][0] as num?;
        var out = "ئێستا پلەی گەرما ${now.round()} پلەیە و ئاسمان ${_sky(code.toInt())}. "
            "ئەمڕۆ بەرزترین پلە ${hi.round()} و نزمترین ${lo.round()} دەبێت.";
        if (rain == null) return out;
        return "$out ئەگەری بارین لە سەدا ${rain.round()}ە.";
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
