import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_kavach/crash_detector.dart';
import 'package:smart_kavach/ml_crash_classifier.dart';
import 'package:smart_kavach/simulation_panel.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: child),
        ),
      );

  group('SimulationPanel Widget Tests', () {
    late CrashDetector detector;

    setUp(() {
      detector = CrashDetector();
    });

    tearDown(() {
      detector.dispose();
    });

    testWidgets('renders telemetry header and collapsed by default',
        (tester) async {
      await tester.pumpWidget(wrap(SimulationPanel(detector: detector)));

      expect(find.text('Crash Simulator & Diagnostics'), findsOneWidget);
      expect(find.text('IDLE'), findsOneWidget);
      expect(find.text('ACCEL'), findsOneWidget);
      expect(find.text('GYRO'), findsOneWidget);
      expect(find.text('SPEED'), findsOneWidget);

      expect(find.text('SHOWCASE SCENARIOS'), findsNothing);
      expect(find.text('MANUAL SENSOR & ML TEST'), findsNothing);
    });

    testWidgets('expands to reveal showcase scenarios, sliders, and ML test',
        (tester) async {
      await tester.pumpWidget(
        wrap(SimulationPanel(
          detector: detector,
          onSimulateRidemateCrash: () {},
        )),
      );

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      expect(find.text('SHOWCASE SCENARIOS'), findsOneWidget);
      expect(find.text('Instant Crash Countdown (15s)'), findsOneWidget);
      expect(find.text('Crash Preset'), findsOneWidget);
      expect(find.text('Pothole'), findsOneWidget);
      expect(find.text('Dropped Phone'), findsOneWidget);
      expect(find.text('Crash Ridemate'), findsOneWidget);
      expect(find.text('MANUAL SENSOR & ML TEST'), findsOneWidget);
      expect(find.text('Test ML Model'), findsOneWidget);
      expect(find.text('Reset'), findsOneWidget);
    });

    testWidgets('Instant Crash Countdown triggers alert and ML severeCrash',
        (tester) async {
      await tester.pumpWidget(wrap(SimulationPanel(detector: detector)));

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Instant Crash Countdown (15s)'));
      await tester.tap(find.text('Instant Crash Countdown (15s)'));
      await tester.pump();

      expect(detector.state, CrashState.alertTriggered);
      expect(detector.lastMlPrediction, RideEventClass.severeCrash);
    });

    testWidgets('Pothole preset feeds spike, stays idle, and classifies pothole',
        (tester) async {
      await tester.pumpWidget(wrap(SimulationPanel(detector: detector)));

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Pothole'));
      await tester.tap(find.text('Pothole'));
      await tester.pump(const Duration(milliseconds: 100));

      expect(detector.state, CrashState.idle);
      expect(detector.lastAccelG, greaterThan(3.0));

      await tester.pump(const Duration(milliseconds: 400));
      expect(detector.state, CrashState.idle);
      expect(detector.lastMlPrediction, RideEventClass.pothole);
    });

    testWidgets(
        'Dropped phone preset feeds spike, stays idle, and classifies droppedPhone',
        (tester) async {
      await tester.pumpWidget(wrap(SimulationPanel(detector: detector)));

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Dropped Phone'));
      await tester.tap(find.text('Dropped Phone'));
      await tester.pump(const Duration(milliseconds: 100));

      expect(detector.state, CrashState.idle);
      expect(detector.lastAccelG, greaterThan(3.0));

      await tester.pump(const Duration(milliseconds: 400));
      expect(detector.state, CrashState.idle);
      expect(detector.lastMlPrediction, RideEventClass.droppedPhone);
    });

    testWidgets('Crash Ridemate invokes showcase callback', (tester) async {
      var ridemateCrashed = false;

      await tester.pumpWidget(
        wrap(SimulationPanel(
          detector: detector,
          onSimulateRidemateCrash: () => ridemateCrashed = true,
        )),
      );

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Crash Ridemate'));
      await tester.tap(find.text('Crash Ridemate'));
      await tester.pump();

      expect(ridemateCrashed, isTrue);
    });

    testWidgets('Test ML Model with default calm readings reports no crash',
        (tester) async {
      await tester.pumpWidget(wrap(SimulationPanel(detector: detector)));

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Test ML Model'));
      await tester.tap(find.text('Test ML Model'));
      await tester.pump();

      expect(detector.state, CrashState.idle);
      expect(detector.lastMlPrediction, isNotNull);
      expect(find.textContaining('No crash detected'), findsOneWidget);
    });

    testWidgets('Test ML Model triggers alert on high G-force and gyro sliders',
        (tester) async {
      await tester.pumpWidget(wrap(SimulationPanel(detector: detector)));

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      final sliders = find.byType(Slider);
      expect(sliders, findsNWidgets(3));
      await tester.ensureVisible(sliders.at(1));
      await tester.drag(sliders.at(1), const Offset(300, 0));
      await tester.ensureVisible(sliders.at(2));
      await tester.drag(sliders.at(2), const Offset(300, 0));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Test ML Model'));
      await tester.tap(find.text('Test ML Model'));
      await tester.pump();

      expect(detector.state, CrashState.alertTriggered);
      expect(detector.lastMlPrediction, RideEventClass.severeCrash);
    });

    testWidgets('Reset button clears detector and restores slider defaults',
        (tester) async {
      detector.feedGpsSpeed(90.0);

      await tester.pumpWidget(wrap(SimulationPanel(detector: detector)));

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Reset'));
      await tester.tap(find.text('Reset'));
      await tester.pump();

      expect(detector.state, CrashState.idle);
      expect(find.text('Speed: 60 km/h'), findsOneWidget);
      expect(find.text('Impact G: 1.00g'), findsOneWidget);
      expect(find.text('Gyro: 0°/s'), findsOneWidget);
    });
  });
}
