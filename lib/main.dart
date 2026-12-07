import 'dart:async';
import 'gyro.dart';
import 'pages/account_page.dart';
import 'pages/auth_onboarding_page.dart';
import 'pages/group_ride_page.dart';
import 'models/ride.dart' as ride_model;
import 'services/ride_service.dart';
import 'sos_service.dart';
import 'crash_detector.dart';
import 'crash_countdown_dialog.dart';
import 'simulation_panel.dart';
import 'incident_feedback_sheet.dart';
import 'incident_log_service.dart';
import 'incident_log_sheet.dart';
import 'foreground_service_manager.dart';
import 'ml_crash_classifier.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'group_ride_model.dart';
import 'group_ride_service.dart';
import 'convoy_calculator.dart';
import 'convoy_rider_marker.dart';
import 'group_ride_sheet.dart';
import 'convoy_crash_dialog.dart';
import 'convoy_route_service.dart';
import 'auth_service.dart';
import 'package:app_links/app_links.dart';

const kBg = Color(0xFF0E1116);
const kCard = Color(0xFF181D25);
const kAccent = Color(0xFFFF6B2C);
const kGood = Color(0xFF3DDC97);
const kSos = Color(0xFFE5323B);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    if (FirebaseAuth.instance.currentUser == null) {
      await FirebaseAuth.instance.signInAnonymously();
    }
  } catch (e) {
    debugPrint('Firebase init/auth failed: $e');
  }
  runApp(const SmartKavachApp());
}

class SmartKavachApp extends StatelessWidget {
  const SmartKavachApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'SmartKavach',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          useMaterial3: true,
          scaffoldBackgroundColor: kBg,
          colorScheme: ColorScheme.fromSeed(
              seedColor: kAccent, brightness: Brightness.dark),
          navigationBarTheme: const NavigationBarThemeData(
              backgroundColor: kCard, indicatorColor: Color(0x33FF6B2C)),
        ),
        home: const Shell(),
      );
}

// ───────────────────────── Services ─────────────────────────

/// Phone GPS: position + speed (km/h).
class Tracker extends ChangeNotifier {
  final map = MapController();
  StreamSubscription<Position>? _sub;
  LatLng? pos;
  double speed = 0;
  String? error;
  bool autoCenterOnUser = true;

  Future<void> start() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      error = 'Turn on location (GPS)';
      return notifyListeners();
    }
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) {
      p = await Geolocator.requestPermission();
    }
    if (p == LocationPermission.denied ||
        p == LocationPermission.deniedForever) {
      error = 'Location permission needed';
      return notifyListeners();
    }
    _sub = Geolocator.getPositionStream(
      locationSettings:
          const LocationSettings(accuracy: LocationAccuracy.bestForNavigation),
    ).listen((f) {
      pos = LatLng(f.latitude, f.longitude);
      speed = f.speed < 0 ? 0 : f.speed * 3.6; // m/s -> km/h
      notifyListeners();
      if (autoCenterOnUser) {
        try {
          map.move(pos!, 17);
        } catch (_) {}
      }
    });
  }

  void centerOnUser({double zoom = 17}) {
    autoCenterOnUser = true;
    if (pos != null) {
      try {
        map.move(pos!, zoom);
      } catch (_) {}
    }
    notifyListeners();
  }

  void moveToLocation(LatLng target, {double zoom = 17}) {
    autoCenterOnUser = false;
    try {
      map.move(target, zoom);
    } catch (_) {}
    notifyListeners();
  }

  void fitBounds(List<LatLng> points) {
    if (points.isEmpty) return;
    autoCenterOnUser = false;
    if (points.length == 1) {
      moveToLocation(points.first, zoom: 16);
      return;
    }
    try {
      final bounds = LatLngBounds.fromPoints(points);
      map.fitCamera(
        CameraFit.bounds(
          bounds: bounds,
          padding: const EdgeInsets.all(40),
        ),
      );
    } catch (_) {}
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}

/// BLE link to the helmet's ESP32.
class HelmetLink extends ChangeNotifier {
  List<ScanResult> results = [];
  BluetoothDevice? device;
  bool scanning = false, connecting = false;
  BluetoothConnectionState state = BluetoothConnectionState.disconnected;
  StreamSubscription? _a, _b, _c;
  final gyro = GyroFeed();   

  HelmetLink() {
    _a = FlutterBluePlus.scanResults.listen((r) {
      results = r.where((e) => e.device.platformName.isNotEmpty).toList()
        ..sort((x, y) => y.rssi.compareTo(x.rssi));
      notifyListeners();
    });
    _b = FlutterBluePlus.isScanning.listen((s) {
      scanning = s;
      notifyListeners();
    });
  }

  bool get connected => state == BluetoothConnectionState.connected;
  String get name => device?.platformName ?? '';

  Future<void> scan() =>
      FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));

  Future<void> connect(BluetoothDevice d) async {
    await FlutterBluePlus.stopScan();
    _c?.cancel();
    device = d;
    connecting = true;
    notifyListeners();
    _c = d.connectionState.listen((s) {
      if (s != BluetoothConnectionState.connected) gyro.clear();
      state = s;
      notifyListeners();
    });
    try {
      await d.connect(license: License.nonprofit, timeout: const Duration(seconds: 10));
      await gyro.attach(d);
    } catch (_) {
      device = null;
    }
    connecting = false;
    notifyListeners();
  }

  Future<void> disconnect() async {
    await device?.disconnect();
    device = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _a?.cancel();
    _b?.cancel();
    _c?.cancel();
    super.dispose();
  }
}

