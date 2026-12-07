import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_kavach/auth_service.dart';
import 'package:smart_kavach/crash_countdown_dialog.dart';
import 'package:smart_kavach/crash_detector.dart';
import 'package:smart_kavach/incident_feedback_sheet.dart';
import 'package:smart_kavach/incident_log_sheet.dart';
import 'package:smart_kavach/main.dart';
import 'package:smart_kavach/models/ride.dart';
import 'package:smart_kavach/pages/account_page.dart';
import 'package:smart_kavach/pages/auth_onboarding_page.dart';
import 'package:smart_kavach/pages/group_ride_page.dart';
import 'package:smart_kavach/services/ride_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Account Registration & RideMember Phone Schema Tests', () {
    late SharedPreferences prefs;
    late AuthService authService;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      authService = AuthService(prefs: prefs);
      await authService.init();
    });

    tearDown(() {
      authService.dispose();
    });

    test('registerWithPhoneAndPassword persists account & phone across restarts',
        () async {
      expect(authService.hasRegisteredAccount, isFalse);

      final user = await authService.registerWithPhoneAndPassword(
        name: 'Parth Kaushal',
        phoneNumber: '+91 98765-43210',
        password: 'password123',
      );

      expect(user.displayName, equals('Parth Kaushal'));
      expect(user.phoneNumber, equals('+919876543210'));
      expect(user.isGuest, isFalse);
      expect(authService.hasRegisteredAccount, isTrue);

      // Re-initialize from SharedPreferences
      final restoredService = AuthService(prefs: prefs);
      final restored = await restoredService.init();
      expect(restoredService.hasRegisteredAccount, isTrue);
      expect(restored.displayName, equals('Parth Kaushal'));
      expect(restored.phoneNumber, equals('+919876543210'));
      restoredService.dispose();
    });

    test('signInWithPhoneAndPassword validates password and signs back in',
        () async {
      await authService.registerWithPhoneAndPassword(
        name: 'Parth',
        phoneNumber: '9876543210',
        password: 'secret99',
      );
      await authService.signOut();
      expect(authService.hasRegisteredAccount, isFalse);

      await expectLater(
        () => authService.signInWithPhoneAndPassword(
          phoneNumber: '9876543210',
          password: 'wrong',
        ),
        throwsException,
      );

      final signedIn = await authService.signInWithPhoneAndPassword(
        phoneNumber: '9876543210',
        password: 'secret99',
      );
      expect(signedIn.displayName, equals('Parth'));
      expect(signedIn.phoneNumber, equals('9876543210'));
      expect(authService.hasRegisteredAccount, isTrue);
    });

    test('RideMember serializes and deserializes phone number cleanly', () {
      final member = RideMember(
        id: 'u1',
        name: 'Vikram',
        role: 'leader',
        lat: 19.076,
        lng: 72.877,
        sourceLat: 19.076,
        sourceLng: 72.877,
        destLat: 19.090,
        destLng: 72.890,
        status: RiderStatus.riding,
        updatedAt: 1700000000000,
        destName: 'Hilltop',
        phone: '+919876543210',
      );

      final map = member.toMap();
      expect(map['phone'], equals('+919876543210'));

      final parsed = RideMember.fromMap('u1', map);
      expect(parsed.phone, equals('+919876543210'));
    });

    testWidgets('AuthOnboardingPage registers a new user via UI',
        (tester) async {
      UserProfile? registered;

      await tester.pumpWidget(
        MaterialApp(
          home: AuthOnboardingPage(
            authService: authService,
            onAuthenticated: (u) => registered = u,
          ),
        ),
      );

      await tester.enterText(find.byType(TextField).at(0), 'Aarav');
      await tester.enterText(find.byType(TextField).at(1), '+919988776655');
      await tester.enterText(find.byType(TextField).at(2), 'rideSafe123');
      await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'Create Account'));
      await tester.tap(find.widgetWithText(FilledButton, 'Create Account'));
      await tester.pumpAndSettle();

      expect(registered, isNotNull);
      expect(registered!.displayName, equals('Aarav'));
      expect(registered!.phoneNumber, equals('+919988776655'));
    });
  });

  group('Ride Tab Active Ride & Ridemate Actions Tests', () {
    testWidgets(
        'HomePage displays active ride, ridemates, and Focus/Directions/Call buttons',
        (tester) async {
      final tracker = Tracker();
      final helmet = HelmetLink();
      final contacts = Contacts();
      final crash = CrashDetector();
      final rideService = RideService();

      rideService.startDemoRide(
        riderName: 'Parth',
        phone: '+919000000000',
        currentPos: const LatLng(19.0760, 72.8777),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomePage(
              t: tracker,
              h: helmet,
              contacts: contacts,
              crash: crash,
              rideService: rideService,
              openHelmet: () {},
            ),
          ),
        ),
      );

      expect(find.text('Showcase Convoy Ride'), findsOneWidget);
      expect(find.text('Parth (You)'), findsOneWidget);
      expect(find.text('Vikram (Demo)'), findsAtLeastNWidgets(1));
      expect(find.text('Rohan (Demo)'), findsAtLeastNWidgets(1));

      // Focus, Directions, and Call buttons are rendered for ridemates
      expect(find.byTooltip('Focus on Vikram (Demo)'), findsOneWidget);
      expect(find.byTooltip('Directions to Vikram (Demo)'), findsOneWidget);
      expect(find.byTooltip('Call Vikram (Demo)'), findsOneWidget);

      // Tapping Focus updates Tracker autoCenterOnUser & shows snackbar
      await tester.tap(find.byTooltip('Focus on Vikram (Demo)'));
      await tester.pump();
      expect(tracker.autoCenterOnUser, isFalse);
      expect(find.text('Focused map on Vikram (Demo)'), findsOneWidget);

      // Crash Ridemate button exists while in an active ride
      await tester.ensureVisible(find.text('Crash Simulator & Diagnostics'));
      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();
      expect(find.text('Crash Ridemate'), findsOneWidget);

      tracker.dispose();
      helmet.dispose();
      contacts.dispose();
      crash.dispose();
      rideService.dispose();
    });

    testWidgets(
        'Crash Ridemate is hidden and refused when NOT in a group ride',
        (tester) async {
      final tracker = Tracker();
      final helmet = HelmetLink();
      final contacts = Contacts();
      final crash = CrashDetector();
      final rideService = RideService();

      expect(rideService.simulateDemoRidemateCrash(), isFalse);
      expect(rideService.activeRide, isNull);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomePage(
              t: tracker,
              h: helmet,
              contacts: contacts,
              crash: crash,
              rideService: rideService,
              openHelmet: () {},
            ),
          ),
        ),
      );

      await tester.ensureVisible(find.text('Crash Simulator & Diagnostics'));
      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();
      expect(find.text('Crash Ridemate'), findsNothing);

      tracker.dispose();
      helmet.dispose();
      contacts.dispose();
      crash.dispose();
      rideService.dispose();
    });
  });

  group('AccountPage, GroupRidePage & Narrow Viewport Overflow Sweep', () {
    testWidgets('AccountPage updates rider details and syncs to active RideService',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final authService = AuthService(prefs: prefs);
      await authService.init();
      await authService.registerWithPhoneAndPassword(
        name: 'Parth',
        phoneNumber: '+919876543210',
        password: 'password123',
      );

      final rideService = RideService();
      rideService.startDemoRide(
        riderName: 'Parth',
        phone: '+919876543210',
        currentPos: const LatLng(19.0760, 72.8777),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AccountPage(
            authService: authService,
            rideService: rideService,
          ),
        ),
      );

      await tester.enterText(find.byType(TextField).at(0), 'Parth Kaushal');
      await tester.enterText(find.byType(TextField).at(1), '+91 91234 56789');
      await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'Save Account Details'));
      await tester.tap(find.widgetWithText(FilledButton, 'Save Account Details'));
      await tester.pumpAndSettle();

      expect(authService.currentUser?.displayName, equals('Parth Kaushal'));
      expect(authService.currentUser?.phoneNumber, equals('+919123456789'));
      final me = rideService.activeRide!.members[rideService.currentMemberId]!;
      expect(me.name, equals('Parth Kaushal'));
      expect(me.phone, equals('+919123456789'));

      rideService.dispose();
      authService.dispose();
    });

    testWidgets(
        'GroupRidePage Create screen has simulated ridemates toggle and Active Ride has Fit Ride & WhatsApp Share',
        (tester) async {
      final rideService = RideService();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GroupRidePage(
              rideService: rideService,
              currentPos: const LatLng(19.0760, 72.8777),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Create a Ride'));
      await tester.pumpAndSettle();
      expect(find.text('Add test / simulated ridemates'), findsOneWidget);

      // Start demo convoy to inspect active ride HUD controls
      rideService.startDemoRide(
        riderName: 'Parth',
        currentPos: const LatLng(19.0760, 72.8777),
      );
      await tester.pumpAndSettle();

      expect(find.text('WhatsApp'), findsOneWidget);
      expect(find.text('Share Link'), findsOneWidget);
      expect(find.byTooltip('Fit entire group ride'), findsOneWidget);
      expect(find.byTooltip('Focus on Vikram (Demo)'), findsOneWidget);

      await tester.ensureVisible(find.byTooltip('Focus on Vikram (Demo)'));
      await tester.tap(find.byTooltip('Focus on Vikram (Demo)'));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Focused on Vikram (Demo)'), findsOneWidget);

      rideService.dispose();
    });

    testWidgets(
        'No RenderFlex overflow across screens on narrow 320x568 viewport',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final authService = AuthService(prefs: prefs);
      await authService.init();
      await authService.registerWithPhoneAndPassword(
        name: 'Very Long Rider Name For Narrow Screen Check',
        phoneNumber: '+919988776655',
        password: 'password123',
      );

      final tracker = Tracker();
      final helmet = HelmetLink();
      final contacts = Contacts();
      final crash = CrashDetector();
      final rideService = RideService();
      rideService.startDemoRide(
        riderName: 'Very Long Rider Name',
        phone: '+919988776655',
        currentPos: const LatLng(19.0760, 72.8777),
      );

      // 1. AuthOnboardingPage
      await tester.pumpWidget(
        MaterialApp(
          home: AuthOnboardingPage(
            authService: authService,
            onAuthenticated: (_) {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);

      // 2. HomePage (Ride tab with active ride & expanded simulation scenarios)
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomePage(
              t: tracker,
              h: helmet,
              contacts: contacts,
              crash: crash,
              auth: authService,
              rideService: rideService,
              openHelmet: () {},
              openGroup: () {},
              openAccount: () {},
            ),
          ),
        ),
      );
      await tester.ensureVisible(find.text('Crash Simulator & Diagnostics'));
      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 3. GroupRidePage Active Ride
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GroupRidePage(
              rideService: rideService,
              currentPos: const LatLng(19.0760, 72.8777),
              authService: authService,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 4. AccountPage
      await tester.pumpWidget(
        MaterialApp(
          home: AccountPage(
            authService: authService,
            rideService: rideService,
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 5. SosSettingsPage
      await tester.pumpWidget(
        MaterialApp(
          home: SosSettingsPage(contacts: contacts),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // 6. GroupRidePage Create Ride & Join Ride modes
      rideService.clearDemoRidemates();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GroupRidePage(
              rideService: rideService,
              currentPos: const LatLng(19.0760, 72.8777),
              authService: authService,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Create a Ride'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join a Ride'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 7. IncidentLogSheet, IncidentFeedbackSheet, and CrashCountdownDialog
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: IncidentLogSheet()),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: IncidentFeedbackSheet(
                onFeedbackSelected: (_) {},
                onSendReassuranceText: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MaterialApp(
          home: CrashCountdownDialog(
            onCancel: () {},
            onTimeout: () {},
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Drain any pending timers/http retries from RoutingService/CrashCountdownDialog
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));

      tracker.dispose();
      helmet.dispose();
      contacts.dispose();
      crash.dispose();
      rideService.dispose();
      authService.dispose();
    });
  });
}
