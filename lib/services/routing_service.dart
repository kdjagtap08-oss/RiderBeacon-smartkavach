import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class RouteResult {
  const RouteResult({
    required this.points,
    required this.distanceMeters,
    required this.durationSeconds,
  });

  final List<LatLng> points;
  final double distanceMeters;
  final double durationSeconds;

  String get formattedSummary {
    final km = (distanceMeters / 1000).round();
    final mins = (durationSeconds / 60).round();
    return '$km km - $mins min';
  }
}

class RoutingService {
  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _queue = Future.value();

  /// Fetches a driving route from OSRM, queued so at most 1 request/sec runs.
  Future<RouteResult?> fetchRoute(LatLng source, LatLng destination) {
    final next = _queue.then((_) => _fetchInternal(source, destination));
    _queue = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<RouteResult?> _fetchInternal(LatLng source, LatLng destination) async {
    try {
      final elapsed = DateTime.now().difference(_lastRequest);
      if (elapsed.inMilliseconds < 1000) {
        await Future.delayed(
          Duration(milliseconds: 1000 - elapsed.inMilliseconds),
        );
      }
      _lastRequest = DateTime.now();

      final coords =
          '${source.longitude},${source.latitude};${destination.longitude},${destination.latitude}';
      final uri = Uri.https(
        'router.project-osrm.org',
        '/route/v1/driving/$coords',
        {'overview': 'full', 'geometries': 'geojson'},
      );

      final res = await http.get(uri).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final routes = data['routes'] as List<dynamic>?;
      if (routes == null || routes.isEmpty) return null;

      final route = routes.first as Map<String, dynamic>;
      final geometry = route['geometry'] as Map<String, dynamic>?;
      final rawCoords = geometry?['coordinates'] as List<dynamic>?;
      if (rawCoords == null || rawCoords.isEmpty) return null;

      final points = rawCoords.map((c) {
        final pair = c as List<dynamic>;
        final lng = (pair[0] as num).toDouble();
        final lat = (pair[1] as num).toDouble();
        return LatLng(lat, lng);
      }).toList();

      final distance = (route['distance'] as num?)?.toDouble() ?? 0.0;
      final duration = (route['duration'] as num?)?.toDouble() ?? 0.0;

      return RouteResult(
        points: points,
        distanceMeters: distance,
        durationSeconds: duration,
      );
    } catch (_) {
      return null;
    }
  }
}
