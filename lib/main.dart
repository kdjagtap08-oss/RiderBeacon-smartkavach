import 'dart:async';
import 'gyro.dart';
import 'pages/group_ride_page.dart';
import 'services/ride_service.dart';
import 'package:another_telephony/telephony.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_phone_direct_caller/flutter_phone_direct_caller.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      try {
        map.move(pos!, 17);
      } catch (_) {}
    });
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
      await d.connect(license: License.free, timeout: const Duration(seconds: 10));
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
  final rideService = RideService();
  int tab = 0;

  @override
  void initState() {
    super.initState();
    tracker.start();
    tracker.addListener(_syncLocation);
    contacts.load();
  }

  void _syncLocation() {
    final pos = tracker.pos;
    if (pos != null) {
      rideService.updateLocation(pos);
    }
  }

  @override
  void dispose() {
    tracker.removeListener(_syncLocation);
    tracker.dispose();
    helmet.dispose();
    contacts.dispose();
    rideService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: IndexedStack(index: tab, children: [
            HomePage(
                t: tracker,
                h: helmet,
                contacts: contacts,
                openHelmet: () => setState(() => tab = 1)),
            HelmetPage(h: helmet),
            ListenableBuilder(
              listenable: tracker,
              builder: (context, _) => GroupRidePage(
                rideService: rideService,
                currentPos: tracker.pos,
              ),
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
          ],
        ),
      );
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

// ───────────────────────── Ride tab ─────────────────────────

class HomePage extends StatelessWidget {
  const HomePage(
      {super.key,
      required this.t,
      required this.h,
      required this.contacts,
      required this.openHelmet});
  final Tracker t;
  final HelmetLink h;
  final Contacts contacts;
  final VoidCallback openHelmet;

  /// Manual SOS: 1) get location, 2) SMS all contacts, 3) call first contact.
  Future<void> _sos(BuildContext c) async {
    HapticFeedback.heavyImpact();
    final msg = ScaffoldMessenger.of(c);
    if (contacts.numbers.isEmpty) {
      msg.showSnackBar(const SnackBar(
          content: Text('Add an emergency contact in SOS settings first')));
      return;
    }

    // 1) Location: last GPS fix, or try to get a fresh one.
    LatLng? here = t.pos;
    if (here == null) {
      try {
        final p = await Geolocator.getCurrentPosition(
            locationSettings:
                const LocationSettings(timeLimit: Duration(seconds: 8)));
        here = LatLng(p.latitude, p.longitude);
      } catch (_) {}
    }
        final where = here == null
        ? 'Location unavailable.'
        : 'My location: ${here.latitude.toStringAsFixed(5)}, ${here.longitude.toStringAsFixed(5)}';
    final text = 'SOS! I need help. $where';

    // 2) SMS to every contact (sent silently, no messaging app opens).
    final sms = Telephony.instance;
    if (await sms.requestSmsPermissions ?? false) {
      for (final n in contacts.numbers) {
        try {
          await sms.sendSms(to: n, message: text);
        } catch (_) {}
      }
      msg.showSnackBar(SnackBar(
          content: Text('SOS sent to ${contacts.numbers.length} contact(s)')));
    } else {
      msg.showSnackBar(
          const SnackBar(content: Text('SMS permission denied, calling only')));
    }

    // 3) Call the first contact.
    await FlutterPhoneDirectCaller.callNumber(contacts.numbers.first);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([t, h, contacts]),
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(children: [
              const Text('SmartKavach',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: openHelmet,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                      color: kCard, borderRadius: BorderRadius.circular(20)),
                  child: Row(children: [
                    Icon(Icons.circle,
                        size: 10, color: h.connected ? kGood : Colors.white38),
                    const SizedBox(width: 8),
                    Text(h.connected ? 'Helmet connected' : 'Connect helmet',
                        style: const TextStyle(fontSize: 13)),
                  ]),
                ),
              ),
              const SizedBox(width: 8),
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => SosSettingsPage(contacts: contacts))),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                      color: kCard, borderRadius: BorderRadius.circular(20)),
                  child: const Row(children: [
                    Icon(Icons.settings, size: 14, color: kAccent),
                    SizedBox(width: 8),
                    Text('SOS settings', style: TextStyle(fontSize: 13)),
                  ]),
                ),
              ),
            ]),
            const SizedBox(height: 16),
            Panel(
              child: Column(children: [
                SizedBox(
                  width: 210,
                  height: 210,
                  child: Stack(alignment: Alignment.center, children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: (t.speed / 120).clamp(0.0, 1.0),
                        strokeWidth: 14,
                        strokeCap: StrokeCap.round,
                        backgroundColor: Colors.white10,
                        color: kAccent,
                      ),
                    ),
                    Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(t.speed.toStringAsFixed(0),
                          style: const TextStyle(
                              fontSize: 68, fontWeight: FontWeight.w800)),
                      const Text('km/h',
                          style: TextStyle(color: Colors.white54)),
                    ]),
                  ]),
                ),
                const SizedBox(height: 12),
                Text(
                  t.error ??
                      (t.pos == null
                          ? 'Waiting for GPS...'
                          : '${t.pos!.latitude.toStringAsFixed(5)}, ${t.pos!.longitude.toStringAsFixed(5)}'),
                  style: const TextStyle(color: Colors.white54, fontSize: 13),
                ),
              ]),
            ),
            const SizedBox(height: 16),
            Panel(
              pad: EdgeInsets.zero,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: SizedBox(
                  height: 200,
                  child: FlutterMap(
                    mapController: t.map,
                    options: const MapOptions(
                        initialCenter: LatLng(20.5937, 78.9629),
                        initialZoom: 4),
                    children: [
                      TileLayer(
                        urlTemplate:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                        userAgentPackageName: 'com.example.smartkavach',
                      ),
                      if (t.pos != null)
                        MarkerLayer(markers: [
                          Marker(
                              point: t.pos!,
                              width: 40,
                              height: 40,
                              child: const Icon(Icons.navigation,
                                  color: kAccent, size: 36)),
                        ]),
                    ],
                  ),
                ),
              ),
            ),
                const SizedBox(height: 16),
                GyroPanel(g: h.gyro),
                const SizedBox(height: 20),
            GestureDetector(
              onLongPress: () => _sos(context),
              child: Container(
                height: 76,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: kSos,
                  borderRadius: BorderRadius.circular(38),
                  boxShadow: [
                    BoxShadow(color: kSos.withOpacity(0.4), blurRadius: 24)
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
                        (h.connected ? kGood : Colors.white24).withOpacity(0.2),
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
  List<String> numbers = [];

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    numbers = p.getStringList(_key) ?? [];
    notifyListeners();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_key, numbers);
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