// ───────────────────────── Shell ─────────────────────────

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final tracker = Tracker();
  final helmet = HelmetLink();
  final contacts = Contacts();
  final crashDetector = CrashDetector();
  final authService = AuthService();
  final groupRideService = GroupRideService();
  final _appLinks = AppLinks();
  StreamSubscription<Uri>? _linkSub;
  StreamSubscription<List<ConvoyMemberMetric>>? _convoySub;
  String? _lastAlertedCrashUserId;
  bool _isShowingCountdown = false;
  bool _authInitialized = false;
  int tab = 0;
  final GlobalKey<_HomePageState> _homePageKey = GlobalKey<_HomePageState>();

  @override
  void initState() {
    super.initState();
    ForegroundServiceManager.startService();
    tracker.start();
    tracker.addListener(_syncLocation);
    rideService.addListener(_onRideUpdate);
    helmet.addListener(_updateRideGuardNotification);
    contacts.addListener(_updateRideGuardNotification);
    contacts.load();
    crashDetector.startHardwareFeed();
    authService.init().then((_) {
      if (mounted) {
        setState(() => _authInitialized = true);
      }
    });

    tracker.addListener(_onTrackerUpdate);
    helmet.gyro.addListener(_onGyroUpdate);
    crashDetector.addListener(_onCrashUpdate);

    _convoySub = groupRideService.convoyMetricsStream.listen(_onConvoyMetricsUpdate);
    _initDeepLinks();
    _updateRideGuardNotification();
  }

  void _initDeepLinks() {
    _appLinks.getInitialLink().then((uri) {
      if (uri != null) _handleDeepLink(uri);
    }).catchError((_) {});

    _linkSub = _appLinks.uriLinkStream.listen((uri) {
      _handleDeepLink(uri);
    });
  }

  Future<void> _handleDeepLink(Uri uri) async {
    // Matches https://smartkavach.app/ride?code=XXXXXX, /ride/{code}, or smartkavach://ride/{code}
    String? code = uri.queryParameters['code']?.trim().toUpperCase();
    if ((code == null || code.isEmpty) && uri.pathSegments.isNotEmpty) {
      if (uri.pathSegments.first == 'ride' && uri.pathSegments.length >= 2) {
        code = uri.pathSegments[1].toUpperCase();
      } else if (uri.pathSegments.length == 1 && uri.host == 'ride') {
        code = uri.pathSegments[0].toUpperCase();
      }
    }
    if (code != null && code.length == 6) {
      final user = authService.currentUser ?? await authService.init();
      final pos = tracker.pos ?? const LatLng(19.0760, 72.8777);
      final ok = await rideService.joinRide(
        code: code,
        memberName: user.displayName,
        currentPos: pos,
        source: pos,
        destination: pos,
        phone: user.phoneNumber,
      );
      if (!mounted) return;
      if (ok) {
        setState(() => tab = 2);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Joined Group Ride ($code) successfully!'),
            backgroundColor: kGood,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(rideService.error ?? 'Could not join ride $code'),
            backgroundColor: kSos,
          ),
        );
      }
      return;
    }
    if (code != null && code.length >= 4) {
      try {
        final user = authService.currentUser ?? await authService.init();
        await groupRideService.joinRide(
          rideCode: code,
          userId: user.id,
          displayName: user.displayName,
          photoUrl: user.photoUrl,
          phoneNumber: user.phoneNumber,
          initialPosition: tracker.pos ?? const LatLng(19.0760, 72.8777),
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Joined Convoy ($code) successfully!'),
              backgroundColor: const Color(0xFF3DDC97),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not join ride: ${e.toString().replaceAll("Exception: ", "")}'),
              backgroundColor: const Color(0xFFE5323B),
            ),
          );
        }
      }
    }
  }

  void _updateRideGuardNotification() {
    ForegroundServiceManager.updateStatusSummary(
      speedKmh: tracker.speed,
      helmetConnected: helmet.connected,
      activeRide: rideService.activeRide,
      crashState: crashDetector.state,
      emergencyContactCount: contacts.numbers.length,
    );
  }

  void _onTrackerUpdate() {
    crashDetector.feedGpsSpeed(tracker.speed);
    if (tracker.pos != null && groupRideService.currentRide != null) {
      groupRideService.updateMyTelemetry(
        position: tracker.pos!,
        speedKmh: tracker.speed,
      );
    }
    _updateRideGuardNotification();
  }

  void _onGyroUpdate() {
    final v = helmet.gyro.values;
    if (v != null && v.length == 3) {
      crashDetector.feedHelmetGyro(v[0], v[1], v[2]);
    }
  }

  void _onConvoyMetricsUpdate(List<ConvoyMemberMetric> metrics) {
    if (!mounted) return;
    for (final m in metrics) {
      if (m.position != RelativePosition.here &&
          m.member.status == RiderStatus.crashAlert &&
          _lastAlertedCrashUserId != m.member.userId) {
        _lastAlertedCrashUserId = m.member.userId;
        _showPeerCrashDialog(m);
        break;
      }
    }
  }

  void _showPeerCrashDialog(ConvoyMemberMetric metric) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => ConvoyCrashDialog(
        metric: metric,
        onDismiss: () => Navigator.of(dialogContext).pop(),
      ),
    );
  }

  void _onCrashUpdate() {
    _updateRideGuardNotification();
    if (crashDetector.state == CrashState.alertTriggered && !_isShowingCountdown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            crashDetector.state == CrashState.alertTriggered &&
            !_isShowingCountdown) {
          _showCountdownDialog();
        }
      });
    }
  }

  Future<void> _showCountdownDialog() async {
    _isShowingCountdown = true;
    if (!mounted) return;

    final mlLabel = crashDetector.lastMlPrediction != null
        ? switch (crashDetector.lastMlPrediction!) {
            RideEventClass.normalRiding => 'Normal Riding',
            RideEventClass.pothole => 'Road Shock / Pothole',
            RideEventClass.droppedPhone => 'Dropped Phone',
            RideEventClass.severeCrash => 'Severe Motorcycle Crash',
          }
        : 'Severe Motorcycle Crash (Physics Gate)';
    final mlConf = crashDetector.lastMlConfidence ?? 0.99;

    // Log the initial crash detection incident to offline storage
    IncidentLogService.logIncident(IncidentRecord(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      timestamp: DateTime.now(),
      type: IncidentType.crashAlert,
      latitude: tracker.pos?.latitude,
      longitude: tracker.pos?.longitude,
      speedKmh: tracker.speed,
      maxImpactG: crashDetector.lastAccelG,
      maxGyroDps: crashDetector.lastGyroMag,
      mlPrediction: mlLabel,
      mlConfidence: mlConf,
    ));

    await showGeneralDialog(
      context: context,
      barrierDismissible: false,
      barrierLabel: 'Crash Alert',
      pageBuilder: (dialogContext, anim1, anim2) => CrashCountdownDialog(
        totalSeconds: 15,
        onCancel: () {
          crashDetector.acknowledge();
          if (groupRideService.currentRide != null) {
            groupRideService.updateMyStatus(RiderStatus.riding);
          }
          IncidentLogService.updateLatestFeedback('Cancelled by rider');
          Navigator.of(dialogContext, rootNavigator: true).pop();
          _showFeedbackSheet();
        },
        onTimeout: () {
          IncidentLogService.logIncident(IncidentRecord(
            id: DateTime.now().millisecondsSinceEpoch.toString(),
            timestamp: DateTime.now(),
            type: IncidentType.sosDispatched,
            latitude: tracker.pos?.latitude,
            longitude: tracker.pos?.longitude,
            speedKmh: tracker.speed,
            maxImpactG: crashDetector.lastAccelG,
            maxGyroDps: crashDetector.lastGyroMag,
            mlPrediction: mlLabel,
            mlConfidence: mlConf,
          ));
          if (groupRideService.currentRide != null) {
            groupRideService.updateMyStatus(RiderStatus.crashAlert);
          }
          Navigator.of(dialogContext, rootNavigator: true).pop();
          sendSosAlert(
            context: context,
            tracker: tracker,
            contacts: contacts,
            isAutoCrashTrigger: true,
            onSosTriggered: () =>
                rideService.updateStatus(ride_model.RiderStatus.emergency),
          );
        },
      ),
    );
    _isShowingCountdown = false;
  }

  void _showFeedbackSheet() {
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (bottomSheetContext) => IncidentFeedbackSheet(
        onFeedbackSelected: (reason) {
          final label = switch (reason) {
            IncidentReason.pothole => 'Road bump / pothole',
            IncidentReason.droppedPhone => 'Phone dropped / mount loose',
            IncidentReason.minorFallSafe => 'Minor fall (unhurt)',
            IncidentReason.otherFalseAlarm => 'False alarm',
            IncidentReason.dismissed => 'Resumed ride',
          };
          IncidentLogService.updateLatestFeedback(label);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Feedback logged: $label'), duration: const Duration(seconds: 2)),
          );
        },
        onSendReassuranceText: _sendReassuranceMessage,
      ),
    );
  }

  Future<void> _sendReassuranceMessage() async {
    final msg = ScaffoldMessenger.of(context);
    if (contacts.numbers.isEmpty) return;

    const text =
        "SmartKavach Update: I had a minor slide with my bike, but I am completely unhurt and safe! No assistance needed.";
    final outcome = await SosService.dispatch(
      numbers: contacts.numbers,
      lastKnownPos: tracker.pos,
      customMessage: text,
      directCall: (_) async => true,
      dialerFallback: (_) async => false,
    );
    if (outcome.smsSentCount > 0) {
      IncidentLogService.updateLatestFeedback('Minor fall (unhurt)',
          reassuranceSent: true);
      msg.showSnackBar(
        const SnackBar(
            content: Text("'I'm Safe' reassurance text sent to contacts")),
      );
    } else {
      msg.showSnackBar(
        const SnackBar(
            content: Text('SMS permission denied for reassurance text')),
      );
    }
  }

  final rideService = RideService();

  final Map<String, ride_model.RiderStatus> _lastMemberStatuses = {};

  void _onRideUpdate() {
    _updateRideGuardNotification();
    final ride = rideService.activeRide;
    if (ride == null) {
      _lastMemberStatuses.clear();
      return;
    }
    for (final m in ride.members.values) {
      final prev = _lastMemberStatuses[m.id];
      _lastMemberStatuses[m.id] = m.status;
      if (m.id != rideService.currentMemberId &&
          m.status == ride_model.RiderStatus.emergency &&
          prev != ride_model.RiderStatus.emergency &&
          mounted) {
        SosService.playPeerEmergencyAlert();
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: kSos),
                SizedBox(width: 8),
                Flexible(
                  child: Text(
                    'Emergency Alert',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            content: Text(
              '${m.name} has triggered an emergency! Focus on the map, navigate, or call them immediately.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Dismiss'),
              ),
              TextButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  setState(() => tab = 0);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _homePageKey.currentState
                        ?.focusOnPosition(m.position, m.name);
                  });
                },
                icon: const Icon(Icons.center_focus_strong, size: 16),
                label: const Text('Focus Map'),
              ),
              TextButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  SosService.openDirectionsTo(m.position);
                },
                icon: const Icon(Icons.directions, size: 16),
                label: const Text('Directions'),
              ),
              if (m.phone != null && m.phone!.isNotEmpty)
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    SosService.callRidemate(m.phone!);
                  },
                  style: FilledButton.styleFrom(backgroundColor: kGood),
                  icon: const Icon(Icons.call, size: 16, color: Colors.black),
                  label: const Text('Call',
                      style: TextStyle(color: Colors.black)),
                ),
            ],
          ),
        );
      }
    }
  }

  void _syncLocation() {
    final pos = tracker.pos;
    if (pos != null) {
      rideService.updateLocation(pos);
    }
  }

  @override
  void dispose() {
    _linkSub?.cancel();
    _convoySub?.cancel();
    ForegroundServiceManager.stopService();
    tracker.removeListener(_onTrackerUpdate);
    helmet.gyro.removeListener(_onGyroUpdate);
    crashDetector.removeListener(_onCrashUpdate);

    tracker.removeListener(_syncLocation);
    rideService.removeListener(_onRideUpdate);
    helmet.removeListener(_updateRideGuardNotification);
    contacts.removeListener(_updateRideGuardNotification);
    tracker.dispose();
    helmet.dispose();
    contacts.dispose();
    crashDetector.dispose();
    groupRideService.dispose();
    rideService.dispose();
    authService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_authInitialized) {
      return const Scaffold(
        backgroundColor: kBg,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'SmartKavach',
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
              ),
              SizedBox(height: 16),
              CircularProgressIndicator(color: kAccent),
            ],
          ),
        ),
      );
    }

    if (!authService.hasRegisteredAccount) {
      return AuthOnboardingPage(
        authService: authService,
        onAuthenticated: (_) {
          if (mounted) setState(() {});
        },
      );
    }

    return Scaffold(
      body: SafeArea(
        child: IndexedStack(index: tab, children: [
          HomePage(
              key: _homePageKey,
              t: tracker,
              h: helmet,
              contacts: contacts,
              crash: crashDetector,
              auth: authService,
              groupRide: groupRideService,
              rideService: rideService,
              openHelmet: () => setState(() => tab = 1),
              openGroup: () => setState(() => tab = 2),
              openAccount: () => setState(() => tab = 3),
              onSignOut: () async {
                await authService.signOut();
                if (mounted) setState(() => tab = 0);
              },
              onSosTriggered: () =>
                  rideService.updateStatus(ride_model.RiderStatus.emergency)),
          HelmetPage(h: helmet),
          ListenableBuilder(
            listenable: tracker,
            builder: (context, _) => GroupRidePage(
              rideService: rideService,
              currentPos: tracker.pos,
              authService: authService,
            ),
          ),
          AccountPage(
            authService: authService,
            rideService: rideService,
            onOpenSosSettings: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => SosSettingsPage(contacts: contacts),
              ),
            ),
            onSignedOut: () {
              if (mounted) setState(() => tab = 0);
            },
          ),
        ]),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.speed), label: 'Ride'),
          NavigationDestination(
              icon: Icon(Icons.sports_motorsports), label: 'Helmet'),
          NavigationDestination(icon: Icon(Icons.groups), label: 'Group'),
          NavigationDestination(
              icon: Icon(Icons.account_circle), label: 'Account'),
        ],
      ),
    );
  }
}

