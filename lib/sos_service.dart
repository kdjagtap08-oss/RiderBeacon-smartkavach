import 'package:another_telephony/telephony.dart';
import 'package:flutter/services.dart';
import 'package:flutter_phone_direct_caller/flutter_phone_direct_caller.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

typedef SmsPermissionRequester = Future<bool> Function();
typedef SmsSender = Future<void> Function(String number, String message);
typedef DirectCaller = Future<bool> Function(String number);
typedef DialerLauncher = Future<bool> Function(String number);
typedef PositionFetcher = Future<LatLng?> Function();

class SosDispatchOutcome {
  const SosDispatchOutcome({
    required this.smsPermissionGranted,
    required this.smsSentCount,
    required this.directCallSucceeded,
    required this.dialerFallbackOpened,
    required this.statusMessage,
  });

  final bool smsPermissionGranted;
  final int smsSentCount;
  final bool directCallSucceeded;
  final bool dialerFallbackOpened;
  final String statusMessage;
}

/// Handles resilient SOS SMS/call dispatch, direct calling, and map directions.
///
/// Guarantees that if SMS permission is denied/unavailable, calling still runs,
/// and if direct call permission is denied/unavailable, SMS still runs and a
/// `tel:` dialer fallback is attempted.
class SosService {
  static const _alarmChannel = MethodChannel('smartkavach/alarm');

  /// Plays a loud countdown alarm beep over the phone speaker / connected audio.
  static Future<void> playAlarmBeep() async {
    try {
      HapticFeedback.heavyImpact();
    } catch (_) {}
    try {
      await _alarmChannel.invokeMethod('playSirenBeep');
    } catch (_) {}
  }

  /// Plays a distinct urgent double-beep when a fellow ridemate crashes.
  static Future<void> playPeerEmergencyAlert() async {
    try {
      HapticFeedback.heavyImpact();
    } catch (_) {}
    try {
      await _alarmChannel.invokeMethod('playPeerAlert');
    } catch (_) {}
  }

  static Future<SosDispatchOutcome> dispatch({
    required List<String> numbers,
    LatLng? lastKnownPos,
    bool isAutoCrashTrigger = false,
    String? customMessage,
    bool includeEmergencyNumber = false,
    String emergencyNumber = '112',
    SmsPermissionRequester? requestSmsPermission,
    SmsSender? sendSms,
    DirectCaller? directCall,
    DialerLauncher? dialerFallback,
    PositionFetcher? fetchFreshPosition,
    VoidCallback? onSosTriggered,
  }) async {
    try {
      HapticFeedback.heavyImpact();
    } catch (_) {}

    onSosTriggered?.call();

    if (numbers.isEmpty && !includeEmergencyNumber) {
      return const SosDispatchOutcome(
        smsPermissionGranted: false,
        smsSentCount: 0,
        directCallSucceeded: false,
        dialerFallbackOpened: false,
        statusMessage: 'Add an emergency contact in SOS settings first',
      );
    }

    // 1) Resolve GPS coordinates safely
    LatLng? here = lastKnownPos;
    if (here == null) {
      try {
        here = await (fetchFreshPosition?.call() ?? _defaultFreshPosition());
      } catch (_) {}
    }

    final where = here == null
        ? 'Location unavailable.'
        : 'https://maps.google.com/?q=${here.latitude.toStringAsFixed(5)},${here.longitude.toStringAsFixed(5)}';
    final prefix = isAutoCrashTrigger ? 'CRASH DETECTED!' : 'SOS!';
    final text = customMessage ?? '$prefix I need help. My location: $where';

    // 2) SMS dispatch (isolated try/catch so failure never blocks calling)
    var smsGranted = false;
    var smsSentCount = 0;
    if (numbers.isNotEmpty) {
      try {
        smsGranted =
            await (requestSmsPermission?.call() ?? _defaultRequestSms());
        if (smsGranted) {
          final sender = sendSms ?? _defaultSendSms;
          for (final n in numbers) {
            try {
              await sender(n, text);
              smsSentCount++;
            } catch (_) {}
          }
        }
      } catch (_) {
        smsGranted = false;
      }
    }

    // 3) Direct phone call (isolated try/catch + tel: dialer fallback)
    var directCallSucceeded = false;
    var dialerOpened = false;
    final primaryNumber =
        numbers.isNotEmpty ? numbers.first : emergencyNumber;
    try {
      directCallSucceeded =
          await (directCall?.call(primaryNumber) ?? _defaultDirectCall(primaryNumber));
    } catch (_) {
      directCallSucceeded = false;
    }

    if (!directCallSucceeded) {
      try {
        dialerOpened = await (dialerFallback?.call(primaryNumber) ??
            openDialer(primaryNumber));
      } catch (_) {
        dialerOpened = false;
      }
    }

    // 4) Clear summary message
    final String statusMessage;
    if (smsGranted && smsSentCount > 0 && directCallSucceeded) {
      statusMessage =
          'SOS SMS sent to $smsSentCount contact(s) & calling $primaryNumber';
    } else if (!smsGranted && directCallSucceeded) {
      statusMessage = 'SMS permission denied — calling $primaryNumber';
    } else if (smsGranted && smsSentCount > 0 && !directCallSucceeded) {
      statusMessage = dialerOpened
          ? 'SOS SMS sent to $smsSentCount contact(s) (direct call denied, opened dialer)'
          : 'SOS SMS sent to $smsSentCount contact(s) (call permission denied)';
    } else if (directCallSucceeded) {
      statusMessage = 'SOS SMS failed — calling $primaryNumber';
    } else {
      statusMessage = dialerOpened
          ? 'SMS & direct call unavailable — opened phone dialer'
          : 'SMS & call permissions denied — check app permissions';
    }

    return SosDispatchOutcome(
      smsPermissionGranted: smsGranted,
      smsSentCount: smsSentCount,
      directCallSucceeded: directCallSucceeded,
      dialerFallbackOpened: dialerOpened,
      statusMessage: statusMessage,
    );
  }

