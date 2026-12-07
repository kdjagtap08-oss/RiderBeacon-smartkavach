import 'dart:async';
import 'dart:math';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/ride.dart';

/// Manages creating, joining, and syncing a group ride via Firebase Realtime Database,
/// plus local demo ridemates for single-device showcase and testing.
class RideService extends ChangeNotifier {
  RideService({FirebaseDatabase? database}) : _injectedDb = database;

  final FirebaseDatabase? _injectedDb;
  FirebaseDatabase get _db => _injectedDb ?? FirebaseDatabase.instance;

  Ride? activeRide;
  Ride? _baseRide;
  final Map<String, RideMember> _demoMembers = {};
  bool _isLocalDemoRide = false;

  String? currentMemberId;
  RiderStatus currentStatus = RiderStatus.riding;
  bool useCustomLocation = false;
  bool loading = false;
  String? error;

  bool get isDemoRide => _isLocalDemoRide;
  bool get hasDemoMembers => _demoMembers.isNotEmpty;

  StreamSubscription<DatabaseEvent>? _membersSub;
  DateTime _lastLocSync = DateTime.fromMillisecondsSinceEpoch(0);

  String _generateCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rng = Random.secure();
    return List.generate(6, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  Future<String> _ensureMemberId() async {
    if (_injectedDb == null && Firebase.apps.isEmpty) {
      throw StateError('Firebase is not initialized on this device.');
    }
    var user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      final cred = await FirebaseAuth.instance.signInAnonymously();
      user = cred.user;
    }
    if (user == null) {
      throw StateError('Unable to authenticate with Firebase.');
    }
    return user.uid;
  }

  void _rebuildActiveRide() {
    if (_baseRide == null) {
      activeRide = null;
    } else {
      final merged = Map<String, RideMember>.from(_baseRide!.members)
        ..addAll(_demoMembers);
      activeRide = Ride(
        code: _baseRide!.code,
        name: _baseRide!.name,
        leaderId: _baseRide!.leaderId,
        members: merged,
      );
    }
    notifyListeners();
  }

  /// Creates a new ride as leader and starts listening for member updates.
  Future<bool> createRide({
    required String rideName,
    required String leaderName,
    required LatLng currentPos,
    required LatLng source,
    required LatLng destination,
    String? destName,
    String? phone,
  }) async {
    loading = true;
    error = null;
    notifyListeners();

    try {
      final code = _generateCode();
      final memberId = await _ensureMemberId();
      final leader = RideMember(
        id: memberId,
        name: leaderName.trim(),
        role: 'leader',
        lat: currentPos.latitude,
        lng: currentPos.longitude,
        sourceLat: source.latitude,
        sourceLng: source.longitude,
        destLat: destination.latitude,
        destLng: destination.longitude,
        status: RiderStatus.riding,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        destName: destName,
        phone: phone,
      );

      final ref = _db.ref('rides/$code');
      await ref.set({
        'name': rideName.trim(),
        'leaderId': memberId,
        'createdAt': ServerValue.timestamp,
        'members': {
          memberId: leader.toMap(),
        },
      });

      _demoMembers.clear();
      _isLocalDemoRide = false;
      currentMemberId = memberId;
      currentStatus = RiderStatus.riding;
      useCustomLocation = false;
      _baseRide = Ride(
        code: code,
        name: rideName.trim(),
        leaderId: memberId,
        members: {memberId: leader},
      );
      _listenToMembers(code);
      loading = false;
      _rebuildActiveRide();
      return true;
    } catch (e) {
      error = 'Failed to create ride: $e';
      loading = false;
      notifyListeners();
      return false;
    }
  }

