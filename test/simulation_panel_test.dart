import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_kavach/crash_detector.dart';
import 'package:smart_kavach/simulation_panel.dart';

void main() {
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
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SimulationPanel(detector: detector),
          ),
        ),
      );

      expect(find.text('Crash Simulator & Diagnostics'), findsOneWidget);
      expect(find.text('IDLE'), findsOneWidget);
      expect(find.text('ACCEL'), findsOneWidget);
      expect(find.text('GYRO'), findsOneWidget);
      expect(find.text('SPEED'), findsOneWidget);

      // Expanded controls should not be visible when collapsed
      expect(find.text('MANUAL SENSOR & ML TEST'), findsNothing);
    });

    testWidgets('expands when tapped to reveal sliders and ML test button',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SimulationPanel(detector: detector),
          ),
        ),
      );

      // Tap header to expand
      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      expect(find.text('MANUAL SENSOR & ML TEST'), findsOneWidget);
      expect(find.text('Speed: 60 km/h'), findsOneWidget);
      expect(find.text('Impact G: 1.00g'), findsOneWidget);
      expect(find.text('Gyro: 0°/s'), findsOneWidget);
      expect(find.text('Test ML Model'), findsOneWidget);
      expect(find.text('Reset'), findsOneWidget);
    });

    testWidgets('Test ML Model with default calm readings reports no crash',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SimulationPanel(detector: detector),
          ),
        ),
      );

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Test ML Model'));
      await tester.pump();

      expect(detector.state, CrashState.idle);
      expect(detector.lastMlPrediction, isNotNull);
      expect(find.text('No crash detected'), findsOneWidget);
    });

    testWidgets('Test ML Model triggers alert on high G-force and gyro readings',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SimulationPanel(detector: detector),
          ),
        ),
      );

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      // Drag Impact G slider (2nd slider) and Gyro slider (3rd slider) to high values
      final sliders = find.byType(Slider);
      expect(sliders, findsNWidgets(3));
      await tester.drag(sliders.at(1), const Offset(300, 0));
      await tester.drag(sliders.at(2), const Offset(300, 0));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Test ML Model'));
      await tester.pump();

      expect(detector.state, CrashState.alertTriggered);
      expect(find.textContaining('ML Prediction:'), findsOneWidget);
    });

    testWidgets('Reset button clears detector and restores slider defaults',
        (tester) async {
      detector.feedGpsSpeed(90.0);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SimulationPanel(detector: detector),
          ),
        ),
      );

      await tester.tap(find.text('Crash Simulator & Diagnostics'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Reset'));
      await tester.pump();

      expect(detector.state, CrashState.idle);
      expect(find.text('Speed: 60 km/h'), findsOneWidget);
      expect(find.text('Impact G: 1.00g'), findsOneWidget);
      expect(find.text('Gyro: 0°/s'), findsOneWidget);
    });
  });
}
