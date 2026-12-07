import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'crash_detector.dart';
import 'models/ride.dart';

@pragma('vm:entry-point')
void startForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(SmartKavachTaskHandler());
}

class SmartKavachTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    if (kDebugMode) {
      print('SmartKavach Foreground Service started: ${starter.name}');
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Periodic background keep-alive
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    if (kDebugMode) {
      print('SmartKavach Foreground Service destroyed (timeout: $isTimeout)');
    }
  }

  static const _notifPrefix = 'SK_NOTIF::';
  static const _notifSep = '||';

  @override
  void onReceiveData(Object data) {
    if (data is String) {
      if (data.startsWith(_notifPrefix)) {
        final payload = data.substring(_notifPrefix.length);
        final idx = payload.indexOf(_notifSep);
        if (idx > 0) {
          FlutterForegroundTask.updateService(
            notificationTitle: payload.substring(0, idx),
            notificationText: payload.substring(idx + _notifSep.length),
          );
          return;
        }
      }
      FlutterForegroundTask.updateService(
        notificationTitle: 'SmartKavach • Ride Guard Active',
        notificationText: data,
      );
    }
  }

  @override
  void onNotificationButtonPressed(String id) {}

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp('/');
  }

  @override
  void onNotificationDismissed() {}
}

class ForegroundServiceManager {
  static bool _initialized = false;

  /// Initializes communication port and service notification configuration.
  static void init() {
    if (_initialized) return;
    _initialized = true;

    FlutterForegroundTask.initCommunicationPort();

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'smartkavach_ride_guard',
        channelName: 'SmartKavach Ride Guard',
        channelDescription:
            'Keeps crash detection and helmet sensors active while riding.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(10000), // 10s heartbeat
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );
  }

  /// Requests notification permission on Android 13+.
  static Future<void> requestPermissions() async {
    if (!Platform.isAndroid) return;

    final permission = await FlutterForegroundTask.checkNotificationPermission();
    if (permission != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
  }

  /// Starts the persistent background foreground service.
  static Future<bool> startService({String initialText = 'Monitoring telematics & helmet'}) async {
    if (!Platform.isAndroid) return true;
    init();
    await requestPermissions();

    if (await FlutterForegroundTask.isRunningService) {
      return true;
    }

    final result = await FlutterForegroundTask.startService(
      serviceId: 101,
      notificationTitle: 'SmartKavach • Ride Guard Active',
      notificationText: initialText,
      callback: startForegroundCallback,
    );

    return result is ServiceRequestSuccess;
  }

  /// Builds a concise, human-readable persistent notification summary for both
  /// solo rides and active group convoys.
  static ({String title, String text}) buildRideSummary({
    required double speedKmh,
    required bool helmetConnected,
    Ride? activeRide,
    CrashState crashState = CrashState.idle,
    int emergencyContactCount = 0,
  }) {
    final speedText = '${speedKmh.toStringAsFixed(0)} km/h';
    final helmetText = helmetConnected ? 'Helmet OK' : 'Helmet Offline';

    if (crashState == CrashState.alertTriggered) {
      return (
        title: '🚨 SOS ALERT TRIGGERED • SmartKavach',
        text: activeRide != null
            ? 'Group ${activeRide.name} (${activeRide.code}) • Check phone immediately'
            : '$speedText • Check crash countdown immediately',
      );
    }

    if (activeRide != null) {
      final members = activeRide.members.values.toList();
      final emergencies =
          members.where((m) => m.status == RiderStatus.emergency).toList();
      final ridingCount =
          members.where((m) => m.status == RiderStatus.riding).length;
      final breakCount =
          members.where((m) => m.status == RiderStatus.onBreak).length;
      final mechCount =
          members.where((m) => m.status == RiderStatus.mechanical).length;

      final title = emergencies.isNotEmpty
          ? '🚨 SOS: ${emergencies.map((m) => m.name).join(', ')} • ${activeRide.code}'
          : 'Group: ${activeRide.name} (${activeRide.code}) • ${members.length} riders';

      final summaryParts = <String>[
        if (emergencies.isNotEmpty) '${emergencies.length} SOS',
        if (ridingCount > 0) '$ridingCount riding',
        if (breakCount > 0) '$breakCount break',
        if (mechCount > 0) '$mechCount mech',
        speedText,
        helmetText,
      ];

      return (title: title, text: summaryParts.join(' • '));
    }

    final title = (crashState == CrashState.impactSeen ||
            crashState == CrashState.confirming)
        ? '⚠️ Impact Check • SmartKavach'
        : 'SmartKavach • Ride Guard Active';
    final soloParts = <String>[
      'Solo Ride',
      speedText,
      helmetConnected ? 'Helmet Connected' : 'Helmet Waiting',
      if (emergencyContactCount > 0) '$emergencyContactCount SOS contacts',
    ];
    return (title: title, text: soloParts.join(' • '));
  }

  /// Updates the persistent notification with real-time ride & convoy summary.
  static void updateStatusSummary({
    required double speedKmh,
    required bool helmetConnected,
    Ride? activeRide,
    CrashState crashState = CrashState.idle,
    int emergencyContactCount = 0,
  }) {
    if (!Platform.isAndroid) return;
    final summary = buildRideSummary(
      speedKmh: speedKmh,
      helmetConnected: helmetConnected,
      activeRide: activeRide,
      crashState: crashState,
      emergencyContactCount: emergencyContactCount,
    );
    FlutterForegroundTask.sendDataToTask(
      '${SmartKavachTaskHandler._notifPrefix}${summary.title}'
      '${SmartKavachTaskHandler._notifSep}${summary.text}',
    );
  }

  /// Updates notification text with real-time speed & status.
  static void updateNotification(String text) {
    if (!Platform.isAndroid) return;
    FlutterForegroundTask.sendDataToTask(text);
  }

  /// Stops the background service.
  static Future<bool> stopService() async {
    if (!Platform.isAndroid) return true;
    if (!await FlutterForegroundTask.isRunningService) {
      return true;
    }
    final result = await FlutterForegroundTask.stopService();
    return result is ServiceRequestSuccess;
  }

  /// Checks if service is currently running.
  static Future<bool> get isRunning async {
    if (!Platform.isAndroid) return false;
    return await FlutterForegroundTask.isRunningService;
  }
}