class Panel extends StatelessWidget {
  const Panel(
      {super.key, required this.child, this.pad = const EdgeInsets.all(16)});
  final Widget child;
  final EdgeInsets pad;

  @override
  Widget build(BuildContext context) => Container(
        padding: pad,
        decoration: BoxDecoration(
            color: kCard, borderRadius: BorderRadius.circular(20)),
        child: child,
      );
}

/// Centralized SOS dispatch (shared by manual button and automated crash trigger).
Future<void> sendSosAlert({
  required BuildContext context,
  required Tracker tracker,
  required Contacts contacts,
  bool isAutoCrashTrigger = false,
  VoidCallback? onSosTriggered,
}) async {
  final msg = ScaffoldMessenger.of(context);
  final outcome = await SosService.dispatch(
    numbers: contacts.numbers,
    lastKnownPos: tracker.pos,
    isAutoCrashTrigger: isAutoCrashTrigger,
    includeEmergencyNumber: contacts.includeEmergency112,
    onSosTriggered: onSosTriggered,
  );
  msg.showSnackBar(
    SnackBar(
      content: Text(outcome.statusMessage),
      action: contacts.includeEmergency112 && contacts.numbers.isNotEmpty
          ? SnackBarAction(
              label: 'Dial 112',
              textColor: kSos,
              onPressed: () => SosService.openDialer('112'),
            )
          : null,
    ),
  );
}

// ───────────────────────── Ride tab ─────────────────────────

