import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../auth_service.dart';
import '../models/ride.dart';
import '../services/geocoding_service.dart';
import '../services/ride_service.dart';
import '../services/routing_service.dart';
import '../sos_service.dart';
import 'destination_picker_page.dart';

const _kCard = Color(0xFF181D25);
const _kAccent = Color(0xFFFF6B2C);
const _kGood = Color(0xFF3DDC97);
const _kSos = Color(0xFFE5323B);

const _kRouteColors = [
  Color(0xFFFF6B2C),
  Color(0xFF3DDC97),
  Color(0xFF4EA8DE),
  Color(0xFFF7B801),
  Color(0xFFC77DFF),
];

enum _LobbyMode { landing, create, join, search, myRide }

class GroupRidePage extends StatefulWidget {
  const GroupRidePage({
    super.key,
    required this.rideService,
    required this.currentPos,
    this.authService,
  });

  final RideService rideService;
  final LatLng? currentPos;
  final AuthService? authService;

  @override
  State<GroupRidePage> createState() => _GroupRidePageState();
}

class _GroupRidePageState extends State<GroupRidePage> {
  _LobbyMode _mode = _LobbyMode.landing;
  bool _viewingActiveRide = true;
  final MapController _groupMapController = MapController();
  final GlobalKey _groupMapKey = GlobalKey();
  bool _addDemoBotsOnCreate = false;

  // Join state
  final _codeCtrl = TextEditingController();
  final _nameCtrl = TextEditingController(text: 'Rider');
  bool _joinUseCurrentLoc = true;
  GeocodingResult? _joinSource;

  // Search state
  List<({String code, String name, int memberCount})> _availableRides = [];
  bool _loadingRides = false;
  String? _searchError;

  // Create controllers
  final _createNameCtrl = TextEditingController(text: 'Rider');
  final _rideNameCtrl = TextEditingController(text: 'Weekend Ride');
  GeocodingResult? _chosenDest;

  // OSRM route cache keyed by "srcLat,srcLng->dstLat,dstLng" (5 decimals)
  final _routingService = RoutingService();
  final Map<String, RouteResult?> _routeCache = {};
  final Set<String> _fetchingKeys = {};

  @override
  void initState() {
    super.initState();
    _syncDefaultNames();
  }

