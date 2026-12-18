import 'dart:math';

import 'package:flight_time/movella_dot/dot_recording.dart';

/// Measurement range of the gyroscope of the Movella DOT, deg/s
const dotGyroscopeRangeDps = 2000.0;

///
/// Why a measurement of angular velocity is considered as saturated. When any
/// of these is true, the peak and the number of turns are underestimated.
class DotSaturation {
  /// The sensor counted clipping gyroscope samples (any axis)
  final bool hasClipCount;

  /// The out of range bit of the status is raised for the analyzed axis
  final bool hasStatusFlag;

  /// The raw signal stays at the limit of the range on consecutive samples
  final bool hasPlateau;

  const DotSaturation({
    required this.hasClipCount,
    required this.hasStatusFlag,
    required this.hasPlateau,
  });

  bool get isSaturated => hasClipCount || hasStatusFlag || hasPlateau;
}

///
/// Detect the saturation of the gyroscope on [axis] between [fromUs] and
/// [toUs] (sensor time, whole recording by default). This is always done on
/// the raw signal, never on a filtered one. For [DotAxis.norm], the three
/// axes are checked individually as the range applies to each axis.
DotSaturation detectSaturation(
  DotRecording recording,
  DotAxis axis, {
  int? fromUs,
  int? toUs,
  double plateauThresholdDps = 1990,
  int plateauMinSamples = 2,
}) {
  final axes =
      axis == DotAxis.norm ? [DotAxis.x, DotAxis.y, DotAxis.z] : [axis];

  var hasClipCount = false;
  var hasStatusFlag = false;
  var hasPlateau = false;
  final runs = List.filled(axes.length, 0);

  for (var i = 0; i < recording.length; i++) {
    final t = recording.timesUs[i];
    if ((fromUs != null && t < fromUs) || (toUs != null && t > toUs)) {
      runs.fillRange(0, runs.length, 0);
      continue;
    }

    final sample = recording.samples[i];
    if (sample.gyrClipCount > 0) hasClipCount = true;
    if (sample.status & axis.gyrClipMask != 0) hasStatusFlag = true;
    for (var k = 0; k < axes.length; k++) {
      final isAtLimit =
          sample.angularVelocity(axes[k]).abs() >= plateauThresholdDps;
      runs[k] = isAtLimit ? runs[k] + 1 : 0;
      if (runs[k] >= plateauMinSamples) hasPlateau = true;
    }
  }

  return DotSaturation(
      hasClipCount: hasClipCount,
      hasStatusFlag: hasStatusFlag,
      hasPlateau: hasPlateau);
}

///
/// The sample with the largest absolute value.
class DotPeak {
  final int index;
  final int timeUs;

  /// Signed value, deg/s
  final double valueDps;

  const DotPeak(
      {required this.index, required this.timeUs, required this.valueDps});

  double get absoluteDps => valueDps.abs();
  double get turnsPerSecond => absoluteDps / 360.0;
}

///
/// Find the peak of absolute value of [signal] between [fromUs] and [toUs].
/// Returns null if there is no sample in the interval.
DotPeak? findPeak(List<double> signal, List<int> timesUs,
    {int? fromUs, int? toUs}) {
  DotPeak? peak;
  for (var i = 0; i < signal.length; i++) {
    final t = timesUs[i];
    if ((fromUs != null && t < fromUs) || (toUs != null && t > toUs)) continue;
    if (peak == null || signal[i].abs() > peak.absoluteDps) {
      peak = DotPeak(index: i, timeUs: t, valueDps: signal[i]);
    }
  }
  return peak;
}

///
/// Linear interpolation of [signal] at [timeUs]. The value is held constant
/// outside of the recording.
double interpolate(List<double> signal, List<int> timesUs, int timeUs) {
  if (signal.isEmpty) throw ArgumentError('Signal is empty');
  if (timeUs <= timesUs.first) return signal.first;
  if (timeUs >= timesUs.last) return signal.last;

  // Binary search of the first sample after timeUs
  var low = 0;
  var high = timesUs.length - 1;
  while (high - low > 1) {
    final middle = (low + high) ~/ 2;
    if (timesUs[middle] <= timeUs) {
      low = middle;
    } else {
      high = middle;
    }
  }
  final ratio = (timeUs - timesUs[low]) / (timesUs[high] - timesUs[low]);
  return signal[low] + ratio * (signal[high] - signal[low]);
}

///
/// Integral of [signal] (deg/s) between [fromUs] and [toUs] with the
/// trapezoidal rule, in degrees. The bounds are interpolated so they do not
/// have to fall on a sample.
double integrateDegrees(
    List<double> signal, List<int> timesUs, int fromUs, int toUs) {
  if (toUs <= fromUs || signal.isEmpty) return 0;

  final times = <int>[fromUs];
  final values = <double>[interpolate(signal, timesUs, fromUs)];
  for (var i = 0; i < signal.length; i++) {
    if (timesUs[i] > fromUs && timesUs[i] < toUs) {
      times.add(timesUs[i]);
      values.add(signal[i]);
    }
  }
  times.add(toUs);
  values.add(interpolate(signal, timesUs, toUs));

  var integral = 0.0;
  for (var i = 1; i < times.length; i++) {
    integral +=
        0.5 * (values[i] + values[i - 1]) * (times[i] - times[i - 1]) / 1e6;
  }
  return integral;
}