// ───────────────────────── Ride tab ─────────────────────────

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.t,
    required this.h,
    required this.contacts,
    required this.crash,
    required this.openHelmet,
    this.auth,
    this.groupRide,
    this.rideService,
    this.openGroup,
    this.openAccount,
    this.onSignOut,
    this.onSosTriggered,
  });

  final Tracker t;
  final HelmetLink h;
  final Contacts contacts;
  final CrashDetector crash;
  final VoidCallback openHelmet;
  final AuthService? auth;
  final GroupRideService? groupRide;
  final RideService? rideService;
  final VoidCallback? openGroup;
  final VoidCallback? openAccount;
  final Future<void> Function()? onSignOut;
  final VoidCallback? onSosTriggered;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final Map<String, List<LatLng>> _memberRoutes = {};
  final Map<String, LatLng> _memberRouteStartPos = {};
  final Set<String> _offTrackMembers = {};
  final Set<String> _inFlightRouteRequests = {};
  String? _lastRouteRideCode;
  LatLng? _lastDestinationLocation;
  StreamSubscription<GroupRide?>? _rideSub;
  final GlobalKey _mapSectionKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _rideSub = widget.groupRide?.rideStream.listen((_) {
      if (mounted) {
        _checkAndFetchRoutes();
        setState(() {});
      }
    });
    _checkAndFetchRoutes();
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.groupRide != widget.groupRide) {
      _rideSub?.cancel();
      _rideSub = widget.groupRide?.rideStream.listen((_) {
        if (mounted) {
          _checkAndFetchRoutes();
          setState(() {});
        }
      });
      _checkAndFetchRoutes();
    }
  }

  @override
  void dispose() {
    _rideSub?.cancel();
    super.dispose();
  }

  void _checkAndFetchRoutes() {
    final ride = widget.groupRide?.currentRide;
    if (ride == null || ride.destinationLocation == null) {
      if (_memberRoutes.isNotEmpty || _lastDestinationLocation != null) {
        _memberRoutes.clear();
        _memberRouteStartPos.clear();
        _offTrackMembers.clear();
        _inFlightRouteRequests.clear();
        _lastDestinationLocation = null;
        _lastRouteRideCode = null;
      }
      return;
    }

    final dest = ride.destinationLocation!;
    final rideCode = ride.rideCode;
    final destChanged = _lastDestinationLocation == null ||
        _lastDestinationLocation!.latitude != dest.latitude ||
        _lastDestinationLocation!.longitude != dest.longitude ||
        _lastRouteRideCode != rideCode;

    if (destChanged) {
      _memberRoutes.clear();
      _memberRouteStartPos.clear();
      _offTrackMembers.clear();
      _inFlightRouteRequests.clear();
      _lastDestinationLocation = dest;
      _lastRouteRideCode = rideCode;
    }

    final myId = widget.auth?.currentUser?.id ?? widget.groupRide?.currentUserId;

    // Fetch route for each member
    for (final member in ride.members.values) {
      final key = member.userId;
      final isMe = key == myId;
      final startPos = (isMe && widget.t.pos != null) ? widget.t.pos! : member.position;

      final lastStart = _memberRouteStartPos[key];
      final needsRecalculation = !_memberRoutes.containsKey(key) ||
          destChanged ||
          (lastStart != null && ConvoyCalculator.distanceBetween(lastStart, startPos) > 250.0);

      if (needsRecalculation && !_inFlightRouteRequests.contains(key)) {
        _inFlightRouteRequests.add(key);
        _memberRouteStartPos[key] = startPos;
        ConvoyRouteService.fetchDrivingRoute(
          start: startPos,
          destination: dest,
        ).then((points) {
          _inFlightRouteRequests.remove(key);
          if (mounted) {
            setState(() {
              _memberRoutes[key] = points;
              _evaluateOffTrack(key, startPos, points);
            });
          }
        }).catchError((_) {
          _inFlightRouteRequests.remove(key);
        });
      } else if (_memberRoutes.containsKey(key)) {
        // Re-evaluate off-track with current position
        final points = _memberRoutes[key]!;
        _evaluateOffTrack(key, startPos, points);
      }
    }
  }

  void _evaluateOffTrack(String userId, LatLng position, List<LatLng> routePoints) {
    final offTrack = ConvoyRouteService.isRiderOffTrack(
      position: position,
      routePoints: routePoints,
      thresholdMeters: 120.0,
    );
    if (offTrack && !_offTrackMembers.contains(userId)) {
      _offTrackMembers.add(userId);
    } else if (!offTrack && _offTrackMembers.contains(userId)) {
      _offTrackMembers.remove(userId);
    }
  }

  void _openGroupRideSheet(BuildContext context, GroupRide ride) {
    if (widget.groupRide == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => GroupRideSheet(
        ride: ride,
        metrics: widget.groupRide!.currentMetrics,
        convoyMetricsStream: widget.groupRide!.convoyMetricsStream,
        currentUserId: widget.auth?.currentUser?.id ?? widget.groupRide!.currentUserId ?? '',
        onStatusChanged: (status) => widget.groupRide!.updateMyStatus(status),
        onShareInvite: () => GroupRideService.shareInvite(ride),
        onNavigateToMember: (member) =>
            GroupRideService.openDirectionsTo(member.position),
        onLocateMemberOnMap: (member) {
          Navigator.of(context).pop();
          widget.t.moveToLocation(member.position, zoom: 16);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Focused on ${member.displayName} on map'),
              duration: const Duration(seconds: 2),
            ),
          );
        },
        onEditDestination: () {
          Navigator.of(context).pop();
          _showEditDestinationDialog(ride);
        },
      ),
    );
  }

  void _showEditDestinationDialog(GroupRide ride) {
    final controller = TextEditingController(text: ride.destinationName ?? '');
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: const Color(0xFF181D25),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.edit_location_alt, color: Color(0xFFFF6B2C), size: 22),
            SizedBox(width: 8),
            Text('Set Convoy Destination', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                style: const TextStyle(fontSize: 14, color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'e.g. Pune Railway Station / Lonavala',
                  hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.05),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFFF6B2C),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () async {
              final newName = controller.text.trim();
              Navigator.of(dialogCtx).pop();
              if (newName.isEmpty) {
                await widget.groupRide?.updateDestination(
                  destinationName: null,
                  destinationLocation: null,
                );
                if (mounted) {
                  setState(() {
                    _memberRoutes.clear();
                    _memberRouteStartPos.clear();
                    _offTrackMembers.clear();
                    _lastDestinationLocation = null;
                  });
                }
              } else {
                final loc = await ConvoyRouteService.geocodeAddress(
                  newName,
                  nearLocation: widget.t.pos,
                );
                await widget.groupRide?.updateDestination(
                  destinationName: newName,
                  destinationLocation: loc,
                );
                if (mounted) {
                  setState(() {
                    _lastDestinationLocation = null; // Forces immediate route re-calculation
                  });
                }
                _checkAndFetchRoutes();
              }
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(newName.isEmpty ? 'Destination cleared' : 'Destination updated to $newName'),
                    backgroundColor: const Color(0xFF3DDC97),
                  ),
                );
              }
            },
            child: const Text('Save Destination', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Color _rideStatusColor(ride_model.RiderStatus s) {
    switch (s) {
      case ride_model.RiderStatus.riding:
        return kGood;
      case ride_model.RiderStatus.onBreak:
        return const Color(0xFFF7B801);
      case ride_model.RiderStatus.mechanical:
        return kAccent;
      case ride_model.RiderStatus.emergency:
        return kSos;
    }
  }

  IconData _rideStatusIcon(ride_model.RiderStatus s) {
    switch (s) {
      case ride_model.RiderStatus.riding:
        return Icons.two_wheeler;
      case ride_model.RiderStatus.onBreak:
        return Icons.coffee;
      case ride_model.RiderStatus.mechanical:
        return Icons.build;
      case ride_model.RiderStatus.emergency:
        return Icons.warning_amber_rounded;
    }
  }

  String _formatMemberDistance(ride_model.RideMember m) {
    final pos = widget.t.pos;
    if (pos == null) return m.status.label;
    final meters = ConvoyCalculator.distanceBetween(pos, m.position);
    final distLabel = meters >= 1000
        ? '${(meters / 1000).toStringAsFixed(1)} km'
        : '${meters.round()} m';
    return '$distLabel away • ${m.status.label}';
  }

  void _scrollToMapSection() {
    final mapCtx = _mapSectionKey.currentContext;
    if (mapCtx != null) {
      Scrollable.ensureVisible(
        mapCtx,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOut,
        alignment: 0.08,
      );
    }
  }

  void focusOnPosition(LatLng pos, String label) {
    _scrollToMapSection();
    widget.t.moveToLocation(pos, zoom: 17);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Focused map on $label'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _focusOnMember(ride_model.RideMember m) =>
      focusOnPosition(m.position, m.name);

  Future<void> _callRidemate(ride_model.RideMember m) async {
    if (m.phone == null || m.phone!.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No phone number saved for ${m.name}')),
      );
      return;
    }
    final ok = await SosService.callRidemate(m.phone!);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unable to place call to ${m.phone}')),
      );
    }
  }

  void _showRidemateQuickActions(ride_model.RideMember m) {
    showModalBottomSheet(
      context: context,
      backgroundColor: kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor:
                      _rideStatusColor(m.status).withValues(alpha: 0.2),
                  child: Icon(_rideStatusIcon(m.status),
                      color: _rideStatusColor(m.status)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${m.name} (${m.role})',
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w800),
                      ),
                      Text(
                        _formatMemberDistance(m),
                        style: TextStyle(
                            color: _rideStatusColor(m.status), fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _focusOnMember(m);
                    },
                    icon: const Icon(Icons.center_focus_strong, size: 18),
                    label: const Text('Focus'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: kAccent),
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      SosService.openDirectionsTo(m.position);
                    },
                    icon: const Icon(Icons.directions, size: 18),
                    label: const Text('Directions'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: kGood,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _callRidemate(m);
                    },
                    icon: const Icon(Icons.call, size: 18),
                    label: const Text('Call'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showAccountSheet() {
    final user = widget.auth?.currentUser;
    showModalBottomSheet(
      context: context,
      backgroundColor: kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const CircleAvatar(
                  backgroundColor: Color(0x33FF6B2C),
                  child: Icon(Icons.person, color: kAccent),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        user?.displayName ?? 'Rider',
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w800),
                      ),
                      Text(
                        user?.phoneNumber?.isNotEmpty == true
                            ? user!.phoneNumber!
                            : 'No mobile number set',
                        style: const TextStyle(
                            color: Colors.white60, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (widget.onSignOut != null)
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: kSos,
                    side: const BorderSide(color: kSos),
                  ),
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    await widget.onSignOut!();
                  },
                  icon: const Icon(Icons.logout, size: 18),
                  label: const Text('Sign Out / Switch Account'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFirebaseActiveRideCard(
    BuildContext context,
    RideService rs,
    ride_model.Ride ride,
  ) {
    final members = ride.members.values.toList();
    final myId = rs.currentMemberId;
    final leader = ride.members[ride.leaderId];
    final destName = leader?.destName;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF19232F),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kGood.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.groups, color: kGood, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ride.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                        color: Colors.white,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      'Code: ${ride.code} • ${members.length} rider(s)'
                      '${destName != null && destName.isNotEmpty ? " • To: $destName" : ""}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: kGood,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Share Ride Invite',
                icon: const Icon(Icons.share, size: 17, color: kGood),
                visualDensity: VisualDensity.compact,
                constraints:
                    const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: () =>
                    RideService.shareRideInvite(ride, viaWhatsApp: true),
              ),
              IconButton(
                tooltip: 'Copy Ride Code',
                icon: const Icon(Icons.copy, size: 16, color: Colors.white70),
                visualDensity: VisualDensity.compact,
                constraints:
                    const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: ride.code));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Copied ride code ${ride.code}')),
                  );
                },
              ),
              if (widget.openGroup != null)
                TextButton(
                  onPressed: widget.openGroup,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 32),
                  ),
                  child: const Text('Manage'),
                ),
            ],
          ),
          const Divider(color: Colors.white12, height: 16),
          for (final m in members) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 15,
                    backgroundColor:
                        _rideStatusColor(m.status).withValues(alpha: 0.2),
                    child: Icon(
                      _rideStatusIcon(m.status),
                      size: 15,
                      color: _rideStatusColor(m.status),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m.id == myId ? '${m.name} (You)' : m.name,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          _formatMemberDistance(m),
                          style: TextStyle(
                            fontSize: 11,
                            color: _rideStatusColor(m.status),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Focus on ${m.name}',
                    icon: const Icon(Icons.center_focus_strong,
                        size: 18, color: Color(0xFF4EA8DE)),
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    padding: EdgeInsets.zero,
                    onPressed: () => _focusOnMember(m),
                  ),
                  if (m.id != myId) ...[
                    IconButton(
                      tooltip: 'Directions to ${m.name}',
                      icon: const Icon(Icons.directions,
                          size: 18, color: kAccent),
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      padding: EdgeInsets.zero,
                      onPressed: () => SosService.openDirectionsTo(m.position),
                    ),
                    IconButton(
                      tooltip: 'Call ${m.name}',
                      icon: Icon(
                        Icons.call,
                        size: 18,
                        color: (m.phone != null && m.phone!.isNotEmpty)
                            ? kGood
                            : Colors.white24,
                      ),
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      padding: EdgeInsets.zero,
                      onPressed: () => _callRidemate(m),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _checkAndFetchRoutes();
    return ListenableBuilder(
        listenable: Listenable.merge([
          widget.t,
          widget.h,
          widget.contacts,
          if (widget.rideService != null) widget.rideService!,
        ]),
        builder: (context, _) {
          final activeFirebaseRide = widget.rideService?.activeRide;
          return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Flexible(
                  child: Text(
                    'SmartKavach',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.auth != null)
                      IconButton(
                        tooltip: 'Rider Account',
                        onPressed: widget.openAccount ?? _showAccountSheet,
                        icon: const Icon(Icons.account_circle,
                            color: kAccent, size: 24),
                        visualDensity: VisualDensity.compact,
                      ),
                    TextButton.icon(
                      onPressed: () => showModalBottomSheet(
                        context: context,
                        isScrollControlled: true,
                        backgroundColor: Colors.transparent,
                        builder: (_) => const IncidentLogSheet(),
                      ),
                      icon: const Icon(Icons.history,
                          size: 16, color: Color(0xFF3DDC97)),
                      label: const Text('Ride Log',
                          style: TextStyle(
                              color: Color(0xFF3DDC97),
                              fontSize: 13,
                              fontWeight: FontWeight.w600)),
                      style: TextButton.styleFrom(
                        backgroundColor: kCard,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20)),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: widget.openHelmet,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                        color: kCard, borderRadius: BorderRadius.circular(20)),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.circle,
                            size: 10,
                            color: widget.h.connected ? kGood : Colors.white38),
                        const SizedBox(width: 8),
                        Text(
                            widget.h.connected
                                ? 'Helmet connected'
                                : 'Connect helmet',
                            style: const TextStyle(fontSize: 13)),
                      ],
                    ),
                  ),
                ),
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) =>
                          SosSettingsPage(contacts: widget.contacts))),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                        color: kCard, borderRadius: BorderRadius.circular(20)),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.settings, size: 14, color: kAccent),
                        SizedBox(width: 8),
                        Text('SOS settings', style: TextStyle(fontSize: 13)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (activeFirebaseRide != null && widget.rideService != null) ...[
              const SizedBox(height: 12),
              _buildFirebaseActiveRideCard(
                  context, widget.rideService!, activeFirebaseRide),
            ],
            if (widget.groupRide != null) ...[
              const SizedBox(height: 12),
              StreamBuilder<GroupRide?>(
                stream: widget.groupRide!.rideStream,
                initialData: widget.groupRide!.currentRide,
                builder: (context, snapshot) {
                  final activeRide = snapshot.data;
                  if (activeRide == null) {
                    return const SizedBox.shrink();
                  }

                  return InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => _openGroupRideSheet(context, activeRide),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF19232F),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: kGood.withValues(alpha: 0.5)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.groups, color: kGood, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  activeRide.title,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                    color: Colors.white,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  'Code: ${activeRide.rideCode} • ${activeRide.members.length} Riders in Convoy${activeRide.destinationName != null ? " • To: ${activeRide.destinationName}" : ""}',
                                  style: const TextStyle(fontSize: 11, color: kGood, fontWeight: FontWeight.w600),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.share, color: Colors.white70, size: 16),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => GroupRideService.shareInvite(activeRide),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
            const SizedBox(height: 16),
            Panel(
              child: Column(children: [
                SizedBox(
                  width: 210,
                  height: 210,
                  child: Stack(alignment: Alignment.center, children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: (widget.t.speed / 120).clamp(0.0, 1.0),
                        strokeWidth: 14,
                        strokeCap: StrokeCap.round,
                        backgroundColor: Colors.white10,
                        color: kAccent,
                      ),
                    ),
                    Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(widget.t.speed.toStringAsFixed(0),
                          style: const TextStyle(
                              fontSize: 68, fontWeight: FontWeight.w800)),
                      const Text('km/h',
                          style: TextStyle(color: Colors.white54)),
                    ]),
                  ]),
                ),
                const SizedBox(height: 12),
                Text(
                  widget.t.error ??
                      (widget.t.pos == null
                          ? 'Waiting for GPS...'
                          : '${widget.t.pos!.latitude.toStringAsFixed(5)}, ${widget.t.pos!.longitude.toStringAsFixed(5)}'),
                  style: const TextStyle(color: Colors.white54, fontSize: 13),
                ),
              ]),
            ),
            const SizedBox(height: 16),
            Panel(
              key: _mapSectionKey,
              pad: EdgeInsets.zero,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: SizedBox(
                  height: 230,
                  child: Stack(
                    children: [
                      FlutterMap(
                        mapController: widget.t.map,
                        options: MapOptions(
                          initialCenter: widget.t.pos ?? const LatLng(20.5937, 78.9629),
                          initialZoom: widget.t.pos != null ? 17 : 4,
                          onPositionChanged: (camera, hasGesture) {
                            if (hasGesture && widget.t.autoCenterOnUser) {
                              widget.t.autoCenterOnUser = false;
                            }
                          },
                        ),
                        children: [
                          TileLayer(
                            urlTemplate:
                                'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                            userAgentPackageName: 'com.example.smartkavach',
                          ),

                          // Planned Driving Route Polylines to Destination
                          if (_memberRoutes.isNotEmpty)
                            PolylineLayer(
                              polylines: _memberRoutes.entries.map((entry) {
                                final isMe = entry.key == (widget.auth?.currentUser?.id ?? widget.groupRide?.currentUserId);
                                final isOffTrack = _offTrackMembers.contains(entry.key);
                                final color = isOffTrack
                                    ? const Color(0xFFFF4757).withValues(alpha: 0.85)
                                    : isMe
                                        ? const Color(0xFF2979FF).withValues(alpha: 0.9)
                                        : const Color(0xFF00D2D3).withValues(alpha: 0.65);

                                final points = List<LatLng>.from(entry.value);
                                if (isMe && widget.t.pos != null && points.isNotEmpty) {
                                  points[0] = widget.t.pos!;
                                }
                                final destLoc = widget.groupRide?.currentRide?.destinationLocation;
                                if (destLoc != null && points.isNotEmpty) {
                                  points[points.length - 1] = destLoc;
                                }

                                return Polyline(
                                  points: points,
                                  strokeWidth: isMe ? 5.0 : 3.5,
                                  color: color,
                                );
                              }).toList(),
                            ),

                          // Final Destination Pin (Sleek red map pin style with label pill)
                          if (widget.groupRide?.currentRide?.destinationLocation != null)
                            MarkerLayer(
                              markers: [
                                Marker(
                                  point: widget.groupRide!.currentRide!.destinationLocation!,
                                  width: 140,
                                  height: 60,
                                  alignment: Alignment.center,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.center,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          constraints: const BoxConstraints(maxWidth: 120),
                                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFE5323B),
                                            borderRadius: BorderRadius.circular(10),
                                            boxShadow: [
                                              BoxShadow(
                                                color: Colors.black.withValues(alpha: 0.4),
                                                blurRadius: 4,
                                                offset: const Offset(0, 2),
                                              ),
                                            ],
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Icon(Icons.flag_rounded, size: 11, color: Colors.white),
                                              const SizedBox(width: 4),
                                              Flexible(
                                                child: Text(
                                                  widget.groupRide!.currentRide!.destinationName ?? 'Destination',
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        const Icon(
                                          Icons.location_on,
                                          size: 28,
                                          color: Color(0xFFE5323B),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),

                          if (widget.t.pos != null)
                            MarkerLayer(markers: [
                              Marker(
                                point: widget.t.pos!,
                                width: 40,
                                height: 40,
                                child: const Icon(Icons.navigation,
                                    color: kAccent, size: 36),
                              ),
                            ]),
                          if (activeFirebaseRide != null)
                            MarkerLayer(
                              markers: [
                                for (final m in activeFirebaseRide.members.values)
                                  if (m.id != widget.rideService?.currentMemberId)
                                    Marker(
                                      point: m.position,
                                      width: 110,
                                      height: 56,
                                      child: GestureDetector(
                                        onTap: () => _showRidemateQuickActions(m),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 7, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: kCard,
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                border: Border.all(
                                                    color: _rideStatusColor(
                                                        m.status)),
                                              ),
                                              child: Text(
                                                m.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w700),
                                              ),
                                            ),
                                            Icon(
                                              _rideStatusIcon(m.status),
                                              color: _rideStatusColor(m.status),
                                              size: 24,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                              ],
                            ),
                          if (widget.groupRide != null)
                            StreamBuilder<List<ConvoyMemberMetric>>(
                              stream: widget.groupRide!.convoyMetricsStream,
                              initialData: widget.groupRide!.currentMetrics,
                              builder: (context, snap) {
                                final metrics = snap.data ?? [];
                                final otherMembers =
                                    metrics.where((m) => m.position != RelativePosition.here);
                                if (otherMembers.isEmpty) return const SizedBox.shrink();

                                return MarkerLayer(
                                  markers: otherMembers
                                      .map(
                                        (m) => Marker(
                                          point: m.member.position,
                                          width: 130,
                                          height: 75,
                                          alignment: Alignment.center,
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            alignment: Alignment.center,
                                            child: ConvoyRiderMarker(
                                              metric: m,
                                              isOffTrack: _offTrackMembers.contains(m.member.userId),
                                              onTap: () {
                                                if (widget.groupRide!.currentRide != null) {
                                                  _openGroupRideSheet(
                                                      context, widget.groupRide!.currentRide!);
                                                }
                                              },
                                            ),
                                          ),
                                        ),
                                      )
                                      .toList(),
                                );
                              },
                            ),
                        ],
                      ),

                      // Off-screen Convoy Indicator / HUD overlay
                      if (widget.groupRide != null)
                        StreamBuilder<List<ConvoyMemberMetric>>(
                          stream: widget.groupRide!.convoyMetricsStream,
                          initialData: widget.groupRide!.currentMetrics,
                          builder: (context, snap) {
                            final metrics = snap.data ?? [];
                            final other = metrics.where((m) => m.position != RelativePosition.here).toList();
                            if (other.isEmpty) return const SizedBox.shrink();

                            final ahead = other.where((m) => m.position == RelativePosition.ahead).toList();
                            final behind = other.where((m) => m.position == RelativePosition.behind).toList();

                            return Positioned(
                              top: 8,
                              left: 10,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.black87,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: Colors.white24, width: 0.8),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (ahead.isNotEmpty) ...[
                                      const Icon(Icons.arrow_upward, size: 12, color: Color(0xFF3DDC97)),
                                      const SizedBox(width: 2),
                                      Text(
                                        '${ahead.length} Ahead (${ahead.first.formattedDistance})',
                                        style: const TextStyle(fontSize: 10, color: Color(0xFF3DDC97), fontWeight: FontWeight.bold),
                                      ),
                                    ],
                                    if (ahead.isNotEmpty && behind.isNotEmpty)
                                      const Padding(
                                        padding: EdgeInsets.symmetric(horizontal: 5),
                                        child: Text('•', style: TextStyle(color: Colors.white38, fontSize: 10)),
                                      ),
                                    if (behind.isNotEmpty) ...[
                                      const Icon(Icons.arrow_downward, size: 12, color: Color(0xFFFF6B2C)),
                                      const SizedBox(width: 2),
                                      Text(
                                        '${behind.length} Behind (${behind.first.formattedDistance})',
                                        style: const TextStyle(fontSize: 10, color: Color(0xFFFF6B2C), fontWeight: FontWeight.bold),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          },
                        ),

                      // Floating Map Action Controls (Fit All Convoy / Recenter Me)
                      Positioned(
                        bottom: 8,
                        right: 8,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (activeFirebaseRide != null)
                              GestureDetector(
                                onTap: () {
                                  final pts = <LatLng>[];
                                  if (widget.t.pos != null) pts.add(widget.t.pos!);
                                  for (final m
                                      in activeFirebaseRide.members.values) {
                                    pts.add(m.position);
                                  }
                                  widget.t.fitBounds(pts);
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 5),
                                  margin: const EdgeInsets.only(right: 6),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1E2530),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(color: Colors.white24),
                                  ),
                                  child: const Row(
                                    children: [
                                      Icon(Icons.zoom_out_map,
                                          size: 13, color: Colors.white),
                                      SizedBox(width: 4),
                                      Text('Fit Ride',
                                          style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white)),
                                    ],
                                  ),
                                ),
                              )
                            else if (widget.groupRide != null &&
                                widget.groupRide!.currentRide != null)
                              GestureDetector(
                                onTap: () {
                                  final allPoints = <LatLng>[];
                                  if (widget.t.pos != null) allPoints.add(widget.t.pos!);
                                  for (final m in widget.groupRide!.currentMetrics) {
                                    allPoints.add(m.member.position);
                                  }
                                  if (widget.groupRide!.currentRide!.destinationLocation != null) {
                                    allPoints.add(widget.groupRide!.currentRide!.destinationLocation!);
                                  }
                                  widget.t.fitBounds(allPoints);
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                  margin: const EdgeInsets.only(right: 6),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1E2530),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(color: Colors.white24),
                                  ),
                                  child: const Row(
                                    children: [
                                      Icon(Icons.zoom_out_map, size: 13, color: Colors.white),
                                      SizedBox(width: 4),
                                      Text('Fit Convoy', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Colors.white)),
                                    ],
                                  ),
                                ),
                              ),
                            GestureDetector(
                              onTap: () => widget.t.centerOnUser(zoom: 17),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                decoration: BoxDecoration(
                                  color: widget.t.autoCenterOnUser ? const Color(0xFF3DDC97) : const Color(0xFF1E2530),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: Colors.white24),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.my_location,
                                      size: 13,
                                      color: widget.t.autoCenterOnUser ? Colors.black : Colors.white,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      'Recenter',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: widget.t.autoCenterOnUser ? Colors.black : Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
                const SizedBox(height: 16),
                GyroPanel(g: widget.h.gyro),
                const SizedBox(height: 16),
                SimulationPanel(
                  detector: widget.crash,
                  onSimulateRidemateCrash: (widget.rideService == null ||
                          activeFirebaseRide == null)
                      ? null
                      : () {
                          widget.rideService!.simulateDemoRidemateCrash(
                            currentPos: widget.t.pos,
                          );
                        },
                ),
                if (widget.groupRide != null && widget.groupRide!.currentRide != null) ...[
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFE5323B),
                      side: const BorderSide(color: Color(0xFFE5323B)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.warning_amber_rounded, size: 18),
                    label: const Text('Simulate Bot Crash (Vikram) • Test Alert Popup'),
                    onPressed: () {
                      widget.groupRide!.simulateBotCrash();
                    },
                  ),
                ],
                const SizedBox(height: 20),
            GestureDetector(
              onLongPress: () => sendSosAlert(
                context: context,
                tracker: widget.t,
                contacts: widget.contacts,
                onSosTriggered: widget.onSosTriggered,
              ),
              child: Container(
                height: 76,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: kSos,
                  borderRadius: BorderRadius.circular(38),
                  boxShadow: [
                    BoxShadow(color: kSos.withValues(alpha: 0.4), blurRadius: 24)
                  ],
                ),
                child: const Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.sos, size: 32),
                  SizedBox(width: 10),
                  Text('HOLD FOR SOS',
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1)),
                ]),
              ),
            ),
          ],
        ),
        );
        },
      );
  }
}

