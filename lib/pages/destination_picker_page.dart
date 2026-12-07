import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../services/geocoding_service.dart';

const _kBg = Color(0xFF0E1116);
const _kCard = Color(0xFF181D25);
const _kAccent = Color(0xFFFF6B2C);
const _kSos = Color(0xFFE5323B);

class DestinationPickerPage extends StatefulWidget {
  const DestinationPickerPage({
    super.key,
    required this.initialCenter,
    this.title = 'Choose Destination',
    this.confirmLabel = 'Confirm destination',
  });

  final LatLng initialCenter;
  final String title;
  final String confirmLabel;

  @override
  State<DestinationPickerPage> createState() => _DestinationPickerPageState();
}

class _DestinationPickerPageState extends State<DestinationPickerPage> {
  final _searchCtrl = TextEditingController();
  final _mapCtrl = MapController();
  final _geocoding = GeocodingService();

  List<GeocodingResult> _results = [];
  LatLng? _pin;
  String? _pinLabel;
  bool _searching = false;
  bool _reversing = false;
  String? _error;

  @override
  void dispose() {
    _searchCtrl.dispose();
    _mapCtrl.dispose();
    super.dispose();
  }

  Future<void> _runSearch() async {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) return;

    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _error = null;
    });

    try {
      final res = await _geocoding.search(q);
      if (!mounted) return;
      setState(() {
        _results = res;
        _searching = false;
        if (res.isEmpty) {
          _error = 'No places found for "$q"';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _results = [];
        _error = 'Search failed. Check your internet connection.';
      });
    }
  }

  void _selectResult(GeocodingResult r) {
    setState(() {
      _pin = r.point;
      _pinLabel = r.label;
      _results = [];
      _error = null;
    });
    _mapCtrl.move(r.point, 14);
  }

  Future<void> _onMapTap(TapPosition _, LatLng point) async {
    final fallback =
        'Dropped pin (${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)})';
    setState(() {
      _pin = point;
      _pinLabel = fallback;
      _results = [];
      _reversing = true;
      _error = null;
    });

    final label = await _geocoding.reverse(point);
    if (!mounted) return;
    if (_pin == point) {
      setState(() {
        _pinLabel = (label != null && label.isNotEmpty) ? label : fallback;
        _reversing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kCard,
        title: Text(widget.title),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                TextField(
                  controller: _searchCtrl,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _runSearch(),
                  decoration: InputDecoration(
                    hintText: 'Search address or place...',
                    filled: true,
                    fillColor: _kCard,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                    suffixIcon: _searching
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : IconButton(
                            icon: const Icon(Icons.search),
                            onPressed: _runSearch,
                          ),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _error!,
                      style: const TextStyle(color: _kSos, fontSize: 13),
                    ),
                  ),
                if (_results.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    constraints: const BoxConstraints(maxHeight: 200),
                    decoration: BoxDecoration(
                      color: _kCard,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _results.length,
                      separatorBuilder: (_, __) =>
                          const Divider(height: 1, color: Colors.white12),
                      itemBuilder: (context, i) {
                        final r = _results[i];
                        return ListTile(
                          dense: true,
                          leading: const Icon(Icons.place, color: _kAccent),
                          title: Text(
                            r.label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13),
                          ),
                          onTap: () => _selectResult(r),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: FlutterMap(
              mapController: _mapCtrl,
              options: MapOptions(
                initialCenter: widget.initialCenter,
                initialZoom: 14,
                onTap: _onMapTap,
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.smartkavach',
                ),
                if (_pin != null)
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: _pin!,
                        width: 40,
                        height: 40,
                        child: const Icon(
                          Icons.location_on,
                          color: _kAccent,
                          size: 40,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(14),
            color: _kCard,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _pin == null
                      ? 'Search above or tap anywhere on the map to drop a pin'
                      : (_reversing ? 'Resolving address...' : (_pinLabel ?? '')),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: Colors.white70),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: _pin == null
                      ? null
                      : () => Navigator.of(context).pop(
                            GeocodingResult(
                              point: _pin!,
                              label: _pinLabel ?? 'Selected destination',
                            ),
                          ),
                  child: Text(widget.confirmLabel),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