  static Future<LatLng?> _defaultFreshPosition() async {
    final p = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(timeLimit: Duration(seconds: 8)),
    );
    return LatLng(p.latitude, p.longitude);
  }

  static Future<bool> _defaultRequestSms() async {
    final granted = await Telephony.instance.requestSmsPermissions;
    return granted ?? false;
  }

  static Future<void> _defaultSendSms(String number, String message) async {
    await Telephony.instance.sendSms(to: number, message: message);
  }

  static Future<bool> _defaultDirectCall(String number) async {
    final ok = await FlutterPhoneDirectCaller.callNumber(number);
    return ok ?? false;
  }

  /// Opens the system phone dialer via `tel:` URI (works without CALL_PHONE).
  static Future<bool> openDialer(String number) async {
    final uri = Uri(scheme: 'tel', path: number.trim());
    if (await canLaunchUrl(uri)) {
      return launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    return false;
  }

  /// Calls a ridemate using direct call with `tel:` dialer fallback.
  static Future<bool> callRidemate(String number) async {
    final clean = number.trim();
    if (clean.isEmpty) return false;
    try {
      final ok = await _defaultDirectCall(clean);
      if (ok) return true;
    } catch (_) {}
    try {
      return await openDialer(clean);
    } catch (_) {
      return false;
    }
  }

  /// Opens external turn-by-turn maps directions to [destination].
  static Future<bool> openDirectionsTo(LatLng destination) async {
    final lat = destination.latitude;
    final lng = destination.longitude;

    final navUri = Uri.parse('google.navigation:q=$lat,$lng&mode=d');
    final geoUri = Uri.parse('geo:$lat,$lng?q=$lat,$lng(Ridemate)');
    final webUri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving',
    );

    try {
      if (await canLaunchUrl(navUri)) {
        return await launchUrl(navUri, mode: LaunchMode.externalApplication);
      }
      if (await canLaunchUrl(geoUri)) {
        return await launchUrl(geoUri, mode: LaunchMode.externalApplication);
      }
      return await launchUrl(webUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
