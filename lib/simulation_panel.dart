import 'dart:async';
import 'package:flutter/material.dart';
import 'crash_detector.dart';
import 'ml_crash_classifier.dart';

const kAccentOrange = Color(0xFFFF6B2C);
const kCardBg = Color(0xFF181D25);
const kGoodGreen = Color(0xFF3DDC97);
const kSosRed = Color(0xFFE5323B);

/// Interactive in-app simulator & showcase panel for demonstrating crash detection,
/// false-positive filtering, on-device ML classification, and ridemate SOS alerts
/// without needing an actual crash.
class SimulationPanel extends StatefulWidget {
  const SimulationPanel({
    super.key,
    required this.detector,
    this.onSimulateRidemateCrash,
  });

  final CrashDetector detector;
  final VoidCallback? onSimulateRidemateCrash;

  @override
  State<SimulationPanel> createState() => _SimulationPanelState();
}

class _SimulationPanelState extends State<SimulationPanel> {
  bool _isExpanded = false;
  bool _isSimulating = false;

  double _sliderSpeed = 60.0;
  double _sliderAccelG = 1.0;
  double _sliderGyro = 0.0;

  List<List<double>> _buildSyntheticWindow({
    required double initSpeed,
    required double finalSpeed,
    required double peakG,
    required double peakGyro,
    bool verticalOnly = false,
  }) {
    final samples = <List<double>>[];
    const gMs2 = 9.80665;
    // 18 samples cruising / pre-event
    for (var i = 0; i < 18; i++) {
      samples.add([0.2, -0.1, gMs2, 1.0, -1.0, 0.5, initSpeed]);
    }
    // 10 samples impact / event spike
    final peakMs2 = peakG * gMs2;
    for (var i = 0; i < 10; i++) {
      final scale = i < 5 ? 1.0 : 0.7;
      if (verticalOnly) {
        samples.add([0.5, 0.5, peakMs2 * scale, 1.5, 1.0, 1.5, initSpeed]);
      } else {
        final axisAcc = (peakMs2 * scale) / 1.732;
        final axisGyro = (peakGyro * scale) / 1.732;
        samples.add([
          axisAcc,
          -axisAcc,
          axisAcc,
          axisGyro,
          -axisGyro,
          axisGyro,
          (initSpeed + finalSpeed) / 2,
        ]);
      }
    }
    // 22 samples post-event
    for (var i = 0; i < 22; i++) {
      samples.add([0.1, 0.0, gMs2, 0.5, 0.5, 0.5, finalSpeed]);
    }
    return samples;
  }

  Future<void> _simulateSevereCrash() async {
    if (_isSimulating) return;
    setState(() => _isSimulating = true);

    final d = widget.detector;
    d.reset();
    d.isSimulationActive = true;

    // 1. Cruising at 70 km/h
    d.feedGpsSpeed(70.0, isSimulated: true);
    d.feedHelmetGyro(10.0, 5.0, 10.0);
    d.feedAccelerometer(0.0, 0.0, 9.81);
    await Future.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;

    // 2. Severe impact & tumble (~4.3g, ~269 deg/s)
    d.feedHelmetGyro(180.0, 160.0, 120.0);
    d.feedAccelerometer(20.0, 20.0, 32.0);
    await Future.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;

    // 3. Speed drops to 0 km/h + load full ML crash window
    d.feedGpsSpeed(0.0, isSimulated: true);
    d.loadSimulationWindow(_buildSyntheticWindow(
      initSpeed: 70.0,
      finalSpeed: 0.0,
      peakG: 4.5,
      peakGyro: 270.0,
    ));

    // 4. Wait for speed drop check window (2.1s)
    await Future.delayed(const Duration(milliseconds: 2100));
    if (!mounted) return;

    // 5. Rider motionless during stillness window (3.1s)
    d.feedHelmetGyro(1.0, 1.0, 1.0);
    d.feedAccelerometer(0.0, 0.0, 9.81);
    await Future.delayed(const Duration(milliseconds: 3100));

    d.isSimulationActive = false;
    if (mounted) {
      setState(() => _isSimulating = false);
    }
  }

