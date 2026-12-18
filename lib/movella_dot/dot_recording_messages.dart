import 'dart:typed_data';

import 'package:flight_time/movella_dot/dot_export.dart';
import 'package:flight_time/movella_dot/dot_message.dart';

///
/// Recording IDs (ReID) of the recording messages (MID 0x01).
///
/// Source: Movella DOT BLE Services Specifications, sections 5.2.2 to 5.2.4.
/// Some ReID are shared by a control message and a notification, the
/// characteristic they travel on tells them apart.
abstract final class DotReId {
  // Control messages (written on 0x7001)
  static const getState = 0x02;
  static const eraseFlash = 0x30;
  static const startRecording = 0x40;
  static const stopRecording = 0x41;
  static const requestRecordingTime = 0x42;
  static const requestFlashInfo = 0x50;
  static const requestFileInfo = 0x60;
  static const requestFileData = 0x70;
  static const stopExportData = 0x73;
  static const selectExportData = 0x74;
  static const retransmission = 0x75;

  // Acknowledge (read on 0x7002)
  static const acknowledge = 0x01;

  // Notifications (received on 0x7003)
  static const flashProcessBusy = 0x03;

  /// Sent when the flash erase is completed
  static const storeFlashInfoDone = 0x33;
  static const flashFull = 0x34;
  static const invalidFlashFormat = 0x35;
  static const recordingStopped = 0x41;
  static const recordingTime = 0x43;
  static const exportFlashInfo = 0x51;
  static const exportFlashInfoDone = 0x52;
  static const exportFileInfo = 0x61;
  static const exportFileInfoDone = 0x62;
  static const noRecordingFile = 0x63;
  static const exportFileData = 0x71;
  static const exportFileDataDone = 0x72;
  static const exportDataStopped = 0x73;
  static const exportFileDataInvalid = 0x76;
}

///
/// Builders for the recording control messages. Each method returns the bytes
/// to write on the Control characteristic (0x7001).
abstract final class DotRecordingCommand {
  /// RecordingTime value for a recording without timer
  static const noTimer = 0xFFFF;

  static Uint8List _build(int reId, [List<int> reData = const []]) =>
      DotMessage(mid: DotMessage.midRecording, data: [reId, ...reData])
          .toBytes();

  static List<int> _uint32(int value) => [
        value & 0xFF,
        (value >> 8) & 0xFF,
        (value >> 16) & 0xFF,
        (value >> 24) & 0xFF
      ];

  static int _utcSeconds(DateTime time) =>
      time.toUtc().millisecondsSinceEpoch ~/ 1000;

  static Uint8List getState() => _build(DotReId.getState);

  static Uint8List eraseFlash({required DateTime utc}) =>
      _build(DotReId.eraseFlash, _uint32(_utcSeconds(utc)));

  ///
  /// [recordingTimeSeconds] is the duration of a timed recording, use
  /// [noTimer] to record until StopRecording is sent.
  static Uint8List startRecording(
      {required DateTime utc, int recordingTimeSeconds = noTimer}) {
    if (recordingTimeSeconds < 1 || recordingTimeSeconds > 0xFFFF) {
      throw ArgumentError.value(recordingTimeSeconds, 'recordingTimeSeconds');
    }
    return _build(DotReId.startRecording, [
      ..._uint32(_utcSeconds(utc)),
      recordingTimeSeconds & 0xFF,
      recordingTimeSeconds >> 8
    ]);
  }

  static Uint8List stopRecording() => _build(DotReId.stopRecording);

  static Uint8List requestRecordingTime() =>
      _build(DotReId.requestRecordingTime);

  static Uint8List requestFlashInfo() => _build(DotReId.requestFlashInfo);

  /// [fileIndex] starts at 1
  static Uint8List requestFileInfo(int fileIndex) =>
      _build(DotReId.requestFileInfo, [_checkFileIndex(fileIndex)]);

  /// [fileIndex] starts at 1
  static Uint8List requestFileData(int fileIndex) =>
      _build(DotReId.requestFileData, [_checkFileIndex(fileIndex)]);

  static Uint8List stopExportData() => _build(DotReId.stopExportData);

  static Uint8List selectExportData(List<DotExportField> fields) =>
      _build(DotReId.selectExportData, fields.map((e) => e.id).toList());

  /// Ask the sensor to send again all the packets from [dataNumber]
  static Uint8List retransmission(int dataNumber) =>
      _build(DotReId.retransmission, _uint32(dataNumber));

  static int _checkFileIndex(int fileIndex) {
    if (fileIndex < 0x01 || fileIndex > 0xFE) {
      throw ArgumentError.value(fileIndex, 'fileIndex', 'Must be in [1, 254]');
    }
    return fileIndex;
  }
}

///
/// Results of an acknowledge, section 5.2.3 Table 26.
enum DotAckResult {
  success(0x00),
  invalidCmd(0x02),
  flashProcessBusy(0x03),
  idleState(0x06),
  onErasing(0x30),
  onRecording(0x40),
  onExportFlashInfo(0x50),
  onExportRecordingFileInfo(0x60),
  onExportRecordingFileData(0x70),
  unknown(-1);

  final int code;
  const DotAckResult(this.code);

  static DotAckResult fromCode(int code) =>
      values.firstWhere((e) => e.code == code, orElse: () => unknown);
}

///
/// Acknowledge of a control message, read on the Acknowledge characteristic
/// (0x7002) right after the write. Its DATA is
/// `0x01 | result | ReID of the command | ReDATA of the command`.
class DotRecordingAck {
  final DotAckResult result;
  final int rawResult;
  final int commandReId;
  final Uint8List commandReData;

  DotRecordingAck({
    required this.rawResult,
    required this.commandReId,
    required this.commandReData,
  }) : result = DotAckResult.fromCode(rawResult);

  bool get isSuccess => result == DotAckResult.success;

  factory DotRecordingAck.parse(List<int> bytes) {
    final message = DotMessage.parse(bytes);
    if (message.mid != DotMessage.midRecording ||
        message.data.length < 3 ||
        message.data[0] != DotReId.acknowledge) {
      throw DotFormatException('Not a recording acknowledge');
    }
    return DotRecordingAck(
      rawResult: message.data[1],
      commandReId: message.data[2],
      commandReData: Uint8List.fromList(message.data.sublist(3)),
    );
  }

  ///
  /// If this acknowledge answers the control message [command]
  bool matches(List<int> command) {
    final sent = DotMessage.parse(command).data;
    if (sent.isEmpty || sent[0] != commandReId) return false;
    if (sent.length - 1 != commandReData.length) return false;
    for (var i = 0; i < commandReData.length; i++) {
      if (sent[i + 1] != commandReData[i]) return false;
    }
    return true;
  }
}

///
/// A recording message received on the Notification characteristic (0x7003)
class DotRecordingNotification {
  final int reId;
  final Uint8List reData;

  DotRecordingNotification({required this.reId, required this.reData});

  factory DotRecordingNotification.parse(List<int> bytes) {
    final message = DotMessage.parse(bytes);
    if (message.mid != DotMessage.midRecording || message.data.isEmpty) {
      throw DotFormatException('Not a recording notification');
    }
    return DotRecordingNotification(
        reId: message.data[0],
        reData: Uint8List.fromList(message.data.sublist(1)));
  }
}
