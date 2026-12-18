import 'dart:math';

import 'package:flight_time/movella_dot/dot_analysis.dart';
import 'package:flight_time/movella_dot/dot_export.dart';
import 'package:flight_time/movella_dot/dot_recording.dart';
import 'package:flight_time/movella_dot/dot_sync.dart';
import 'package:flutter_test/flutter_test.dart';

const sampleRate = 120.0;
const takeoffUs = 1000000;
const flightUs = 700000;
const landingUs = takeoffUs + flightUs;

///
/// 3 seconds at 120 Hz with, on the x axis, a half sine of 0.7 s starting at
/// 1 s. The signal is clipped to [clipDps] as the gyroscope would do.
/// The acceleration on x mimics standing, push, free fall and landing impact.
DotRecording halfSineRecording(
    {required double peakDps, double? clipDps, int timeOffsetUs = 0}) {
  final samples = <DotSample>[];
  for (var i = 0; i < 3 * sampleRate; i++) {
    final t = (i * 1e6 / sampleRate).round();
    final inFlight = t >= takeoffUs && t <= landingUs;
    var gx = inFlight ? peakDps * sin(pi * (t - takeoffUs) / flightUs) : 0.0;
    if (clipDps != null) gx = gx.clamp(-clipDps, clipDps);

    var ax = 9.81;
    if (t > takeoffUs - 100000 && t < takeoffUs) ax = 35; // Push
    if (inFlight) ax = 0;
    if (t > landingUs && t < landingUs + 50000) ax = 80; // Impact

    samples.add(DotSample(
        sensorTimestampUs: 5000000 + timeOffsetUs + t,
        gx: gx,
        gy: 10,
        gz: -5,
        ax: ax,
        ay: 0.3,
        az: 0.5));
  }
  return DotRecording(samples);
}