  /// Joins an existing ride using its 6-character code.
  Future<bool> joinRide({
    required String code,
    required String memberName,
    required LatLng currentPos,
    required LatLng source,
    required LatLng destination,
    String? destName,
    String? phone,
    bool useCustomLocation = false,
  }) async {
    final normalized = code.trim().toUpperCase();
    if (normalized.length != 6) {
      error = 'Enter a valid 6-character ride code';
      notifyListeners();
      return false;
    }

    loading = true;
    error = null;
    notifyListeners();

    try {
      final ref = _db.ref('rides/$normalized');
      final snap = await ref.get();
      if (!snap.exists || snap.value is! Map) {
        error = 'Ride "$normalized" not found';
        loading = false;
        notifyListeners();
        return false;
      }

      final data = snap.value as Map<dynamic, dynamic>;
      final rideName = (data['name'] as String?) ?? 'Group Ride';
      final leaderId = (data['leaderId'] as String?) ?? '';
      final existingMembers = _parseMembers(data['members']);
      final leader = existingMembers[leaderId];

      final effectiveDest = leader != null ? leader.destination : destination;
      final effectiveDestName = destName ?? leader?.destName;

      final memberId = await _ensureMemberId();
      final member = RideMember(
        id: memberId,
        name: memberName.trim(),
        role: 'member',
        lat: currentPos.latitude,
        lng: currentPos.longitude,
        sourceLat: source.latitude,
        sourceLng: source.longitude,
        destLat: effectiveDest.latitude,
        destLng: effectiveDest.longitude,
        status: RiderStatus.riding,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        destName: effectiveDestName,
        phone: phone,
      );

      await ref.child('members/$memberId').set(member.toMap());

      _demoMembers.clear();
      _isLocalDemoRide = false;
      currentMemberId = memberId;
      currentStatus = RiderStatus.riding;
      this.useCustomLocation = useCustomLocation;
      _baseRide = Ride(
        code: normalized,
        name: rideName,
        leaderId: leaderId,
        members: existingMembers..[memberId] = member,
      );
      _listenToMembers(normalized);
      loading = false;
      _rebuildActiveRide();
      return true;
    } catch (e) {
      error = 'Failed to join ride: $e';
      loading = false;
      notifyListeners();
      return false;
    }
  }

  /// Starts a local solo showcase ride (no Firebase write needed) or adds demo
  /// ridemates to the current ride so all group features can be demonstrated.
  void startDemoRide({
    required String riderName,
    String? phone,
    LatLng? currentPos,
  }) {
    final pos = currentPos ?? const LatLng(19.0760, 72.8777);
    if (_baseRide == null) {
      final myId = 'local_leader';
      final dest = LatLng(pos.latitude + 0.018, pos.longitude + 0.015);
      final me = RideMember(
        id: myId,
        name: riderName.trim().isNotEmpty ? riderName.trim() : 'You',
        role: 'leader',
        lat: pos.latitude,
        lng: pos.longitude,
        sourceLat: pos.latitude,
        sourceLng: pos.longitude,
        destLat: dest.latitude,
        destLng: dest.longitude,
        status: currentStatus,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        destName: 'Demo Highway Point',
        phone: phone,
      );
      _isLocalDemoRide = true;
      currentMemberId = myId;
      _baseRide = Ride(
        code: 'DEMO01',
        name: 'Showcase Convoy Ride',
        leaderId: myId,
        members: {myId: me},
      );
    }
    addDemoRidemates(nearPos: pos);
  }

  /// Adds two simulated ridemates near [nearPos] (or active ride center)
  /// purely in-memory so Firebase RTDB security rules are never violated.
  void addDemoRidemates({LatLng? nearPos}) {
    final anchor = nearPos ??
        _baseRide?.members[currentMemberId]?.position ??
        const LatLng(19.0760, 72.8777);
    final dest = _baseRide?.members.values.firstOrNull?.destination ??
        LatLng(anchor.latitude + 0.018, anchor.longitude + 0.015);
    final destName =
        _baseRide?.members.values.firstOrNull?.destName ?? 'Demo Destination';
    final now = DateTime.now().millisecondsSinceEpoch;

    _demoMembers['demo_vikram'] = RideMember(
      id: 'demo_vikram',
      name: 'Vikram (Demo)',
      role: 'member',
      lat: anchor.latitude + 0.0042,
      lng: anchor.longitude + 0.0031,
      sourceLat: anchor.latitude + 0.0042,
      sourceLng: anchor.longitude + 0.0031,
      destLat: dest.latitude,
      destLng: dest.longitude,
      status: _demoMembers['demo_vikram']?.status ?? RiderStatus.riding,
      updatedAt: now,
      destName: destName,
      phone: '+919876543210',
    );

    _demoMembers['demo_rohan'] = RideMember(
      id: 'demo_rohan',
      name: 'Rohan (Demo)',
      role: 'member',
      lat: anchor.latitude - 0.0030,
      lng: anchor.longitude - 0.0022,
      sourceLat: anchor.latitude - 0.0030,
      sourceLng: anchor.longitude - 0.0022,
      destLat: dest.latitude,
      destLng: dest.longitude,
      status: _demoMembers['demo_rohan']?.status ?? RiderStatus.onBreak,
      updatedAt: now,
      destName: destName,
      phone: '+919876501234',
    );

    _rebuildActiveRide();
  }