///
/// Low-pass Butterworth filter of order 2 applied forward and backward so it
/// has no phase lag. [cutoffHz] is the -3 dB frequency of the two passes
/// combined (the cutoff of each pass is corrected accordingly).
List<double> lowPassZeroPhase(List<double> signal,
    {required double sampleRateHz, required double cutoffHz}) {
  if (cutoffHz <= 0 || cutoffHz >= sampleRateHz / 2) {
    throw ArgumentError.value(
        cutoffHz, 'cutoffHz', 'Must be in ]0, sampleRateHz / 2[');
  }
  if (signal.length < 3) return List.of(signal);

  // Correction for 2 passes of a 2nd order filter: (2^(1/2) - 1)^(1/4),
  // applied on the pre-warped frequency
  final wc = tan(pi * cutoffHz / sampleRateHz) / pow(sqrt2 - 1, 0.25);
  final k1 = sqrt2 * wc;
  final k2 = wc * wc;
  final a0 = k2 / (1 + k1 + k2);
  final a1 = 2 * a0;
  final a2 = a0;
  final k3 = a1 / k2;
  final b1 = -2 * a0 + k3;
  final b2 = 1 - 2 * a0 - k3;

  List<double> pass(List<double> x) {
    final y = List<double>.filled(x.length, 0);
    var x1 = x.first, x2 = x.first, y1 = x.first, y2 = x.first;
    for (var i = 0; i < x.length; i++) {
      y[i] = a0 * x[i] + a1 * x1 + a2 * x2 + b1 * y1 + b2 * y2;
      x2 = x1;
      x1 = x[i];
      y2 = y1;
      y1 = y[i];
    }
    return y;
  }

  // Odd reflection at both ends to limit the edge transients
  final pad = min(signal.length - 1, (3 * sampleRateHz / cutoffHz).ceil());
  final padded = <double>[
    for (var i = pad; i >= 1; i--) 2 * signal.first - signal[i],
    ...signal,
    for (var i = 2; i <= pad + 1; i++)
      2 * signal.last - signal[signal.length - i],
  ];

  final forward = pass(padded);
  final backward = pass(forward.reversed.toList()).reversed.toList();
  return backward.sublist(pad, pad + signal.length);
}

///
/// Analysis of the angular velocity on one axis of a recording.
class DotRotationAnalysis {
  final DotAxis axis;

  /// Peak on the whole recording, raw signal
  final DotPeak? peakOverall;
  final DotSaturation saturationOverall;

  /// Peak of the low-pass filtered signal, null when no filter is requested
  final DotPeak? filteredPeakOverall;

  /// Results on the flight phase, null if it is not defined
  final DotFlightAnalysis? flight;

  const DotRotationAnalysis({
    required this.axis,
    required this.peakOverall,
    required this.saturationOverall,
    required this.filteredPeakOverall,
    required this.flight,
  });
}

class DotFlightAnalysis {
  /// Bounds of the flight phase, sensor time
  final int takeoffUs;
  final int landingUs;

  /// Peak in the flight phase, raw signal
  final DotPeak? peak;
  final DotPeak? filteredPeak;
  final DotSaturation saturation;

  /// Integral of the angular velocity over the flight, degrees (signed)
  final double rotationDegrees;

  const DotFlightAnalysis({
    required this.takeoffUs,
    required this.landingUs,
    required this.peak,
    required this.filteredPeak,
    required this.saturation,
    required this.rotationDegrees,
  });

  Duration get flightTime => Duration(microseconds: landingUs - takeoffUs);

  /// Number of turns, underestimated if [saturation] is saturated
  double get turns => rotationDegrees.abs() / 360.0;

  /// Mean angular velocity during the flight, deg/s (absolute value)
  double get meanDps => landingUs == takeoffUs
      ? 0
      : rotationDegrees.abs() / ((landingUs - takeoffUs) / 1e6);
}

///
/// Analyze the angular velocity of [recording] on [axis]. The flight phase is
/// given in sensor time. No filter is applied unless [filterCutoffHz] is
/// given, and the raw results are always provided.
DotRotationAnalysis analyzeRotation(
  DotRecording recording,
  DotAxis axis, {
  int? takeoffUs,
  int? landingUs,
  double? filterCutoffHz,
}) {
  final times = recording.timesUs;
  final raw = recording.angularVelocity(axis);
  final filtered = filterCutoffHz == null || recording.length < 3
      ? null
      : lowPassZeroPhase(raw,
          sampleRateHz: recording.sampleRateHz, cutoffHz: filterCutoffHz);

  DotFlightAnalysis? flight;
  if (takeoffUs != null && landingUs != null && landingUs > takeoffUs) {
    flight = DotFlightAnalysis(
      takeoffUs: takeoffUs,
      landingUs: landingUs,
      peak: findPeak(raw, times, fromUs: takeoffUs, toUs: landingUs),
      filteredPeak: filtered == null
          ? null
          : findPeak(filtered, times, fromUs: takeoffUs, toUs: landingUs),
      saturation:
          detectSaturation(recording, axis, fromUs: takeoffUs, toUs: landingUs),
      rotationDegrees: recording.isEmpty
          ? 0
          : integrateDegrees(raw, times, takeoffUs, landingUs),
    );
  }

  return DotRotationAnalysis(
    axis: axis,
    peakOverall: findPeak(raw, times),
    saturationOverall: detectSaturation(recording, axis),
    filteredPeakOverall: filtered == null ? null : findPeak(filtered, times),
    flight: flight,
  );
}