  @override
  void didUpdateWidget(covariant GroupRidePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.authService != widget.authService) {
      _syncDefaultNames();
    }
  }

  void _syncDefaultNames() {
    final name = widget.authService?.currentUser?.displayName;
    if (name != null && name.trim().isNotEmpty) {
      if (_nameCtrl.text == 'Rider') _nameCtrl.text = name.trim();
      if (_createNameCtrl.text == 'Rider') _createNameCtrl.text = name.trim();
    }
  }

  @override
  void dispose() {
    _codeCtrl.dispose();
    _nameCtrl.dispose();
    _createNameCtrl.dispose();
    _rideNameCtrl.dispose();
    super.dispose();
  }

  String _routeKey(RideMember m) =>
      '${m.sourceLat.toStringAsFixed(5)},${m.sourceLng.toStringAsFixed(5)}->'
      '${m.destLat.toStringAsFixed(5)},${m.destLng.toStringAsFixed(5)}';

  void _ensureRoutesFetched(List<RideMember> members) {
    for (final m in members) {
      final key = _routeKey(m);
      if (_routeCache.containsKey(key) || _fetchingKeys.contains(key)) continue;
      _fetchingKeys.add(key);
      _routingService.fetchRoute(m.source, m.destination).then((res) {
        if (!mounted) return;
        setState(() {
          _fetchingKeys.remove(key);
          _routeCache[key] = res;
        });
      });
    }
  }

  Future<void> _loadAvailableRides() async {
    setState(() {
      _loadingRides = true;
      _searchError = null;
    });
    try {
      final list = await widget.rideService.fetchAvailableRides();
      if (!mounted) return;
      setState(() {
        _availableRides = list;
        _loadingRides = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingRides = false;
        _searchError = 'Failed to load rides: $e';
      });
    }
  }

  Future<GeocodingResult?> _pickLocation({
    String title = 'Choose Destination',
    String confirmLabel = 'Confirm destination',
  }) async {
    final center = widget.currentPos ?? const LatLng(20.5937, 78.9629);
    return Navigator.of(context).push<GeocodingResult>(
      MaterialPageRoute(
        builder: (_) => DestinationPickerPage(
          initialCenter: center,
          title: title,
          confirmLabel: confirmLabel,
        ),
      ),
    );
  }

  void _scrollToGroupMap() {
    final mapCtx = _groupMapKey.currentContext;
    if (mapCtx != null) {
      Scrollable.ensureVisible(
        mapCtx,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOut,
        alignment: 0.08,
      );
    }
  }

  void _focusGroupMember(RideMember m) {
    _scrollToGroupMap();
    try {
      _groupMapController.move(m.position, 16);
    } catch (_) {}
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Focused on ${m.name}'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _fitGroupRide(List<RideMember> members) {
    final points = <LatLng>[
      if (widget.currentPos != null) widget.currentPos!,
      for (final m in members) ...[m.position, m.destination],
    ];
    if (points.isEmpty) return;
    _scrollToGroupMap();
    try {
      if (points.length == 1) {
        _groupMapController.move(points.first, 15);
      } else {
        final bounds = LatLngBounds.fromPoints(points);
        _groupMapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.all(36),
            maxZoom: 16,
          ),
        );
      }
    } catch (_) {}
  }

  bool _isStale(RideMember m) =>
      DateTime.now().millisecondsSinceEpoch - m.updatedAt > 60000;

  String _lastSeenText(RideMember m) {
    final mins =
        ((DateTime.now().millisecondsSinceEpoch - m.updatedAt) / 60000)
            .floor()
            .clamp(1, 999);
    return 'Last seen $mins min ago';
  }

  Color _statusColor(RiderStatus s) {
    switch (s) {
      case RiderStatus.riding:
        return _kGood;
      case RiderStatus.onBreak:
        return const Color(0xFFF7B801);
      case RiderStatus.mechanical:
        return _kAccent;
      case RiderStatus.emergency:
        return _kSos;
    }
  }

  IconData _statusIcon(RiderStatus s) {
    switch (s) {
      case RiderStatus.riding:
        return Icons.two_wheeler;
      case RiderStatus.onBreak:
        return Icons.coffee;
      case RiderStatus.mechanical:
        return Icons.build;
      case RiderStatus.emergency:
        return Icons.warning_amber_rounded;
    }
  }

  Future<void> _pickDestination() async {
    final center = widget.currentPos ?? const LatLng(20.5937, 78.9629);
    final result = await Navigator.of(context).push<GeocodingResult>(
      MaterialPageRoute(
        builder: (_) => DestinationPickerPage(initialCenter: center),
      ),
    );
    if (result != null && mounted) {
      setState(() => _chosenDest = result);
    }
  }

  List<Polyline> _buildMergedPolylines(
    List<RideMember> members,
    String leaderId,
  ) {
    final polylines = <Polyline>[];
    RideMember? leader;
    for (final m in members) {
      if (m.id == leaderId) {
        leader = m;
        break;
      }
    }

    final leaderPoints =
        leader != null ? _routeCache[_routeKey(leader)]?.points : null;
    final leaderSet = <String>{};
    if (leaderPoints != null) {
      for (final p in leaderPoints) {
        leaderSet.add(
          '${p.latitude.toStringAsFixed(4)},${p.longitude.toStringAsFixed(4)}',
        );
      }
    }

    var colorIdx = 1;
    for (final m in members) {
      if (m.id == leaderId) continue;
      final pts = _routeCache[_routeKey(m)]?.points;
      if (pts == null || pts.length < 2) continue;

      final color = _kRouteColors[colorIdx % _kRouteColors.length];
      colorIdx++;

      if (leaderSet.isEmpty) {
        polylines.add(Polyline(
          points: pts,
          strokeWidth: 5.0,
          borderStrokeWidth: 2.0,
          borderColor: Colors.black54,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
          color: color,
        ));
        continue;
      }

      var segment = <LatLng>[];
      for (final p in pts) {
        final key =
            '${p.latitude.toStringAsFixed(4)},${p.longitude.toStringAsFixed(4)}';
        if (leaderSet.contains(key)) {
          if (segment.isNotEmpty) {
            segment.add(p);
            if (segment.length >= 2) {
              polylines.add(
                Polyline(
                  points: segment,
                  strokeWidth: 5.0,
                  borderStrokeWidth: 2.0,
                  borderColor: Colors.black54,
                  strokeCap: StrokeCap.round,
                  strokeJoin: StrokeJoin.round,
                  color: color,
                ),
              );
            }
            segment = [];
          }
        } else {
          segment.add(p);
        }
      }
      if (segment.length >= 2) {
        polylines.add(
          Polyline(
            points: segment,
            strokeWidth: 5.0,
            borderStrokeWidth: 2.0,
            borderColor: Colors.black54,
            strokeCap: StrokeCap.round,
            strokeJoin: StrokeJoin.round,
            color: color,
          ),
        );
      }
    }

    if (leaderPoints != null && leaderPoints.length >= 2) {
      polylines.add(
        Polyline(
          points: leaderPoints,
          strokeWidth: 5.5,
          borderStrokeWidth: 2.0,
          borderColor: Colors.black54,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
          color: _kRouteColors[0],
        ),
      );
    }

    return polylines;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.rideService,
      builder: (context, _) {
        final ride = widget.rideService.activeRide;
        if (ride != null && _viewingActiveRide) {
          return _buildActiveRide(context, ride);
        }
        switch (_mode) {
          case _LobbyMode.landing:
            return _buildLanding(context);
          case _LobbyMode.create:
            return _buildCreateRide(context);
          case _LobbyMode.join:
            return _buildJoinRide(context);
          case _LobbyMode.search:
            return _buildSearchRide(context);
          case _LobbyMode.myRide:
            return _buildMyRide(context);
        }
      },
    );
  }

  Widget _buildLanding(BuildContext context) {
    final rs = widget.rideService;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Group Ride',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 12),
        if (rs.error != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _kSos.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(rs.error!, style: const TextStyle(color: _kSos)),
          ),
        InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => setState(() => _mode = _LobbyMode.create),
          child: _card(
            child: const Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: Color(0x33FF6B2C),
                  child: Icon(Icons.flag, color: _kAccent, size: 28),
                ),
                SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Create a Ride',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Start a group ride as leader and share a 6-character code',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: Colors.white54),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => setState(() => _mode = _LobbyMode.join),
          child: _card(
            child: const Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: Color(0x333DDC97),
                  child: Icon(Icons.group_add, color: _kGood, size: 28),
                ),
                SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Join a Ride',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Enter a 6-character ride code to join an active group',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: Colors.white54),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            setState(() => _mode = _LobbyMode.search);
            _loadAvailableRides();
          },
          child: _card(
            child: const Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: Color(0x334EA8DE),
                  child: Icon(Icons.search, color: Color(0xFF4EA8DE), size: 28),
                ),
                SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Search Ride',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Browse available rides and their codes',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: Colors.white54),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => setState(() => _mode = _LobbyMode.myRide),
          child: _card(
            child: const Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: Color(0x33C77DFF),
                  child: Icon(Icons.two_wheeler,
                      color: Color(0xFFC77DFF), size: 28),
                ),
                SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'My Ride',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'View the ride you have joined or created',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: Colors.white54),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            setState(() => _viewingActiveRide = true);
            final user = widget.authService?.currentUser;
            rs.startDemoRide(
              riderName: user?.displayName ?? _createNameCtrl.text,
              phone: user?.phoneNumber,
              currentPos: widget.currentPos,
            );
          },
          child: _card(
            child: const Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: Color(0x33F7B801),
                  child: Icon(Icons.science_outlined,
                      color: Color(0xFFF7B801), size: 28),
                ),
                SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Start Demo Convoy (1 Phone)',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Showcase Focus, Directions, Call & Ridemate SOS offline',
                        style: TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: Colors.white54),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMyRide(BuildContext context) {
    final rs = widget.rideService;
    final ride = rs.activeRide;
    final isLeader =
        ride != null && rs.currentMemberId == ride.leaderId;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => setState(() => _mode = _LobbyMode.landing),
            ),
            const Expanded(
              child: Text(
                'My Ride',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (ride == null)
          _card(
            child: const Text(
              "You haven't joined or created any ride yet.",
              style: TextStyle(color: Colors.white54),
            ),
          )
        else
          _card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ride.name,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Code: ${ride.code}  •  ${isLeader ? "Leader" : "Member"}  •  ${ride.members.length} rider(s)',
                  style: const TextStyle(
                    color: _kAccent,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () =>
                        setState(() => _viewingActiveRide = true),
                    icon: const Icon(Icons.map),
                    label: const Text('Open Ride'),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildSearchRide(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => setState(() => _mode = _LobbyMode.landing),
            ),
            const Expanded(
              child: Text(
                'Search Ride',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: _loadingRides ? null : _loadAvailableRides,
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_searchError != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _kSos.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(_searchError!, style: const TextStyle(color: _kSos)),
          ),
        if (_loadingRides)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: CircularProgressIndicator(),
            ),
          )
        else if (_availableRides.isEmpty)
          _card(
            child: const Text(
              'No active rides found right now.',
              style: TextStyle(color: Colors.white54),
            ),
          )
        else
          for (final r in _availableRides)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _card(
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.name,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Code: ${r.code}  •  ${r.memberCount} rider(s)',
                            style: const TextStyle(
                              color: _kAccent,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilledButton(
                      onPressed: () {
                        _codeCtrl.text = r.code;
                        setState(() => _mode = _LobbyMode.join);
                      },
                      child: const Text('Join'),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildCreateRide(BuildContext context) {
    final rs = widget.rideService;
    final hasGps = widget.currentPos != null;
    final canCreate = !rs.loading &&
        hasGps &&
        _createNameCtrl.text.trim().isNotEmpty &&
        _rideNameCtrl.text.trim().isNotEmpty &&
        _chosenDest != null;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => setState(() => _mode = _LobbyMode.landing),
            ),
            const Expanded(
              child: Text(
                'Create a Ride',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (rs.error != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _kSos.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(rs.error!, style: const TextStyle(color: _kSos)),
          ),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _createNameCtrl,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Your Name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _rideNameCtrl,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Ride Name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(
                    Icons.my_location,
                    size: 16,
                    color: hasGps ? _kGood : Colors.white38,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hasGps
                          ? 'Starting from: your current location'
                          : 'Waiting for GPS...',
                      style: TextStyle(
                        color: hasGps ? Colors.white70 : Colors.white54,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_chosenDest == null)
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _pickDestination,
                    icon: const Icon(Icons.map),
                    label: const Text('Choose destination'),
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.place, color: _kAccent, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _chosenDest!.label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      TextButton(
                        onPressed: _pickDestination,
                        child: const Text('Change'),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              CheckboxListTile(
                value: _addDemoBotsOnCreate,
                onChanged: (v) =>
                    setState(() => _addDemoBotsOnCreate = v ?? false),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text(
                  'Add test / simulated ridemates',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Adds 2 simulated riders locally so you can test focus, call & SOS solo',
                  style: TextStyle(fontSize: 11, color: Colors.white54),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: canCreate
                      ? () async {
                          final pos = widget.currentPos!;
                          setState(() => _viewingActiveRide = true);
                          final ok = await rs.createRide(
                            rideName: _rideNameCtrl.text,
                            leaderName: _createNameCtrl.text,
                            currentPos: pos,
                            source: pos,
                            destination: _chosenDest!.point,
                            destName: _chosenDest!.label,
                            phone: widget.authService?.currentUser?.phoneNumber,
                          );
                          if (ok && _addDemoBotsOnCreate && mounted) {
                            rs.addDemoRidemates(nearPos: pos);
                          }
                        }
                      : null,
                  icon: const Icon(Icons.flag),
                  label: Text(rs.loading ? 'Creating...' : 'Create Ride'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildJoinRide(BuildContext context) {
    final rs = widget.rideService;
    final needsGps = _joinUseCurrentLoc;
    final hasGps = widget.currentPos != null;
    final LatLng? selectedSource =
        _joinUseCurrentLoc ? widget.currentPos : _joinSource?.point;
    final canJoin = !rs.loading &&
        (!needsGps || hasGps) &&
        _nameCtrl.text.trim().isNotEmpty &&
        _codeCtrl.text.trim().length == 6 &&
        selectedSource != null;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => setState(() => _mode = _LobbyMode.landing),
            ),
            const Expanded(
              child: Text(
                'Join a Ride',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (rs.error != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _kSos.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(rs.error!, style: const TextStyle(color: _kSos)),
          ),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _nameCtrl,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Your Name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _codeCtrl,
                onChanged: (_) => setState(() {}),
                textCapitalization: TextCapitalization.characters,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: '6-Character Ride Code',
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Your Starting Location',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    selected: _joinUseCurrentLoc,
                    label: const Text('Use current location'),
                    avatar: const Icon(Icons.my_location, size: 16),
                    onSelected: (_) =>
                        setState(() => _joinUseCurrentLoc = true),
                  ),
                  ChoiceChip(
                    selected: !_joinUseCurrentLoc,
                    label: const Text('Choose on map / search'),
                    avatar: const Icon(Icons.map, size: 16),
                    onSelected: (_) async {
                      final picked = await _pickLocation(
                        title: 'Choose Starting Location',
                        confirmLabel: 'Confirm starting location',
                      );
                      if (picked != null && mounted) {
                        setState(() {
                          _joinUseCurrentLoc = false;
                          _joinSource = picked;
                        });
                      }
                    },
                  ),
                ],
              ),
              if (!_joinUseCurrentLoc && _joinSource != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'From: ${_joinSource!.label}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 16),
              if (needsGps && !hasGps)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Waiting for GPS...',
                    style: TextStyle(color: Colors.white54, fontSize: 13),
                  ),
                ),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: canJoin
                      ? () {
                          setState(() => _viewingActiveRide = true);
                          rs.joinRide(
                            code: _codeCtrl.text,
                            memberName: _nameCtrl.text,
                            currentPos: selectedSource,
                            source: selectedSource,
                            destination: selectedSource,
                            phone: widget.authService?.currentUser?.phoneNumber,
                            useCustomLocation: !_joinUseCurrentLoc,
                          );
                        }
                      : null,
                  icon: const Icon(Icons.group_add),
                  label: Text(rs.loading ? 'Joining...' : 'Join Ride'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActiveRide(BuildContext context, Ride ride) {
    final rs = widget.rideService;
    final members = ride.members.values.toList();
    _ensureRoutesFetched(members);

    final center = widget.currentPos ??
        (members.isNotEmpty
            ? members.first.position
            : const LatLng(20.5937, 78.9629));

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => setState(() {
                      _viewingActiveRide = false;
                      _mode = _LobbyMode.landing;
                    }),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ride.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Code: ${ride.code}',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: _kAccent,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      final isLeader = rs.currentMemberId == ride.leaderId;
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: Text(isLeader ? 'End Ride?' : 'Leave Ride?'),
                          content: Text(
                            isLeader
                                ? 'You are the leader. Leaving will end this ride for everyone.'
                                : 'Are you sure you want to leave this ride?',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.of(ctx).pop(false),
                              child: const Text('Cancel'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.of(ctx).pop(true),
                              style: FilledButton.styleFrom(
                                  backgroundColor: _kSos),
                              child: Text(isLeader ? 'End Ride' : 'Leave'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) {
                        await rs.leaveRide();
                      }
                    },
                    icon: const Icon(Icons.logout, color: _kSos, size: 18),
                    label: const Text('Leave', style: TextStyle(color: _kSos)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: ride.code));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Copied ${ride.code}')),
                      );
                    },
                    icon: const Icon(Icons.copy, size: 15),
                    label: const Text('Copy Code', style: TextStyle(fontSize: 12)),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () =>
                        RideService.shareRideInvite(ride, viaWhatsApp: true),
                    icon: const Icon(Icons.chat, size: 15, color: _kGood),
                    label: const Text('WhatsApp', style: TextStyle(fontSize: 12)),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => RideService.shareRideInvite(ride),
                    icon: const Icon(Icons.share, size: 15),
                    label: const Text('Share Link', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Broadcast Your Status',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: RiderStatus.values.map((s) {
                  final selected = rs.currentStatus == s;
                  final color = _statusColor(s);
                  return ChoiceChip(
                    selected: selected,
                    selectedColor: color.withValues(alpha: 0.25),
                    avatar: Icon(_statusIcon(s), size: 16, color: color),
                    label: Text(s.label),
                    onSelected: (_) => rs.updateStatus(s),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        KeyedSubtree(
          key: _groupMapKey,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: SizedBox(
              height: 250,
              child: Stack(
                children: [
                  FlutterMap(
                    mapController: _groupMapController,
                    options: MapOptions(initialCenter: center, initialZoom: 13),
                    children: [
                      TileLayer(
                        urlTemplate:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                        userAgentPackageName: 'com.example.smartkavach',
                      ),
                      PolylineLayer(
                        polylines:
                            _buildMergedPolylines(members, ride.leaderId),
                      ),
                      MarkerLayer(
                        markers: [
                          for (var i = 0; i < members.length; i++) ...[
                            Marker(
                              point: members[i].position,
                              width: 90,
                              height: 52,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _kCard,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: _isStale(members[i])
                                            ? Colors.grey
                                            : _statusColor(members[i].status),
                                      ),
                                    ),
                                    child: Text(
                                      members[i].name,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  Icon(
                                    _statusIcon(members[i].status),
                                    color: _isStale(members[i])
                                        ? Colors.grey
                                        : _statusColor(members[i].status),
                                    size: 24,
                                  ),
                                ],
                              ),
                            ),
                            Marker(
                              point: members[i].destination,
                              width: 24,
                              height: 24,
                              child: Icon(
                                Icons.flag,
                                color: _kRouteColors[i % _kRouteColors.length],
                                size: 20,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                  Positioned(
                    right: 10,
                    bottom: 10,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        FloatingActionButton.small(
                          heroTag: 'group_fit_ride',
                          backgroundColor: _kCard,
                          foregroundColor: _kAccent,
                          tooltip: 'Fit entire group ride',
                          onPressed: () => _fitGroupRide(members),
                          child: const Icon(Icons.fit_screen, size: 18),
                        ),
                        const SizedBox(height: 6),
                        FloatingActionButton.small(
                          heroTag: 'group_recenter',
                          backgroundColor: _kCard,
                          foregroundColor: Colors.white,
                          tooltip: 'Center on current location',
                          onPressed: () {
                            try {
                              _groupMapController.move(center, 15);
                            } catch (_) {}
                          },
                          child: const Icon(Icons.my_location, size: 18),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Text(
                    'Members (${members.length})',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Wrap(
                    spacing: 4,
                    children: [
                      if (!rs.hasDemoMembers)
                        TextButton.icon(
                          onPressed: () =>
                              rs.addDemoRidemates(nearPos: widget.currentPos),
                          icon: const Icon(Icons.person_add, size: 15),
                          label: const Text('Add Demo',
                              style: TextStyle(fontSize: 12)),
                        ),
                      TextButton.icon(
                        onPressed: () {
                          rs.simulateDemoRidemateCrash(
                            currentPos: widget.currentPos,
                          );
                        },
                        icon: const Icon(Icons.warning_amber_rounded,
                            size: 15, color: _kSos),
                        label: const Text('Crash Demo',
                            style: TextStyle(fontSize: 12, color: _kSos)),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (final m in members)
                Builder(builder: (context) {
                  final key = _routeKey(m);
                  final routeFailed =
                      _routeCache.containsKey(key) && _routeCache[key] == null;
                  final isMe = m.id == rs.currentMemberId;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      backgroundColor:
                          _statusColor(m.status).withValues(alpha: 0.2),
                      child: Icon(
                        _statusIcon(m.status),
                        color: _statusColor(m.status),
                      ),
                    ),
                    title: Text(isMe ? '${m.name} (You)' : '${m.name} (${m.role})'),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isStale(m)
                              ? _lastSeenText(m)
                              : 'Status: ${m.status.label}',
                          style: TextStyle(
                            color: _isStale(m)
                                ? Colors.grey
                                : _statusColor(m.status),
                          ),
                        ),
                        if (m.destName != null && m.destName!.isNotEmpty)
                          Text(
                            'Heading to: ${m.destName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: Colors.white54, fontSize: 12),
                          ),
                        if (routeFailed)
                          const Text(
                            'Route unavailable',
                            style: TextStyle(color: Colors.white38, fontSize: 12),
                          ),
                      ],
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Focus on ${m.name}',
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(
                              minWidth: 34, minHeight: 34),
                          icon: const Icon(Icons.center_focus_strong,
                              size: 19, color: Color(0xFF4EA8DE)),
                          onPressed: () => _focusGroupMember(m),
                        ),
                        if (!isMe) ...[
                          IconButton(
                            tooltip: 'Directions to ${m.name}',
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(
                                minWidth: 34, minHeight: 34),
                            icon: const Icon(Icons.directions,
                                size: 19, color: _kAccent),
                            onPressed: () =>
                                SosService.openDirectionsTo(m.position),
                          ),
                          IconButton(
                            tooltip: 'Call ${m.name}',
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(
                                minWidth: 34, minHeight: 34),
                            icon: Icon(
                              Icons.call,
                              size: 19,
                              color: (m.phone != null && m.phone!.isNotEmpty)
                                  ? _kGood
                                  : Colors.white24,
                            ),
                            onPressed: () async {
                              if (m.phone == null || m.phone!.isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                        'No phone number saved for ${m.name}'),
                                  ),
                                );
                                return;
                              }
                              await SosService.callRidemate(m.phone!);
                            },
                          ),
                        ],
                      ],
                    ),
                  );
                }),
            ],
          ),
        ),
        ],
      ),
    );
  }

  Widget _card({required Widget child}) => Material(
        color: _kCard,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      );
}