// ───────────────────────── Helmet tab ─────────────────────────

class HelmetPage extends StatelessWidget {
  const HelmetPage({super.key, required this.h});
  final HelmetLink h;

  bool _likely(String n) {
    final s = n.toLowerCase();
    return s.contains('kavach') || s.contains('esp');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: h,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('My Helmet',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            const SizedBox(height: 16),
            Panel(
              child: SizedBox(
                width: double.infinity,
                child: Column(children: [
                  CircleAvatar(
                    radius: 36,
                    backgroundColor:
                        (h.connected ? kGood : Colors.white24).withValues(alpha: 0.2),
                    child: Icon(Icons.sports_motorsports,
                        size: 36, color: h.connected ? kGood : Colors.white54),
                  ),
                  const SizedBox(height: 12),
                  Text(
                      h.connecting
                          ? 'Connecting...'
                          : h.connected
                              ? 'Connected'
                              : 'Not connected',
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w700)),
                  Text(
                      h.connected
                          ? h.name
                          : 'Switch on your helmet and tap Scan',
                      style: const TextStyle(color: Colors.white54)),
                  const SizedBox(height: 14),
                  if (h.connected)
                    OutlinedButton.icon(
                        onPressed: h.disconnect,
                        icon: const Icon(Icons.link_off),
                        label: const Text('Disconnect'))
                  else
                    FilledButton.icon(
                        onPressed: h.scanning || h.connecting ? null : h.scan,
                        icon: h.scanning
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.bluetooth_searching),
                        label: Text(
                            h.scanning ? 'Scanning...' : 'Scan for helmet')),
                ]),
              ),
            ),
            StreamBuilder<BluetoothAdapterState>(
              stream: FlutterBluePlus.adapterState,
              builder: (context, s) =>
                  (s.data == null || s.data == BluetoothAdapterState.on)
                      ? const SizedBox.shrink()
                      : const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: Panel(
                              child: Row(children: [
                            Icon(Icons.bluetooth_disabled, color: kAccent),
                            SizedBox(width: 12),
                            Expanded(
                                child: Text(
                                    'Bluetooth is off. Turn it on to find your helmet.')),
                          ]))),
            ),
            if (!h.connected) ...[
              const SizedBox(height: 20),
              const Text('Nearby devices',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              if (h.results.isEmpty)
                const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(
                        child: Text('No devices yet',
                            style: TextStyle(color: Colors.white38)))),
              for (final r in h.results)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Panel(
                    pad:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Row(children: [
                      Icon(Icons.bluetooth,
                          color: _likely(r.device.platformName)
                              ? kAccent
                              : Colors.white54),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(r.device.platformName,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              Text(
                                  '${r.rssi} dBm${_likely(r.device.platformName) ? '  •  likely your helmet' : ''}',
                                  style: const TextStyle(
                                      color: Colors.white54, fontSize: 12)),
                            ]),
                      ),
                      TextButton(
                          onPressed:
                              h.connecting ? null : () => h.connect(r.device),
                          child: const Text('Connect')),
                    ]),
                  ),
                ),
            ],
          ],
        ),
      );
}


