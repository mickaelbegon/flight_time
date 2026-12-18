import 'dart:typed_data';

import 'package:flight_time/movella_dot/dot_device.dart';
import 'package:flight_time/movella_dot/dot_export.dart';
import 'package:flight_time/movella_dot/dot_message.dart';
import 'package:flight_time/movella_dot/dot_recording_messages.dart';
import 'package:flutter_test/flutter_test.dart';

// The byte sequences come from the examples of the Movella DOT BLE Services
// Specifications, section 5.2.1.
void main() {
  group('Message', () {
    test('Checksum makes the sum of the bytes equal to zero', () {
      expect(DotMessage.checksum([0x01, 0x01, 0x02]), 0xFC);
      expect(DotMessage.checksum([0x01, 0x01, 0x41]), 0xBD);
      expect(DotMessage.checksum([]), 0x00);
      expect(DotMessage.checksum(List.filled(4, 0xFF)), 0x04);
    });

    test('Parse checks the length and the checksum', () {
      final message = DotMessage.parse([0x01, 0x02, 0x60, 0x01, 0x9C]);
      expect(message.mid, DotMessage.midRecording);
      expect(message.data, [0x60, 0x01]);
      expect(message.toBytes(), [0x01, 0x02, 0x60, 0x01, 0x9C]);

      expect(() => DotMessage.parse([0x01, 0x02, 0x60, 0x01, 0x9D]),
          throwsA(isA<DotFormatException>()));
      expect(() => DotMessage.parse([0x01, 0x02, 0x60]),
          throwsA(isA<DotFormatException>()));
      expect(
          () => DotMessage.parse([0x01]), throwsA(isA<DotFormatException>()));
    });

    test('Bytes after the checksum are ignored', () {
      final message =
          DotMessage.parse([0x01, 0x01, 0x02, 0xFC, 0x00, 0x00, 0x00]);
      expect(message.data, [0x02]);
    });
  });

  group('Recording control messages', () {
    test('Test vectors of the specification', () {
      expect(DotRecordingCommand.getState(), [0x01, 0x01, 0x02, 0xFC]);
      expect(DotRecordingCommand.stopRecording(), [0x01, 0x01, 0x41, 0xBD]);
      expect(DotRecordingCommand.requestFileInfo(1),
          [0x01, 0x02, 0x60, 0x01, 0x9C]);
      expect(DotRecordingCommand.requestFileData(7),
          [0x01, 0x02, 0x70, 0x07, 0x86]);
      expect(
          DotRecordingCommand.selectExportData([
            DotExportField.timestamp,
            DotExportField.quaternion,
            DotExportField.dq,
            DotExportField.dv,
            DotExportField.acceleration,
            DotExportField.angularVelocity,
            DotExportField.magneticField,
            DotExportField.status,
          ]),
          [0x01, 0x09, 0x74, 0, 1, 5, 6, 7, 8, 9, 0x0A, 0x54]);
    });

    test('Selection of the fields used by the app', () {
      final bytes =
          DotRecordingCommand.selectExportData(DotExportParser.defaultFields);
      expect(bytes.sublist(0, 8),
          [0x01, 0x06, 0x74, 0x00, 0x07, 0x08, 0x0A, 0x0C]);
      expect(DotMessage.parse(bytes).data.length, 6);
    });

    test('StartRecording without timer', () {
      final utc =
          DateTime.fromMillisecondsSinceEpoch(0x5B3B50DF * 1000, isUtc: true);
      final bytes = DotRecordingCommand.startRecording(utc: utc);
      expect(bytes.sublist(0, 9),
          [0x01, 0x07, 0x40, 0xDF, 0x50, 0x3B, 0x5B, 0xFF, 0xFF]);
      expect(bytes.fold<int>(0, (sum, e) => sum + e) & 0xFF, 0);

      // 30 minutes timer is 0x0708 seconds, little-endian
      final timed = DotRecordingCommand.startRecording(
          utc: utc, recordingTimeSeconds: 1800);
      expect(timed.sublist(7, 9), [0x08, 0x07]);
      expect(
          () => DotRecordingCommand.startRecording(
              utc: utc, recordingTimeSeconds: 0),
          throwsArgumentError);
    });

    test('EraseFlash and Retransmission carry a little-endian uint32', () {
      final erase = DotRecordingCommand.eraseFlash(
          utc: DateTime.fromMillisecondsSinceEpoch(0x01020304 * 1000,
              isUtc: true));
      expect(erase.sublist(0, 7), [0x01, 0x05, 0x30, 0x04, 0x03, 0x02, 0x01]);

      final retransmission = DotRecordingCommand.retransmission(0x0A0B0C0D);
      expect(retransmission.sublist(0, 7),
          [0x01, 0x05, 0x75, 0x0D, 0x0C, 0x0B, 0x0A]);
      DotMessage.parse(retransmission);
    });

    test('File index must be in [1, 254]', () {
      expect(() => DotRecordingCommand.requestFileData(0), throwsArgumentError);
      expect(
          () => DotRecordingCommand.requestFileInfo(255), throwsArgumentError);
    });
  });

  group('Acknowledge', () {
    test('GetState answered by IdleState', () {
      final ack = DotRecordingAck.parse([0x01, 0x03, 0x01, 0x06, 0x02, 0xF3]);
      expect(ack.result, DotAckResult.idleState);
      expect(ack.isSuccess, false);
      expect(ack.commandReId, DotReId.getState);
      expect(ack.matches(DotRecordingCommand.getState()), true);
      expect(ack.matches(DotRecordingCommand.stopRecording()), false);
    });

    test('Success of StopRecording and RequestFileInfo', () {
      final stop = DotRecordingAck.parse([0x01, 0x03, 0x01, 0x00, 0x41, 0xBA]);
      expect(stop.isSuccess, true);
      expect(stop.matches(DotRecordingCommand.stopRecording()), true);

      final fileInfo =
          DotRecordingAck.parse([0x01, 0x04, 0x01, 0x00, 0x60, 0x01, 0x99]);
      expect(fileInfo.isSuccess, true);
      expect(fileInfo.commandReData, [0x01]);
      expect(fileInfo.matches(DotRecordingCommand.requestFileInfo(1)), true);
      expect(fileInfo.matches(DotRecordingCommand.requestFileInfo(2)), false);
    });

    test('Unknown result code is kept', () {
      final bytes = DotMessage(mid: 0x01, data: [0x01, 0x99, 0x40]).toBytes();
      final ack = DotRecordingAck.parse(bytes);
      expect(ack.result, DotAckResult.unknown);
      expect(ack.rawResult, 0x99);
    });

    test('A notification is not an acknowledge', () {
      expect(() => DotRecordingAck.parse([0x01, 0x01, 0x41, 0xBD]),
          throwsA(isA<DotFormatException>()));
    });
  });

  group('Notification', () {
    test('RecordingStopped', () {
      final notification =
          DotRecordingNotification.parse([0x01, 0x01, 0x41, 0xBD]);
      expect(notification.reId, DotReId.recordingStopped);
      expect(notification.reData, isEmpty);
    });
  });

  group('Device characteristics', () {
    test('UUID from the short notation', () {
      expect(DotUuid.messageControl, '15177001-4947-11e9-8646-d663bd873d93');
      expect(DotUuid.deviceControl, '15171002-4947-11e9-8646-d663bd873d93');
      expect(DotUuid.isDotName('Xsens DOT'), true);
      expect(DotUuid.isDotName('Movella DOT'), true);
      expect(DotUuid.isDotName('Other'), false);
    });

    test('Device info', () {
      final bytes = Uint8List(34);
      bytes.setRange(0, 6, [0x56, 0x34, 0x12, 0xCD, 0x22, 0xD4]);
      bytes.setRange(6, 9, [2, 4, 0]);
      bytes.setRange(28, 34, 'XS-T01'.codeUnits);
      final info = DotDeviceInfo.parse(bytes);
      expect(info.macAddress, 'D4:22:CD:12:34:56');
      expect(info.firmwareVersion, '2.4.0');
      expect(info.productCode, 'XS-T01');

      bytes.setRange(0, 6, [0xD4, 0x22, 0xCD, 0x12, 0x34, 0x56]);
      expect(DotDeviceInfo.parse(bytes).macAddress, 'D4:22:CD:12:34:56');
      expect(() => DotDeviceInfo.parse(Uint8List(10)),
          throwsA(isA<DotFormatException>()));
    });

    test('Output rate is a uint16 at offset 24 of the device control', () {
      final write = DotDeviceControl.setOutputRate(120);
      expect(write.length, 32);
      expect(write[0], 0x10);
      expect(write.sublist(24, 26), [120, 0]);
      expect(write.where((e) => e != 0).length, 2);
      expect(() => DotDeviceControl.setOutputRate(100), throwsArgumentError);

      final read = Uint8List(32);
      read[7] = 11;
      read.setRange(8, 19, 'Movella DOT'.codeUnits);
      read[24] = 60;
      read[26] = 1;
      final control = DotDeviceControl.parse(read);
      expect(control.tag, 'Movella DOT');
      expect(control.outputRate, 60);
      expect(control.filterProfileIndex, 1);
    });

    test('Battery', () {
      final battery = DotBattery.parse([87, 1]);
      expect(battery.level, 87);
      expect(battery.isCharging, true);
    });
  });
}
