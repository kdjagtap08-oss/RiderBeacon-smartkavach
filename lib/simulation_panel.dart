import 'dart:async';
import 'package:flutter/material.dart';
import 'crash_detector.dart';
import 'ml_crash_classifier.dart';

const kAccentOrange = Color(0xFFFF6B2C);
const kCardBg = Color(0xFF181D25);
const kGoodGreen = Color(0xFF3DDC97);
const kSosRed = Color(0xFFE5323B);

/// Interactive in-app simulator panel for testing crash scenarios,
/// adjusting sensor thresholds, and validating false-positive filters.
class SimulationPanel extends StatefulWidget {
  const SimulationPanel({super.key, required this.detector});

  final CrashDetector detector;

  @override
  State<SimulationPanel> createState() => _SimulationPanelState();
}

class _SimulationPanelState extends State<SimulationPanel> {
  bool _isExpanded = false;

  double _sliderSpeed = 60.0;
  double _sliderAccelG = 1.0;
  double _sliderGyro = 0.0;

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
      builder: (context, _) => Container(
        decoration: BoxDecoration(
          color: kCardBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: d.state == CrashState.idle
                ? Colors.white10
                : _stateColor(d.state).withValues(alpha: 0.6),
            width: 1.5,
          ),
        ),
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
                    // Engine State Badge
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
              padding: const EdgeInsets.symmetric(horizontal: 16.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _telemetryItem('ACCEL', '${d.lastAccelG.toStringAsFixed(2)}g'),
                  _telemetryItem(
                      'GYRO', '${d.lastGyroMag.toStringAsFixed(0)}°/s'),
                  _telemetryItem(
                      'SPEED', '${d.currentSpeedKmh.toStringAsFixed(0)} km/h'),
                  _telemetryItem(
                    'COOLDOWN',
                    d.isCoolingDown ? 'ACTIVE' : 'OFF',
                    color: d.isCoolingDown ? Colors.amber : kGoodGreen,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Expanded Controls
            if (_isExpanded) ...[
              const Divider(color: Colors.white10, height: 1),
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Text(
                        'Fuses phone GPS speed, impact G-force, and helmet rotation to detect crashes, then verifies with the on-device ML model.',
                        style: TextStyle(fontSize: 12, color: Colors.white70),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (d.lastMlPrediction != null) ...[
                      const SizedBox(height: 10),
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
                    const SizedBox(height: 16),

                    const Text(
                      'MANUAL SENSOR & ML TEST',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Colors.white54,
                        letterSpacing: 1,
                      ),
                    ),
                    const SizedBox(height: 8),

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
                            onPressed: () {
                              d.feedGpsSpeed(_sliderSpeed, isSimulated: true);
                              d.feedAccelerometer(
                                  0, 0, _sliderAccelG * 9.80665);
                              d.feedHelmetGyro(0, 0, _sliderGyro);
                              d.runMlInference();

                              final isHarsh = d.lastMlPrediction ==
                                      RideEventClass.severeCrash ||
                                  (_sliderAccelG >= CrashDetector.kImpactG &&
                                      _sliderGyro >=
                                          CrashDetector.kGyroSpikeDegPerSec);

                              if (isHarsh) {
                                d.triggerSimulatedAlert();
                              } else {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('No crash detected'),
                                    duration: Duration(seconds: 2),
                                  ),
                                );
                              }
                            },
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
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: Colors.white38,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: color ?? Colors.white,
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