  Future<void> _simulatePothole() async {
    if (_isSimulating) return;
    setState(() => _isSimulating = true);

    final d = widget.detector;
    d.reset();
    d.isSimulationActive = true;

    d.feedGpsSpeed(50.0, isSimulated: true);
    d.feedHelmetGyro(2.0, 1.0, 2.0);
    d.feedAccelerometer(1.0, 1.0, 35.0);
    await Future.delayed(const Duration(milliseconds: 350));

    d.feedAccelerometer(0.0, 0.0, 9.81);
    d.feedGpsSpeed(50.0, isSimulated: true);
    d.loadSimulationWindow(_buildSyntheticWindow(
      initSpeed: 50.0,
      finalSpeed: 50.0,
      peakG: 3.6,
      peakGyro: 3.0,
      verticalOnly: true,
    ));
    d.isSimulationActive = false;
    final cls = d.runMlInference();

    if (mounted) {
      setState(() => _isSimulating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Pothole simulated: Ignored by gyro filter • ML: ${_mlLabel(cls)}',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _simulateDroppedPhone() async {
    if (_isSimulating) return;
    setState(() => _isSimulating = true);

    final d = widget.detector;
    d.reset();
    d.isSimulationActive = true;

    d.feedGpsSpeed(0.0, isSimulated: true);
    d.feedHelmetGyro(0.0, 0.0, 0.0);
    d.feedAccelerometer(25.0, 20.0, 15.0);
    await Future.delayed(const Duration(milliseconds: 350));

    d.feedAccelerometer(0.0, 0.0, 9.81);
    d.loadSimulationWindow(_buildSyntheticWindow(
      initSpeed: 0.0,
      finalSpeed: 0.0,
      peakG: 3.7,
      peakGyro: 20.0,
    ));
    d.isSimulationActive = false;
    final cls = d.runMlInference();

    if (mounted) {
      setState(() => _isSimulating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Dropped phone simulated: Ignored (0 km/h) • ML: ${_mlLabel(cls)}',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  void _runManualMlTest() {
    final d = widget.detector;
    final isHarshMotion = _sliderAccelG >= CrashDetector.kImpactG &&
        _sliderGyro >= CrashDetector.kGyroSpikeDegPerSec;
    final finalSpeed = isHarshMotion ? 0.0 : _sliderSpeed;

    d.isSimulationActive = true;
    d.feedGpsSpeed(_sliderSpeed, isSimulated: true);
    d.feedAccelerometer(0, 0, _sliderAccelG * 9.80665);
    d.feedHelmetGyro(0, 0, _sliderGyro);
    d.loadSimulationWindow(_buildSyntheticWindow(
      initSpeed: _sliderSpeed,
      finalSpeed: finalSpeed,
      peakG: _sliderAccelG,
      peakGyro: _sliderGyro,
      verticalOnly: _sliderGyro < 15.0,
    ));
    d.isSimulationActive = false;
    final pred = d.runMlInference();

    if (pred == RideEventClass.severeCrash || isHarshMotion) {
      d.triggerSimulatedAlert();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No crash detected (ML: ${_mlLabel(pred)})'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  String _mlLabel(RideEventClass c) {
    switch (c) {
      case RideEventClass.normalRiding:
        return 'Normal Riding';
      case RideEventClass.pothole:
        return 'Pothole';
      case RideEventClass.droppedPhone:
        return 'Dropped Phone';
      case RideEventClass.severeCrash:
        return 'Severe Crash';
    }
  }

  Color _stateColor(CrashState s) {
    switch (s) {
      case CrashState.idle:
        return Colors.white54;
      case CrashState.impactSeen:
        return kAccentOrange;
      case CrashState.confirming:
        return Colors.amber;
      case CrashState.alertTriggered:
        return kSosRed;
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.detector;

    return ListenableBuilder(
      listenable: d,
      builder: (context, _) => Material(
        color: kCardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: d.state == CrashState.idle
                ? Colors.white10
                : _stateColor(d.state).withValues(alpha: 0.6),
            width: 1.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            // Header Row (Clickable to expand/collapse)
            InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => setState(() => _isExpanded = !_isExpanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 14.0, vertical: 14.0),
                child: Row(
                  children: [
                    const Icon(Icons.science_outlined,
                        color: kAccentOrange, size: 20),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Crash Simulator & Diagnostics',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: _stateColor(d.state).withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        d.state.name.toUpperCase(),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: _stateColor(d.state),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _isExpanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      color: Colors.white54,
                      size: 20,
                    ),
                  ],
                ),
              ),
            ),

            // Live Telemetry Bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12.0),
              child: Row(
                children: [
                  Expanded(
                    child: _telemetryItem(
                        'ACCEL', '${d.lastAccelG.toStringAsFixed(2)}g'),
                  ),
                  Expanded(
                    child: _telemetryItem(
                        'GYRO', '${d.lastGyroMag.toStringAsFixed(0)}°/s'),
                  ),
                  Expanded(
                    child: _telemetryItem(
                        'SPEED', '${d.currentSpeedKmh.toStringAsFixed(0)} km/h'),
                  ),
                  Expanded(
                    child: _telemetryItem(
                      'COOLDOWN',
                      d.isCoolingDown ? 'ACTIVE' : 'OFF',
                      color: d.isCoolingDown ? Colors.amber : kGoodGreen,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Expanded Controls
            if (_isExpanded) ...[
              const Divider(color: Colors.white10, height: 1),
              Padding(
                padding: const EdgeInsets.all(14.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'SHOWCASE SCENARIOS',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white54,
                        letterSpacing: 1,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () {
                          d.loadSimulationWindow(_buildSyntheticWindow(
                            initSpeed: 70.0,
                            finalSpeed: 0.0,
                            peakG: 4.5,
                            peakGyro: 270.0,
                          ));
                          d.triggerSimulatedAlert();
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: kAccentOrange,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                        icon: const Icon(Icons.notifications_active, size: 18),
                        label: const Text(
                          'Instant Crash Countdown (15s)',
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed:
                                _isSimulating ? null : _simulateSevereCrash,
                            style: FilledButton.styleFrom(
                              backgroundColor: kSosRed,
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            icon: const Icon(Icons.car_crash, size: 16),
                            label: Text(
                              _isSimulating ? 'Running...' : 'Crash Preset',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _isSimulating ? null : _simulatePothole,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            icon: const Icon(Icons.waves, size: 16),
                            label: const Text('Pothole',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed:
                                _isSimulating ? null : _simulateDroppedPhone,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            icon: const Icon(Icons.phone_android, size: 16),
                            label: const Text('Dropped Phone',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12)),
                          ),
                        ),
                        if (widget.onSimulateRidemateCrash != null) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: widget.onSimulateRidemateCrash,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: kSosRed,
                                side: const BorderSide(color: kSosRed),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 10),
                              ),
                              icon: const Icon(Icons.group_off, size: 16),
                              label: const Text('Crash Ridemate',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12)),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (d.lastMlPrediction != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.psychology_outlined,
                                    size: 16, color: kAccentOrange),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'ML Prediction: ${_mlLabel(d.lastMlPrediction!)} (${((d.lastMlConfidence ?? 1.0) * 100).toStringAsFixed(0)}%)',
                                    style: const TextStyle(
                                        fontSize: 12,
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700),
                                  ),
                                ),
                              ],
                            ),
                            if (d.lastMlProbabilities != null) ...[
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                children: d.lastMlProbabilities!.entries
                                    .map((e) => Text(
                                          '${_mlLabel(e.key)}: ${(e.value * 100).toStringAsFixed(0)}%',
                                          style: const TextStyle(
                                              fontSize: 11,
                                              color: Colors.white60),
                                        ))
                                    .toList(),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),

                    const Text(
                      'MANUAL SENSOR & ML TEST',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white54,
                        letterSpacing: 1,
                      ),
                    ),
                    const SizedBox(height: 4),

                    _sliderControl(
                      label: 'Speed: ${_sliderSpeed.toStringAsFixed(0)} km/h',
                      value: _sliderSpeed,
                      min: 0,
                      max: 140,
                      onChanged: (v) {
                        setState(() => _sliderSpeed = v);
                        d.feedGpsSpeed(v, isSimulated: true);
                      },
                    ),
                    _sliderControl(
                      label: 'Impact G: ${_sliderAccelG.toStringAsFixed(2)}g',
                      value: _sliderAccelG,
                      min: 0.5,
                      max: 8.0,
                      onChanged: (v) {
                        setState(() => _sliderAccelG = v);
                        d.feedAccelerometer(0, 0, v * 9.80665);
                      },
                    ),
                    _sliderControl(
                      label: 'Gyro: ${_sliderGyro.toStringAsFixed(0)}°/s',
                      value: _sliderGyro,
                      min: 0,
                      max: 500,
                      onChanged: (v) {
                        setState(() => _sliderGyro = v);
                        d.feedHelmetGyro(0, 0, v);
                      },
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _runManualMlTest,
                            style: FilledButton.styleFrom(
                              backgroundColor: kGoodGreen,
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            icon: const Icon(Icons.psychology, size: 18),
                            label: const Text(
                              'Test ML Model',
                              style: TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton.icon(
                          onPressed: () {
                            d.reset();
                            setState(() {
                              _sliderSpeed = 60;
                              _sliderAccelG = 1.0;
                              _sliderGyro = 0;
                            });
                          },
                          icon: const Icon(Icons.refresh, size: 18),
                          label: const Text('Reset',
                              style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _telemetryItem(String label, String value, {Color? color}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            maxLines: 1,
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: Colors.white38,
            ),
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            maxLines: 1,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: color ?? Colors.white,
            ),
          ),
        ),
      ],
    );
  }

  Widget _sliderControl({
    required String label,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: const TextStyle(fontSize: 12, color: Colors.white70)),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
          ),
          child: Slider(
            value: value,
            min: min,
            max: max,
            activeColor: kAccentOrange,
            inactiveColor: Colors.white12,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}
