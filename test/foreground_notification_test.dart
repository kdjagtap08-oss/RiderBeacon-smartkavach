import 'package:flutter_test/flutter_test.dart';
import 'package:smart_kavach/crash_detector.dart';
import 'package:smart_kavach/foreground_service_manager.dart';
import 'package:smart_kavach/models/ride.dart';

RideMember _member({
  required String id,
  required String name,
  required RiderStatus status,
}) {
  return RideMember(
    id: id,
    name: name,
    role: id == 'u1' ? 'leader' : 'member',
    lat: 19.076,
    lng: 72.877,
    sourceLat: 19.076,
    sourceLng: 72.877,
    destLat: 19.090,
    destLng: 72.890,
    status: status,
    updatedAt: 1700000000000,
  );
}

void main() {
  group('ForegroundServiceManager.buildRideSummary', () {
    test('formats solo ride summary with speed, helmet, and contacts', () {
      final summary = ForegroundServiceManager.buildRideSummary(
        speedKmh: 42.4,
        helmetConnected: true,
        emergencyContactCount: 2,
      );

      expect(summary.title, equals('SmartKavach • Ride Guard Active'));
      expect(
        summary.text,
        equals('Solo Ride • 42 km/h • Helmet Connected • 2 SOS contacts'),
      );
    });

    test('formats group convoy status counts when in a group ride', () {
      final ride = Ride(
        code: 'RID42X',
        name: 'Lonavala Morning',
        leaderId: 'u1',
        members: {
          'u1': _member(id: 'u1', name: 'Parth', status: RiderStatus.riding),
          'u2': _member(id: 'u2', name: 'Vikram', status: RiderStatus.riding),
          'u3': _member(id: 'u3', name: 'Rohan', status: RiderStatus.onBreak),
          'u4': _member(
              id: 'u4', name: 'Aarav', status: RiderStatus.mechanical),
        },
      );

      final summary = ForegroundServiceManager.buildRideSummary(
        speedKmh: 58.0,
        helmetConnected: true,
        activeRide: ride,
      );

      expect(
        summary.title,
        equals('Group: Lonavala Morning (RID42X) • 4 riders'),
      );
      expect(
        summary.text,
        equals('2 riding • 1 break • 1 mech • 58 km/h • Helmet OK'),
      );
    });

    test('highlights peer SOS alert in notification title and summary', () {
      final ride = Ride(
        code: 'SOS999',
        name: 'Night Convoy',
        leaderId: 'u1',
        members: {
          'u1': _member(id: 'u1', name: 'Parth', status: RiderStatus.riding),
          'u2':
              _member(id: 'u2', name: 'Vikram', status: RiderStatus.emergency),
        },
      );

      final summary = ForegroundServiceManager.buildRideSummary(
        speedKmh: 15.0,
        helmetConnected: false,
        activeRide: ride,
      );

      expect(summary.title, equals('🚨 SOS: Vikram • SOS999'));
      expect(
        summary.text,
        equals('1 SOS • 1 riding • 15 km/h • Helmet Offline'),
      );
    });

    test('prioritizes local crash alertTriggered state over normal summary', () {
      final ride = Ride(
        code: 'ABC123',
        name: 'Highway Run',
        leaderId: 'u1',
        members: {
          'u1': _member(id: 'u1', name: 'Parth', status: RiderStatus.riding),
        },
      );

      final summary = ForegroundServiceManager.buildRideSummary(
        speedKmh: 0,
        helmetConnected: true,
        activeRide: ride,
        crashState: CrashState.alertTriggered,
      );

      expect(summary.title, equals('🚨 SOS ALERT TRIGGERED • SmartKavach'));
      expect(
        summary.text,
        equals('Group Highway Run (ABC123) • Check phone immediately'),
      );
    });
  });
}