// ───────────────────────── SOS settings ─────────────────────────

/// Emergency numbers, saved on the phone.
class Contacts extends ChangeNotifier {
  static const _key = 'sos_numbers';
  static const _emergency112Key = 'sos_include_112';
  List<String> numbers = [];
  bool includeEmergency112 = false;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    numbers = p.getStringList(_key) ?? [];
    includeEmergency112 = p.getBool(_emergency112Key) ?? false;
    notifyListeners();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_key, numbers);
    notifyListeners();
  }

  Future<void> setIncludeEmergency112(bool value) async {
    includeEmergency112 = value;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_emergency112Key, value);
    notifyListeners();
  }

  Future<void> add(String n) {
    numbers = [...numbers, n];
    return _save();
  }

  Future<void> remove(String n) {
    numbers = numbers.where((x) => x != n).toList();
    return _save();
  }
}

class SosSettingsPage extends StatefulWidget {
  const SosSettingsPage({super.key, required this.contacts});
  final Contacts contacts;

  @override
  State<SosSettingsPage> createState() => _SosSettingsPageState();
}

class _SosSettingsPageState extends State<SosSettingsPage> {
  final _ctrl = TextEditingController();
  String? _err;

  Future<void> _add() async {
    final n = _ctrl.text.replaceAll(RegExp(r'[^0-9+]'), '');
    final c = widget.contacts;
    if (n.replaceAll('+', '').length < 7) {
      return setState(() => _err = 'Enter a valid phone number');
    }
    if (c.numbers.contains(n)) return setState(() => _err = 'Already added');
    if (c.numbers.length >= 3) {
      return setState(() => _err = 'Maximum 3 contacts');
    }
    await c.add(n);
    _ctrl.clear();
    setState(() => _err = null);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('SOS settings'), backgroundColor: kBg),
        body: ListenableBuilder(
          listenable: widget.contacts,
          builder: (context, _) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Panel(
                child: Text(
                    'When you hold the SOS button, the app texts your live location to all contacts and calls the first one. Add up to 3 numbers.',
                    style: TextStyle(color: Colors.white70)),
              ),
              const SizedBox(height: 12),
              Panel(
                pad: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Material(
                  type: MaterialType.transparency,
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: widget.contacts.includeEmergency112,
                    activeThumbColor: kSos,
                    onChanged: (v) =>
                        widget.contacts.setIncludeEmergency112(v),
                    title: const Text(
                      'Include Emergency Services (112)',
                      style:
                          TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Keep OFF during demos so real police/ambulance are not dialed',
                      style: TextStyle(fontSize: 12, color: Colors.white54),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: 'Emergency contact number',
                      errorText: _err,
                      filled: true,
                      fillColor: kCard,
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                    onPressed: _add,
                    icon: const Icon(Icons.add),
                    style: IconButton.styleFrom(minimumSize: const Size(56, 56))),
              ]),
              const SizedBox(height: 16),
              if (widget.contacts.numbers.isEmpty)
                const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(
                        child: Text('No contacts yet',
                            style: TextStyle(color: Colors.white38)))),
              for (var i = 0; i < widget.contacts.numbers.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Panel(
                    pad: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Row(children: [
                      const Icon(Icons.phone, color: kAccent),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(widget.contacts.numbers[i],
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              if (i == 0)
                                const Text('Called first',
                                    style: TextStyle(
                                        color: Colors.white54, fontSize: 12)),
                            ]),
                      ),
                      IconButton(
                          onPressed: () =>
                              widget.contacts.remove(widget.contacts.numbers[i]),
                          icon: const Icon(Icons.delete_outline)),
                    ]),
                  ),
                ),
            ],
          ),
        ),
      );
}