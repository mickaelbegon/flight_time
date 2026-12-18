import 'dart:typed_data';

import 'package:flight_time/movella_dot/dot_export.dart';
import 'package:flight_time/movella_dot/dot_message.dart';
import 'package:flight_time/movella_dot/dot_recording.dart';
import 'package:flight_time/movella_dot/dot_recording_messages.dart';
import 'package:flutter_test/flutter_test.dart';

/// Build the ReDATA of an ExportFileData notification with the default fields
Uint8List exportReData(
  int dataNumber, {
  required int timestamp,
  List<double> acc = const [0, 0, 0],
  List<double> gyr = const [0, 0, 0],
  int status = 0,
  int clip = 0,
}) {
  final data = ByteData(4 + 31);
  data.setUint32(0, dataNumber, Endian.little);
  data.setUint32(4, timestamp, Endian.little);
  for (var i = 0; i < 3; i++) {
    data.setFloat32(8 + 4 * i, acc[i], Endian.little);
    data.setFloat32(20 + 4 * i, gyr[i], Endian.little);
  }
  data.setUint16(32, status, Endian.little);
  data.setUint8(34, clip);
  return data.buffer.asUint8List();
}

void main() {
  group('Export packet', () {
    test('Default selection is 31 bytes per sample', () {
      expect(DotExportParser().sampleSize, 31);
    });

    test('Parse a synthetic 0x71 notification', () {
      final reData = exportReData(42,
          timestamp: 123456789,
          acc: [0.5, -9.81, 2.25],
          gyr: [1500.5, -20.25, 3.0],
          status: DotStatus.clipGyrX | DotStatus.clipAccY,
          clip: 3);

      // Through the whole chain, as received on the notification
      final bytes =
          DotMessage(mid: 0x01, data: [DotReId.exportFileData, ...reData])
              .toBytes();
      final notification = DotRecordingNotification.parse(bytes);
      expect(notification.reId, DotReId.exportFileData);

      final packet = DotExportParser().parse(notification.reData);
      expect(packet.dataNumber, 42);
      expect(packet.samples.length, 1);

      final sample = packet.samples.first;
      expect(sample.sensorTimestampUs, 123456789);
      expect(sample.gx, 1500.5);
      expect(sample.gy, -20.25);
      expect(sample.gz, 3.0);
      expect(sample.ax, 0.5);
      expect(sample.ay, closeTo(-9.81, 1e-6));
      expect(sample.az, 2.25);
      expect(sample.status, 0x000A);
      expect(sample.gyrClipCount, 3);
    });

    test('Acceleration is NaN when it is not selected', () {
      final parser = DotExportParser(
          [DotExportField.timestamp, DotExportField.angularVelocity]);
      final data = ByteData(4 + 16)
        ..setUint32(4, 1000, Endian.little)
        ..setFloat32(8, 10, Endian.little);
      final sample = parser.parse(data.buffer.asUint8List()).samples.first;
      expect(sample.gx, 10);
      expect(sample.ax.isNaN, true);
    });

    test('Wrong size is rejected', () {
      expect(() => DotExportParser().parse(Uint8List(4 + 30)),
          throwsA(isA<DotFormatException>()));
      expect(() => DotExportParser().parse(Uint8List(4)),
          throwsA(isA<DotFormatException>()));
    });

    test('Selection must be ordered and contain time and angular velocity', () {
      expect(() => DotExportParser([DotExportField.timestamp]),
          throwsArgumentError);
      expect(
          () => DotExportParser(
              [DotExportField.angularVelocity, DotExportField.timestamp]),
          throwsArgumentError);
    });
  });

  group('Recording', () {
    test('Time starts at zero and survives the wrap of the uint32', () {
      final recording = DotRecording([
        for (final t in [0xFFFFFFFF - 8333, 0xFFFFFFFF, 8332, 16665])
          DotSample(sensorTimestampUs: t, gx: 0, gy: 0, gz: 0)
      ]);
      expect(recording.timesUs, [0, 8333, 16666, 24999]);
      expect(recording.samplePeriodUs, 8333);
      expect(recording.sampleRateHz, closeTo(120, 0.01));
      expect(recording.hasAcceleration, false);
    });

    test('Norm and axis selection', () {
      const sample = DotSample(
          sensorTimestampUs: 0, gx: 3, gy: -4, gz: 12, ax: 0, ay: 0, az: 9.81);
      expect(sample.angularVelocity(DotAxis.y), -4);
      expect(sample.angularVelocity(DotAxis.norm), 13);
      expect(sample.acceleration(DotAxis.norm), 9.81);
    });

    test('Gravity axis when standing still', () {
      final recording = DotRecording([
        for (var i = 0; i < 10; i++)
          DotSample(
              sensorTimestampUs: i * 8333,
              gx: 0,
              gy: 0,
              gz: 0,
              ax: -9.7,
              ay: 0.8,
              az: 1.1)
      ]);
      expect(recording.gravityAxis(), DotAxis.x);
    });

    test('CSV round trip', () {
      final recording = DotRecording([
        const DotSample(
            sensorTimestampUs: 5000,
            gx: 1.5,
            gy: -2,
            gz: 1800.25,
            ax: 0.1,
            ay: 0.2,
            az: 9.81,
            status: 8,
            gyrClipCount: 1),
        const DotSample(sensorTimestampUs: 13333, gx: 0, gy: 0, gz: 0),
      ]);
      final csv = recording.toCsv();
      expect(csv.split('\n').first, 't_us,gx,gy,gz,ax,ay,az,status,gyr_clip');

      final read = DotRecording.fromCsv(csv);
      expect(read.timesUs, [0, 8333]);
      expect(read.samples[0].gz, 1800.25);
      expect(read.samples[0].status, 8);
      expect(read.samples[0].gyrClipCount, 1);
      expect(read.samples[1].ax.isNaN, true);
    });
  });

  group('Flash and file information', () {
    Uint8List flashHeader() {
      final header = ByteData(128);
      header.setUint32(0, DotFlashInfo.magicNumber, Endian.little);
      header.setUint32(14, 64000000, Endian.little);
      return header.buffer.asUint8List();
    }

    test('Files are counted from the file indicators', () {
      // Example of the specification: 0xEECCEECCCCFF…FF is 2 files
      final indicators = Uint8List(128)..fillRange(0, 128, 0xFF);
      indicators.setRange(0, 5, [0xEE, 0xCC, 0xEE, 0xCC, 0xCC]);

      final info = DotFlashInfo.fromNotifications([flashHeader(), indicators]);
      expect(info.isInitialized, true);
      expect(info.fileCount, 2);
      expect(info.lastFileIndex, 2);
      expect(info.approximateUsedBytes, 2 * 4000 + 3 * 228000);
      expect(info.usedFraction, closeTo(0.0108, 1e-4));
    });

    test('Empty or uninitialized flash', () {
      final empty = DotFlashInfo.fromNotifications([flashHeader()]);
      expect(empty.fileCount, 0);
      expect(empty.lastFileIndex, null);

      final uninitialized = DotFlashInfo.fromNotifications([]);
      expect(uninitialized.isInitialized, false);
    });

    test('File header', () {
      // "oceR" is the magic number 0x5265636F in little-endian
      final header = ByteData(128);
      header.buffer.asUint8List().setRange(0, 4, [0x6F, 0x63, 0x65, 0x52]);
      header.setUint32(4, 128, Endian.little);
      header.setUint32(10, 1797552000, Endian.little);
      header.setUint16(14, 0xFFFF, Endian.little);

      final info = DotFileInfo.parse(header.buffer.asUint8List());
      expect(info.startUtc.millisecondsSinceEpoch, 1797552000000);
      expect(info.totalRecordingTimeSeconds, 0xFFFF);
      expect(() => DotFileInfo.parse(Uint8List(128)),
          throwsA(isA<DotFormatException>()));
    });
  });
}
