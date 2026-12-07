import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:smart_kavach/sos_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SosService Resilient Dispatch Tests', () {
    test('sends SMS to all contacts and calls first when both permissions granted',
        () async {
      final sentTo = <String>[];
      String? calledNumber;

      final outcome = await SosService.dispatch(
        numbers: ['+919876543210', '+919876500000'],
        lastKnownPos: const LatLng(19.0760, 72.8777),
        requestSmsPermission: () async => true,
        sendSms: (number, message) async => sentTo.add(number),
        directCall: (number) async {
          calledNumber = number;
          return true;
        },
        dialerFallback: (_) async => false,
      );

      expect(outcome.smsPermissionGranted, isTrue);
      expect(outcome.smsSentCount, equals(2));
      expect(sentTo, equals(['+919876543210', '+919876500000']));
      expect(outcome.directCallSucceeded, isTrue);
      expect(calledNumber, equals('+919876543210'));
      expect(outcome.dialerFallbackOpened, isFalse);
    });

    test('places call even when SMS permission is denied', () async {
      String? calledNumber;
      var smsSendAttempted = false;

      final outcome = await SosService.dispatch(
        numbers: ['+919876543210'],
        lastKnownPos: const LatLng(19.0760, 72.8777),
        requestSmsPermission: () async => false,
        sendSms: (_, _) async => smsSendAttempted = true,
        directCall: (number) async {
          calledNumber = number;
          return true;
        },
        dialerFallback: (_) async => false,
      );

      expect(smsSendAttempted, isFalse);
      expect(outcome.smsPermissionGranted, isFalse);
      expect(outcome.smsSentCount, equals(0));
      expect(outcome.directCallSucceeded, isTrue);
      expect(calledNumber, equals('+919876543210'));
      expect(outcome.statusMessage, contains('calling +919876543210'));
    });

    test('places call even when SMS permission request throws an exception',
        () async {
      String? calledNumber;

      final outcome = await SosService.dispatch(
        numbers: ['+919876543210'],
        lastKnownPos: const LatLng(19.0760, 72.8777),
        requestSmsPermission: () async => throw Exception('SMS blocked'),
        directCall: (number) async {
          calledNumber = number;
          return true;
        },
        dialerFallback: (_) async => false,
      );

      expect(outcome.smsPermissionGranted, isFalse);
      expect(outcome.directCallSucceeded, isTrue);
      expect(calledNumber, equals('+919876543210'));
    });

    test('sends SMS and opens dialer fallback when direct call is denied',
        () async {
      final sentTo = <String>[];
      String? dialerNumber;

      final outcome = await SosService.dispatch(
        numbers: ['+919876543210', '+919811112222'],
        lastKnownPos: const LatLng(19.0760, 72.8777),
        requestSmsPermission: () async => true,
        sendSms: (number, _) async => sentTo.add(number),
        directCall: (_) async => false,
        dialerFallback: (number) async {
          dialerNumber = number;
          return true;
        },
      );

      expect(outcome.smsPermissionGranted, isTrue);
      expect(outcome.smsSentCount, equals(2));
      expect(sentTo.length, equals(2));
      expect(outcome.directCallSucceeded, isFalse);
      expect(outcome.dialerFallbackOpened, isTrue);
      expect(dialerNumber, equals('+919876543210'));
      expect(outcome.statusMessage, contains('SOS SMS sent to 2 contact(s)'));
    });

    test('handles both SMS and direct call denied gracefully via dialer fallback',
        () async {
      String? dialerNumber;

      final outcome = await SosService.dispatch(
        numbers: ['+919876543210'],
        lastKnownPos: const LatLng(19.0760, 72.8777),
        requestSmsPermission: () async => false,
        directCall: (_) async => throw Exception('CALL_PHONE denied'),
        dialerFallback: (number) async {
          dialerNumber = number;
          return true;
        },
      );

      expect(outcome.smsSentCount, equals(0));
      expect(outcome.directCallSucceeded, isFalse);
      expect(outcome.dialerFallbackOpened, isTrue);
      expect(dialerNumber, equals('+919876543210'));
    });

    test('dials 112 when no personal contacts exist and includeEmergencyNumber is enabled',
        () async {
      String? calledNumber;
      var smsRequested = false;

      final outcome = await SosService.dispatch(
        numbers: const [],
        includeEmergencyNumber: true,
        lastKnownPos: const LatLng(19.0760, 72.8777),
        requestSmsPermission: () async {
          smsRequested = true;
          return true;
        },
        directCall: (number) async {
          calledNumber = number;
          return true;
        },
        dialerFallback: (_) async => false,
      );

      expect(smsRequested, isFalse);
      expect(outcome.directCallSucceeded, isTrue);
      expect(calledNumber, equals('112'));
    });

    test('audible alarm helpers execute safely without platform handler in unit tests',
        () async {
      await SosService.playAlarmBeep();
      await SosService.playPeerEmergencyAlert();
    });
  });
}