  /// Triggers an emergency crash status on a simulated ridemate strictly while
  /// an active ride group exists. Returns false if not currently in a ride.
  bool simulateDemoRidemateCrash({
    LatLng? currentPos,
  }) {
    if (_baseRide == null) {
      return false;
    }
    if (_demoMembers.isEmpty) {
      addDemoRidemates(nearPos: currentPos);
    }

    final vikram = _demoMembers['demo_vikram'];
    if (vikram != null) {
      // Toggle back to riding first if already emergency so repeated demos trigger cleanly
      if (vikram.status == RiderStatus.emergency) {
        _demoMembers['demo_vikram'] = vikram.copyWith(
          status: RiderStatus.riding,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        _rebuildActiveRide();
      }
      _demoMembers['demo_vikram'] = vikram.copyWith(
        status: RiderStatus.emergency,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      _rebuildActiveRide();
      return true;
    }
    return false;
  }

  /// Clears locally simulated demo ridemates.
  void clearDemoRidemates() {
    _demoMembers.clear();
    if (_isLocalDemoRide) {
      _baseRide = null;
      currentMemberId = null;
      _isLocalDemoRide = false;
    }
    _rebuildActiveRide();
  }

  void _listenToMembers(String code) {
    _membersSub?.cancel();
    _membersSub = _db.ref('rides/$code/members').onValue.listen((event) {
      if (_baseRide == null || _isLocalDemoRide) return;
      if (event.snapshot.value == null) {
        _membersSub?.cancel();
        _membersSub = null;
        _baseRide = null;
        _demoMembers.clear();
        currentMemberId = null;
        currentStatus = RiderStatus.riding;
        error = 'The ride was ended by the leader';
        _rebuildActiveRide();
        return;
      }
      final parsed = _parseMembers(event.snapshot.value);
      _baseRide = Ride(
        code: _baseRide!.code,
        name: _baseRide!.name,
        leaderId: _baseRide!.leaderId,
        members: parsed,
      );
      _rebuildActiveRide();
    });
  }

  Map<String, RideMember> _parseMembers(dynamic raw) {
    final result = <String, RideMember>{};
    if (raw is Map) {
      raw.forEach((key, value) {
        if (value is Map) {
          result[key.toString()] = RideMember.fromMap(key.toString(), value);
        }
      });
    }
    return result;
  }

  /// Throttled GPS update to Firebase (at most once every 2 seconds).
  Future<void> updateLocation(LatLng pos) async {
    if (useCustomLocation) return;
    final ride = _baseRide;
    final id = currentMemberId;
    if (ride == null || id == null) return;

    final now = DateTime.now();
    if (now.difference(_lastLocSync).inSeconds < 2) return;
    _lastLocSync = now;

    if (_isLocalDemoRide) {
      final me = ride.members[id];
      if (me != null) {
        final updated = Map<String, RideMember>.from(ride.members);
        updated[id] = me.copyWith(
          lat: pos.latitude,
          lng: pos.longitude,
          updatedAt: now.millisecondsSinceEpoch,
        );
        _baseRide = Ride(
          code: ride.code,
          name: ride.name,
          leaderId: ride.leaderId,
          members: updated,
        );
        _rebuildActiveRide();
      }
      return;
    }

    try {
      await _db.ref('rides/${ride.code}/members/$id').update({
        'lat': pos.latitude,
        'lng': pos.longitude,
        'updatedAt': now.millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  /// Broadcasts the current rider's status (Riding, Break, Mechanical, Emergency).
  Future<void> updateStatus(RiderStatus status) async {
    final ride = _baseRide;
    final id = currentMemberId;
    currentStatus = status;

    if (ride != null && id != null && _isLocalDemoRide) {
      final me = ride.members[id];
      if (me != null) {
        final updated = Map<String, RideMember>.from(ride.members);
        updated[id] = me.copyWith(
          status: status,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        _baseRide = Ride(
          code: ride.code,
          name: ride.name,
          leaderId: ride.leaderId,
          members: updated,
        );
      }
      _rebuildActiveRide();
      return;
    }

    notifyListeners();
    if (ride == null || id == null) return;

    try {
      await _db.ref('rides/${ride.code}/members/$id').update({
        'status': status.dbValue,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  Future<void> leaveRide() async {
    final ride = _baseRide;
    final id = currentMemberId;
    final wasLocalDemo = _isLocalDemoRide;
    final wasLeader = ride != null && id != null && ride.leaderId == id;
    await _membersSub?.cancel();
    _membersSub = null;
    _baseRide = null;
    _demoMembers.clear();
    _isLocalDemoRide = false;
    currentMemberId = null;
    currentStatus = RiderStatus.riding;
    useCustomLocation = false;
    _rebuildActiveRide();

    if (!wasLocalDemo && ride != null && id != null) {
      try {
        if (wasLeader) {
          await _db.ref('rides/${ride.code}').remove();
        } else {
          await _db.ref('rides/${ride.code}/members/$id').remove();
        }
      } catch (_) {}
    }
  }

  /// Syncs updated rider name / phone number into the active ride and Firebase.
  Future<void> updateMemberProfile({
    required String name,
    String? phone,
  }) async {
    final ride = _baseRide;
    final id = currentMemberId;
    if (ride == null || id == null) return;

    final trimmedName = name.trim();
    final trimmedPhone = phone?.trim();
    final existing = ride.members[id];
    if (existing != null) {
      final updated = Map<String, RideMember>.from(ride.members);
      updated[id] = existing.copyWith(
        name: trimmedName.isNotEmpty ? trimmedName : existing.name,
        phone: trimmedPhone == null || trimmedPhone.isEmpty ? null : trimmedPhone,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      _baseRide = Ride(
        code: ride.code,
        name: ride.name,
        leaderId: ride.leaderId,
        members: updated,
      );
      _rebuildActiveRide();
    }

    if (_isLocalDemoRide) return;

    try {
      await _db.ref('rides/${ride.code}/members/$id').update({
        if (trimmedName.isNotEmpty) 'name': trimmedName,
        'phone': trimmedPhone == null || trimmedPhone.isEmpty ? null : trimmedPhone,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  /// Fetches currently available rides from Firebase.
  Future<List<({String code, String name, int memberCount})>>
      fetchAvailableRides() async {
    if (_injectedDb == null && Firebase.apps.isEmpty) return [];
    final snap = await _db.ref('rides').get();
    if (!snap.exists || snap.value is! Map) return [];
    final raw = snap.value as Map<dynamic, dynamic>;
    final list = <({String code, String name, int memberCount})>[];
    raw.forEach((key, value) {
      if (value is Map) {
        final name = (value['name'] as String?) ?? 'Group Ride';
        final members = value['members'];
        final count = members is Map ? members.length : 0;
        list.add((code: key.toString(), name: name, memberCount: count));
      }
    });
    return list;
  }

  /// Builds a shareable invite text for messaging apps such as WhatsApp or SMS.
  static String buildShareInviteMessage(Ride ride) {
    final dest = ride.members.values.firstOrNull?.destName;
    final destLine =
        (dest != null && dest.trim().isNotEmpty) ? '\nDestination: $dest' : '';
    return 'Join my SmartKavach convoy ride "${ride.name}"!$destLine\n'
        'Ride Code: ${ride.code}\n'
        'Tap link or enter the code in the Group tab:\n'
        'https://smartkavach.app/ride?code=${ride.code}';
  }

  /// Shares the active ride via WhatsApp when available, or opens the system
  /// share sheet as fallback (or directly when [viaWhatsApp] is false).
  static Future<bool> shareRideInvite(
    Ride ride, {
    bool viaWhatsApp = false,
  }) async {
    final text = buildShareInviteMessage(ride);
    if (viaWhatsApp) {
      final encoded = Uri.encodeComponent(text);
      for (final uri in [
        Uri.parse('whatsapp://send?text=$encoded'),
        Uri.parse('https://wa.me/?text=$encoded'),
      ]) {
        try {
          if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
            return true;
          }
        } catch (_) {}
      }
    }

    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          subject: 'Join SmartKavach Convoy: ${ride.name} (${ride.code})',
        ),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _membersSub?.cancel();
    super.dispose();
  }
}
