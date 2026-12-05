import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class GeocodingResult {
  const GeocodingResult({required this.point, required this.label});

  final LatLng point;
  final String label;
}

class GeocodingService {
  static const _userAgent = 'SmartKavach/1.0';
  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _throttle() async {
    final elapsed = DateTime.now().difference(_lastRequest);
    if (elapsed.inMilliseconds < 1000) {
      await Future.delayed(
        Duration(milliseconds: 1000 - elapsed.inMilliseconds),
      );
    }
    _lastRequest = DateTime.now();
  }

  Future<List<GeocodingResult>> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];

    await _throttle();
    final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
      'q': trimmed,
      'format': 'jsonv2',
      'limit': '5',
    });

    final res = await http
        .get(uri, headers: {'User-Agent': _userAgent})
        .timeout(const Duration(seconds: 10));

    if (res.statusCode != 200) {
      throw Exception('Search failed (${res.statusCode})');
    }

    final list = jsonDecode(res.body) as List<dynamic>;
    return list.map((item) {
      final m = item as Map<String, dynamic>;
      final lat = double.parse(m['lat'].toString());
      final lon = double.parse(m['lon'].toString());
      final name = (m['display_name'] as String?) ??
          '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
      return GeocodingResult(point: LatLng(lat, lon), label: name);
    }).toList();
  }

  Future<String?> reverse(LatLng point) async {
    try {
      await _throttle();
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'lat': point.latitude.toString(),
        'lon': point.longitude.toString(),
        'format': 'jsonv2',
      });

      final res = await http
          .get(uri, headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 10));

      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      return data['display_name'] as String?;
    } catch (_) {
      return null;
    }
  }
}
