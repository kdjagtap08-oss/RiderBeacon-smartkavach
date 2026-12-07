import 'dart:async';
import 'dart:math';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../models/ride.dart';

/// Manages creating, joining, and syncing a group ride via Firebase Realtime Database.
class RideService extends ChangeNotifier {
  RideService({FirebaseDatabase? database}) : _injectedDb = database;

  final FirebaseDatabase? _injectedDb;
  FirebaseDatabase get _db => _injectedDb ?? FirebaseDatabase.instance;

  Ride? activeRide;
  String? currentMemberId;
  RiderStatus currentStatus = RiderStatus.riding;
  bool useCustomLocation = false;
  bool loading = false;
  String? error;

  StreamSubscription<DatabaseEvent>? _membersSub;
  DateTime _lastLocSync = DateTime.fromMillisecondsSinceEpoch(0);

  String _generateCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rng = Random.secure();
    return List.generate(6, (_) => chars[rng.nextInt(chars.length)]).join();
  }

  String _generateMemberId() {
    return FirebaseAuth.instance.currentUser!.uid;
  }

  /// Creates a new ride as leader and starts listening for member updates.
  Future<bool> createRide({
    required String rideName,
    required String leaderName,
    required LatLng currentPos,
    required LatLng source,
    required LatLng destination,
    String? destName,
  }) async {
    loading = true;
    error = null;
    notifyListeners();

    try {
      final code = _generateCode();
      final memberId = _generateMemberId();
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

      currentMemberId = memberId;
      currentStatus = RiderStatus.riding;
      useCustomLocation = false;
      activeRide = Ride(
        code: code,
        name: rideName.trim(),
        leaderId: memberId,
        members: {memberId: leader},
      );
      _listenToMembers(code);
      loading = false;
      notifyListeners();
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

      final memberId = _generateMemberId();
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
      );

      await ref.child('members/$memberId').set(member.toMap());

      currentMemberId = memberId;
      currentStatus = RiderStatus.riding;
      this.useCustomLocation = useCustomLocation;
      activeRide = Ride(
        code: normalized,
        name: rideName,
        leaderId: leaderId,
        members: _parseMembers(data['members'])..[memberId] = member,
      );
      _listenToMembers(normalized);
      loading = false;
      notifyListeners();
      return true;
    } catch (e) {
      error = 'Failed to join ride: $e';
      loading = false;
      notifyListeners();
      return false;
    }
  }

  void _listenToMembers(String code) {
    _membersSub?.cancel();
    _membersSub = _db.ref('rides/$code/members').onValue.listen((event) {
      if (activeRide == null) return;
      if (event.snapshot.value == null) {
        _membersSub?.cancel();
        _membersSub = null;
        activeRide = null;
        currentMemberId = null;
        currentStatus = RiderStatus.riding;
        error = 'The ride was ended by the leader';
        notifyListeners();
        return;
      }
      final parsed = _parseMembers(event.snapshot.value);
      activeRide = Ride(
        code: activeRide!.code,
        name: activeRide!.name,
        leaderId: activeRide!.leaderId,
        members: parsed,
      );
      notifyListeners();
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
    final ride = activeRide;
    final id = currentMemberId;
    if (ride == null || id == null) return;

    final now = DateTime.now();
    if (now.difference(_lastLocSync).inSeconds < 2) return;
    _lastLocSync = now;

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
    final ride = activeRide;
    final id = currentMemberId;
    currentStatus = status;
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
    final ride = activeRide;
    final id = currentMemberId;
    final wasLeader = ride != null && id != null && ride.leaderId == id;
    await _membersSub?.cancel();
    _membersSub = null;
    activeRide = null;
    currentMemberId = null;
    currentStatus = RiderStatus.riding;
    useCustomLocation = false;
    notifyListeners();

    if (ride != null && id != null) {
      try {
        if (wasLeader) {
          await _db.ref('rides/${ride.code}').remove();
        } else {
          await _db.ref('rides/${ride.code}/members/$id').remove();
        }
      } catch (_) {}
    }
  }

  /// Fetches currently available rides from Firebase.
  Future<List<({String code, String name, int memberCount})>>
      fetchAvailableRides() async {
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

  @override
  void dispose() {
    _membersSub?.cancel();
    super.dispose();
  }
}
