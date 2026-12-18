import 'dart:math';

import 'package:flight_time/movella_dot/dot_recording.dart';

enum DotSyncMethod {
  /// From the phone timestamps of StartRecording and of the first video frame
  phoneTimestamps,

  /// From the landing impact measured by the accelerometer
  landingImpact,
}

///
/// Relation between the time of the video and the time of the sensor:
/// `t_sensor = t_video + offset`, both in microseconds since their own start.
class DotVideoSync {
  final int offsetUs;

  /// Estimated uncertainty on the offset (plus or minus)
  final int uncertaintyUs;
  final DotSyncMethod method;

  /// True if another impact could have been taken for the landing
  final bool isAmbiguous;

  const DotVideoSync({
    required this.offsetUs,
    required this.uncertaintyUs,
    required this.method,
    this.isAmbiguous = false,
  });

  int toSensorUs(int videoUs) => videoUs + offsetUs;
  int toVideoUs(int sensorUs) => sensorUs - offsetUs;

  ///
  /// Coarse synchronization from timestamps taken on the phone with a
  /// monotonic clock. The recording is assumed to start between the moment
  /// StartRecording is sent and the moment its acknowledge is received.
  /// [cameraLatencyUs] is the unknown delay of the camera to deliver the first
  /// frame, it is only accounted for in the uncertainty.
  ///
  /// This is not accurate enough to analyze a jump, it only gives where to
  /// search the landing impact in [syncFromLandingImpact].
  factory DotVideoSync.fromPhoneTimestamps({
    required int startCommandSentUs,
    required int startAckReceivedUs,
    required int firstVideoFrameUs,
    int cameraLatencyUs = 250000,
  }) {
    final sensorStartUs = (startCommandSentUs + startAckReceivedUs) ~/ 2;
    return DotVideoSync(
      offsetUs: firstVideoFrameUs - sensorStartUs,
      uncertaintyUs: (startAckReceivedUs - startCommandSentUs).abs() ~/ 2 +
          cameraLatencyUs,
      method: DotSyncMethod.phoneTimestamps,
    );
  }
}

///
/// Refine the synchronization from the landing impact.
///
/// The landing marked by the user on the video ([videoLandingUs]) is matched
/// with the onset of the impact measured by the accelerometer, searched
/// around the time predicted by [coarse]. The takeoff in sensor time is then
/// the impact minus the flight time measured on the video.
///
/// The acceleration is taken along [axis], expected to be the longitudinal
/// axis of the skater. It is close to zero during the flight and it is not
/// affected by the centripetal acceleration of the twist, which can reach
/// several g on the norm as the sensor is not on the rotation axis.
///
/// The landing is the impact preceded by the quietest period of the duration
/// of the flight, which tells it apart from the push of the takeoff.
///
/// Returns null if the acceleration was not exported or if no impact is found.
DotVideoSync? syncFromLandingImpact({
  required DotRecording recording,
  required DotAxis axis,
  required int videoTakeoffUs,
  required int videoLandingUs,
  required DotVideoSync coarse,
  required int videoFramePeriodUs,
  int minSearchHalfWindowUs = 500000,
  double impactThreshold = 3 * 9.81,
  int groupingUs = 100000,
}) {
  if (!recording.hasAcceleration || recording.length < 3) return null;

  final times = recording.timesUs;
  final signal = recording.acceleration(axis).map((e) => e.abs()).toList();
  final flightUs = max(0, videoLandingUs - videoTakeoffUs);

  final center = coarse.toSensorUs(videoLandingUs);
  final halfWindow = max(minSearchHalfWindowUs, coarse.uncertaintyUs);

  // Onsets of the impacts: upward crossings of the threshold
  final candidates = <({int timeUs, double score})>[];
  for (var i = 1; i < signal.length; i++) {
    if (times[i] < center - halfWindow || times[i] > center + halfWindow) {
      continue;
    }
    if (signal[i] < impactThreshold || signal[i - 1] >= impactThreshold) {
      continue;
    }

    final ratio =
        (impactThreshold - signal[i - 1]) / (signal[i] - signal[i - 1]);
    final onsetUs = times[i - 1] + (ratio * (times[i] - times[i - 1])).round();
    if (candidates.isNotEmpty &&
        onsetUs - candidates.last.timeUs < groupingUs) {
      continue; // Rebound of the same impact
    }

    var peak = signal[i];
    for (var j = i; j < signal.length && times[j] - onsetUs < groupingUs; j++) {
      peak = max(peak, signal[j]);
    }
    var sumBefore = 0.0;
    var countBefore = 0;
    for (var j = i - 1; j >= 0 && onsetUs - times[j] <= flightUs; j--) {
      sumBefore += signal[j];
      countBefore++;
    }
    final meanBefore = countBefore == 0 ? 0.0 : sumBefore / countBefore;
    candidates.add((timeUs: onsetUs, score: peak - meanBefore));
  }
  if (candidates.isEmpty) return null;

  candidates.sort((a, b) => b.score.compareTo(a.score));
  final best = candidates.first;
  return DotVideoSync(
    offsetUs: best.timeUs - videoLandingUs,
    uncertaintyUs: videoFramePeriodUs + recording.samplePeriodUs,
    method: DotSyncMethod.landingImpact,
    isAmbiguous:
        candidates.length > 1 && candidates[1].score >= 0.7 * best.score,
  );
}