void main() {
  group('Half sine of 0.7 s with a peak of 1800 deg/s', () {
    final recording = halfSineRecording(peakDps: 1800);
    final analysis = analyzeRotation(recording, DotAxis.x,
        takeoffUs: takeoffUs, landingUs: landingUs);

    test('Peak', () {
      final peak = analysis.flight!.peak!;
      expect(peak.absoluteDps, closeTo(1800, 1));
      expect(peak.turnsPerSecond, closeTo(5, 0.01));
      expect(peak.timeUs, closeTo(takeoffUs + flightUs / 2, 1e6 / sampleRate));
      expect(analysis.peakOverall!.index, peak.index);
    });

    test('Integration gives 2 x peak x duration / pi', () {
      const expectedDegrees = 2 * 1800 * 0.7 / pi; // 802.14 deg
      final flight = analysis.flight!;
      expect(flight.rotationDegrees, closeTo(expectedDegrees, 0.5));
      expect(flight.turns, closeTo(2.228, 0.002));
      expect(flight.meanDps, closeTo(expectedDegrees / 0.7, 1));
      expect(flight.flightTime, const Duration(milliseconds: 700));
    });

    test('Not saturated', () {
      expect(analysis.flight!.saturation.isSaturated, false);
      expect(analysis.saturationOverall.isSaturated, false);
    });

    test('Negative rotation gives the same absolute results', () {
      final negative = analyzeRotation(
          halfSineRecording(peakDps: -1800), DotAxis.x,
          takeoffUs: takeoffUs, landingUs: landingUs);
      expect(negative.flight!.peak!.valueDps, closeTo(-1800, 1));
      expect(negative.flight!.peak!.absoluteDps, closeTo(1800, 1));
      expect(negative.flight!.turns, closeTo(2.228, 0.002));
    });

    test('Norm includes the other axes', () {
      final norm = analyzeRotation(recording, DotAxis.norm);
      expect(norm.peakOverall!.valueDps,
          closeTo(sqrt(1800 * 1800 + 10 * 10 + 5 * 5), 1));
    });

    test('No flight phase gives only the overall peak', () {
      final overall = analyzeRotation(recording, DotAxis.x);
      expect(overall.flight, null);
      expect(overall.peakOverall!.absoluteDps, closeTo(1800, 1));
    });
  });

  group('Half sine with a peak of 2300 deg/s clipped at 2000 deg/s', () {
    final clipped = analyzeRotation(
        halfSineRecording(peakDps: 2300, clipDps: 2000), DotAxis.x,
        takeoffUs: takeoffUs, landingUs: landingUs);

    test('Saturation is detected from the plateau', () {
      expect(clipped.flight!.saturation.hasPlateau, true);
      expect(clipped.flight!.saturation.hasClipCount, false);
      expect(clipped.flight!.saturation.isSaturated, true);
      expect(clipped.saturationOverall.isSaturated, true);
    });

    test('Peak and turns are underestimated', () {
      const trueDegrees = 2 * 2300 * 0.7 / pi;
      expect(clipped.flight!.peak!.absoluteDps, 2000);
      expect(clipped.flight!.rotationDegrees, lessThan(trueDegrees - 20));
    });
  });

  group('Saturation', () {
    DotRecording constant(double gx, {int status = 0, int clip = 0}) =>
        DotRecording([
          for (var i = 0; i < 5; i++)
            DotSample(
                sensorTimestampUs: i * 8333,
                gx: i == 2 ? gx : 0,
                gy: 0,
                gz: 0,
                status: i == 2 ? status : 0,
                gyrClipCount: i == 2 ? clip : 0)
        ]);

    test('A single sample at the limit is not a plateau', () {
      expect(detectSaturation(constant(1995), DotAxis.x).isSaturated, false);
    });

    test('Clip count of the sensor', () {
      final saturation = detectSaturation(constant(100, clip: 2), DotAxis.x);
      expect(saturation.hasClipCount, true);
      expect(saturation.isSaturated, true);
    });

    test('Status bit is specific to the axis', () {
      final recording = constant(100, status: DotStatus.clipGyrY);
      expect(detectSaturation(recording, DotAxis.x).isSaturated, false);
      expect(detectSaturation(recording, DotAxis.y).hasStatusFlag, true);
      expect(detectSaturation(recording, DotAxis.norm).hasStatusFlag, true);
    });

    test('Accelerometer clipping is not a gyroscope saturation', () {
      final recording = constant(100, status: DotStatus.clipAccAny);
      expect(detectSaturation(recording, DotAxis.norm).isSaturated, false);
    });

    test('Saturation outside of the interval is ignored', () {
      final recording = constant(100, clip: 1);
      expect(
          detectSaturation(recording, DotAxis.x, fromUs: 20000, toUs: 40000)
              .isSaturated,
          false);
    });
  });

  group('Numerical tools', () {
    test('Interpolation and integration between samples', () {
      final times = [0, 10000, 20000];
      final signal = [0.0, 100.0, 200.0];
      expect(interpolate(signal, times, 5000), 50);
      expect(interpolate(signal, times, -1), 0);
      expect(interpolate(signal, times, 30000), 200);
      // Mean value of 100 deg/s during 10 ms
      expect(integrateDegrees(signal, times, 5000, 15000), closeTo(1.0, 1e-9));
      expect(integrateDegrees(signal, times, 15000, 5000), 0);
    });

    test('Low-pass filter keeps a slow signal without phase lag', () {
      final slow = [
        for (var i = 0; i < 360; i++) 1000 * sin(2 * pi * 1.0 * i / sampleRate)
      ];
      final filtered =
          lowPassZeroPhase(slow, sampleRateHz: sampleRate, cutoffHz: 20);
      for (var i = 0; i < slow.length; i++) {
        expect(filtered[i], closeTo(slow[i], 5));
      }
    });

    test('Low-pass filter has -3 dB at the cutoff frequency', () {
      final atCutoff = [
        for (var i = 0; i < 1200; i++) sin(2 * pi * 20.0 * i / sampleRate)
      ];
      final filtered =
          lowPassZeroPhase(atCutoff, sampleRateHz: sampleRate, cutoffHz: 20);
      // Amplitude from the RMS as the samples do not fall on the maxima
      final middle = filtered.sublist(400, 800);
      final rms = sqrt(
          middle.map((e) => e * e).reduce((a, b) => a + b) / middle.length);
      expect(rms * sqrt2, closeTo(1 / sqrt2, 0.005));
    });

    test('Filtered peak is given beside the raw one', () {
      final analysis = analyzeRotation(
          halfSineRecording(peakDps: 1800), DotAxis.x,
          takeoffUs: takeoffUs, landingUs: landingUs, filterCutoffHz: 15);
      expect(analysis.flight!.peak!.absoluteDps, closeTo(1800, 1));
      expect(analysis.flight!.filteredPeak!.absoluteDps, closeTo(1800, 20));
      expect(analysis.filteredPeakOverall, isNotNull);
    });
  });

  group('Synchronization with the video', () {
    // The video starts 1.1 s after the sensor
    const trueOffsetUs = 1100000;
    const videoTakeoffUs = takeoffUs - trueOffsetUs;
    const videoLandingUs = landingUs - trueOffsetUs;
    final recording = halfSineRecording(peakDps: 1800);

    test('Coarse offset from the phone timestamps', () {
      final coarse = DotVideoSync.fromPhoneTimestamps(
          startCommandSentUs: 10000000,
          startAckReceivedUs: 10040000,
          firstVideoFrameUs: 11120000);
      expect(coarse.offsetUs, 1100000);
      expect(coarse.uncertaintyUs, 20000 + 250000);
      expect(coarse.toSensorUs(600000), 1700000);
      expect(coarse.toVideoUs(1700000), 600000);
    });

    test('Landing impact corrects a coarse offset wrong by 0.3 s', () {
      const coarse = DotVideoSync(
          offsetUs: trueOffsetUs + 300000,
          uncertaintyUs: 400000,
          method: DotSyncMethod.phoneTimestamps);
      final sync = syncFromLandingImpact(
          recording: recording,
          axis: DotAxis.x,
          videoTakeoffUs: videoTakeoffUs,
          videoLandingUs: videoLandingUs,
          coarse: coarse,
          videoFramePeriodUs: 8333)!;

      expect(sync.method, DotSyncMethod.landingImpact);
      expect(sync.offsetUs, closeTo(trueOffsetUs, 8334));
      expect(sync.uncertaintyUs, 8333 + 8333);
      expect(sync.isAmbiguous, false);

      // The takeoff comes from the flight time of the video
      expect(sync.toSensorUs(videoTakeoffUs), closeTo(takeoffUs, 8334));
    });

    test('The push of the takeoff is not taken for the landing', () {
      // Window wide enough to contain both the push and the impact
      const coarse = DotVideoSync(
          offsetUs: trueOffsetUs - 300000,
          uncertaintyUs: 1000000,
          method: DotSyncMethod.phoneTimestamps);
      final sync = syncFromLandingImpact(
          recording: recording,
          axis: DotAxis.x,
          videoTakeoffUs: videoTakeoffUs,
          videoLandingUs: videoLandingUs,
          coarse: coarse,
          videoFramePeriodUs: 33333)!;
      expect(sync.offsetUs, closeTo(trueOffsetUs, 8334));
    });

    test('No result without acceleration or without impact', () {
      const coarse = DotVideoSync(
          offsetUs: trueOffsetUs,
          uncertaintyUs: 100000,
          method: DotSyncMethod.phoneTimestamps);
      final noAcceleration = DotRecording([
        for (var i = 0; i < 10; i++)
          DotSample(sensorTimestampUs: i * 8333, gx: 0, gy: 0, gz: 0)
      ]);
      expect(
          syncFromLandingImpact(
              recording: noAcceleration,
              axis: DotAxis.x,
              videoTakeoffUs: 0,
              videoLandingUs: 10000,
              coarse: coarse,
              videoFramePeriodUs: 8333),
          null);

      // The y axis never exceeds the threshold
      expect(
          syncFromLandingImpact(
              recording: recording,
              axis: DotAxis.y,
              videoTakeoffUs: videoTakeoffUs,
              videoLandingUs: videoLandingUs,
              coarse: coarse,
              videoFramePeriodUs: 8333),
          null);
    });
  });
}
