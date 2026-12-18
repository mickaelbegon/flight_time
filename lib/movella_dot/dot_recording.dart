import 'dart:math';

import 'package:flight_time/movella_dot/dot_export.dart';

///
/// The axis of the sensor used for the analysis.
enum DotAxis {
  x,
  y,
  z,

  /// Norm of the vector, it does not depend on how the sensor is attached
  norm;

  ///
  /// The axis expected to be aligned with the longitudinal axis of the
  /// skater, i.e. the long side of the housing when the sensor is attached
  /// vertically.
  ///
  /// TODO: confirm on the sensor coordinate system figure of the Movella DOT
  /// User Manual. This default has NOT been checked against the manual yet,
  /// [DotRecording.gravityAxis] gives an experimental check on a real trial.
  static const longitudinal = DotAxis.x;

  /// Bits of the status field telling the gyroscope is out of range
  int get gyrClipMask => switch (this) {
        DotAxis.x => DotStatus.clipGyrX,
        DotAxis.y => DotStatus.clipGyrY,
        DotAxis.z => DotStatus.clipGyrZ,
        DotAxis.norm => DotStatus.clipGyrAny,
      };
}

///
/// One sample of a recording file.
class DotSample {
  /// Raw sensor clock in microseconds, it is a uint32 so it wraps around
  /// every 71.6 minutes and does not start at zero
  final int sensorTimestampUs;

  /// Angular velocity in the sensor frame, deg/s
  final double gx, gy, gz;

  /// Acceleration in the sensor frame, m/s2. NaN if it was not exported
  final double ax, ay, az;

  /// See [DotStatus]
  final int status;

  /// Number of clipping gyroscope samples on one or more axes
  final int gyrClipCount;

  const DotSample({
    required this.sensorTimestampUs,
    required this.gx,
    required this.gy,
    required this.gz,
    this.ax = double.nan,
    this.ay = double.nan,
    this.az = double.nan,
    this.status = 0,
    this.gyrClipCount = 0,
  });

  double angularVelocity(DotAxis axis) => switch (axis) {
        DotAxis.x => gx,
        DotAxis.y => gy,
        DotAxis.z => gz,
        DotAxis.norm => sqrt(gx * gx + gy * gy + gz * gz),
      };

  double acceleration(DotAxis axis) => switch (axis) {
        DotAxis.x => ax,
        DotAxis.y => ay,
        DotAxis.z => az,
        DotAxis.norm => sqrt(ax * ax + ay * ay + az * az),
      };
}

///
/// A recording file exported from the sensor.
class DotRecording {
  static const csvHeader = 't_us,gx,gy,gz,ax,ay,az,status,gyr_clip';
  static const _wrap = 0x100000000;

  final List<DotSample> samples;

  /// Time of each sample in microseconds since the first sample. This is the
  /// "sensor time" used everywhere in the analysis.
  final List<int> timesUs;

  DotRecording(List<DotSample> samples)
      : samples = List.unmodifiable(samples),
        timesUs = List.unmodifiable(_unwrap(samples));

  static List<int> _unwrap(List<DotSample> samples) {
    final out = <int>[];
    var offset = 0;
    for (var i = 0; i < samples.length; i++) {
      if (i > 0 &&
          samples[i].sensorTimestampUs < samples[i - 1].sensorTimestampUs) {
        offset += _wrap;
      }
      out.add(samples[i].sensorTimestampUs +
          offset -
          samples.first.sensorTimestampUs);
    }
    return out;
  }

  int get length => samples.length;
  bool get isEmpty => samples.isEmpty;
  bool get hasAcceleration => samples.isNotEmpty && !samples.first.ax.isNaN;

  Duration get duration =>
      Duration(microseconds: timesUs.isEmpty ? 0 : timesUs.last);

  ///
  /// Sampling period measured from the timestamps (median), in microseconds.
  /// It is not assumed from the requested output rate.
  int get samplePeriodUs {
    if (timesUs.length < 2) return 0;
    final steps = [
      for (var i = 1; i < timesUs.length; i++) timesUs[i] - timesUs[i - 1]
    ]..sort();
    return steps[steps.length ~/ 2];
  }

  double get sampleRateHz =>
      samplePeriodUs == 0 ? 0 : 1e6 / samplePeriodUs.toDouble();

  List<double> angularVelocity(DotAxis axis) =>
      [for (final sample in samples) sample.angularVelocity(axis)];

  List<double> acceleration(DotAxis axis) =>
      [for (final sample in samples) sample.acceleration(axis)];

  ///
  /// The axis that carries gravity over [fromUs, toUs], which is the vertical
  /// axis if the skater stands still on that period. Returns null if the
  /// acceleration was not exported or if the period is empty.
  DotAxis? gravityAxis({int fromUs = 0, int? toUs}) {
    if (!hasAcceleration) return null;
    var sums = [0.0, 0.0, 0.0];
    var count = 0;
    for (var i = 0; i < length; i++) {
      if (timesUs[i] < fromUs || (toUs != null && timesUs[i] > toUs)) continue;
      sums = [
        sums[0] + samples[i].ax,
        sums[1] + samples[i].ay,
        sums[2] + samples[i].az
      ];
      count++;
    }
    if (count == 0) return null;
    final absolute = sums.map((e) => e.abs()).toList();
    final index = absolute.indexOf(absolute.reduce(max));
    return [DotAxis.x, DotAxis.y, DotAxis.z][index];
  }

  String toCsv() {
    final buffer = StringBuffer()..writeln(csvHeader);
    for (var i = 0; i < length; i++) {
      final s = samples[i];
      buffer.writeln([
        timesUs[i],
        s.gx,
        s.gy,
        s.gz,
        s.ax,
        s.ay,
        s.az,
        s.status,
        s.gyrClipCount
      ].join(','));
    }
    return buffer.toString();
  }

  factory DotRecording.fromCsv(String csv) {
    final lines =
        csv.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty);
    final samples = <DotSample>[];
    for (final line in lines.skip(1)) {
      final cells = line.split(',');
      if (cells.length != 9) throw FormatException('Invalid CSV line: $line');
      samples.add(DotSample(
        sensorTimestampUs: int.parse(cells[0]),
        gx: double.parse(cells[1]),
        gy: double.parse(cells[2]),
        gz: double.parse(cells[3]),
        ax: double.parse(cells[4]),
        ay: double.parse(cells[5]),
        az: double.parse(cells[6]),
        status: int.parse(cells[7]),
        gyrClipCount: int.parse(cells[8]),
      ));
    }
    return DotRecording(samples);
  }
}
