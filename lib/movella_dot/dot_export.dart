import 'dart:typed_data';

import 'package:flight_time/movella_dot/dot_message.dart';
import 'package:flight_time/movella_dot/dot_recording.dart';

///
/// Data quantities that can be exported from a recording file.
///
/// Source: Movella DOT BLE Services Specifications, Table 25 for the
/// identifiers and Table 17 for the sizes and formats.
enum DotExportField {
  /// uint32, microseconds on the sensor clock
  timestamp(0x00, 4),

  /// w, x, y, z as float32
  quaternion(0x01, 16),

  /// x, y, z as float32, degrees
  eulerAngles(0x04, 12),

  /// w, x, y, z as float32
  dq(0x05, 16),

  /// x, y, z as float32, m/s
  dv(0x06, 12),

  /// x, y, z as float32, m/s2, sensor frame
  acceleration(0x07, 12),

  /// x, y, z as float32, deg/s, sensor frame
  angularVelocity(0x08, 12),

  /// Arbitrary units
  magneticField(0x09, 6),

  /// uint16 bit mask, see [DotStatus]
  status(0x0A, 2),

  /// uint8
  clipCountAccelerometer(0x0B, 1),

  /// uint8
  clipCountGyroscope(0x0C, 1);

  final int id;
  final int size;
  const DotExportField(this.id, this.size);
}

///
/// Bits of the status field, section 3.5.1 of the specification.
abstract final class DotStatus {
  static const clipAccX = 0x0001;
  static const clipAccY = 0x0002;
  static const clipAccZ = 0x0004;
  static const clipGyrX = 0x0008;
  static const clipGyrY = 0x0010;
  static const clipGyrZ = 0x0020;

  static const clipAccAny = clipAccX | clipAccY | clipAccZ;
  static const clipGyrAny = clipGyrX | clipGyrY | clipGyrZ;
}

///
/// The content of one ExportFileData (0x71) or ExportFileDataInvalid (0x76)
/// notification.
class DotExportPacket {
  /// Packet counter, starts from 0
  final int dataNumber;
  final List<DotSample> samples;

  DotExportPacket({required this.dataNumber, required this.samples});
}

///
/// Decode the export data packets for a given selection of fields.
class DotExportParser {
  ///
  /// The fields this app needs: time, acceleration (landing impact used for
  /// the synchronization with the video), angular velocity and the clipping
  /// indicators of the gyroscope.
  ///
  /// The specification does not state if the fields are sent in the order of
  /// the selection or in the order of their identifiers. The selection is kept
  /// in ascending order of identifiers so both readings give the same layout.
  static const defaultFields = [
    DotExportField.timestamp,
    DotExportField.acceleration,
    DotExportField.angularVelocity,
    DotExportField.status,
    DotExportField.clipCountGyroscope,
  ];

  final List<DotExportField> fields;
  final int sampleSize;

  DotExportParser([this.fields = defaultFields])
      : sampleSize = fields.fold(0, (sum, e) => sum + e.size) {
    if (!fields.contains(DotExportField.timestamp) ||
        !fields.contains(DotExportField.angularVelocity)) {
      throw ArgumentError('Timestamp and angular velocity must be selected');
    }
    for (var i = 1; i < fields.length; i++) {
      if (fields[i].id <= fields[i - 1].id) {
        throw ArgumentError('Fields must be in ascending order of identifier');
      }
    }
  }

  ///
  /// Parse the ReDATA of an export notification, that is
  /// `DataNumber (uint32) | ExportedData`.
  DotExportPacket parse(Uint8List reData) {
    final payloadLength = reData.length - 4;
    if (payloadLength < sampleSize || payloadLength % sampleSize != 0) {
      throw DotFormatException(
          'Export packet of ${reData.length} bytes does not match the '
          'selected fields ($sampleSize bytes per sample)');
    }

    final view = ByteData.sublistView(reData);
    final samples = <DotSample>[];
    for (var offset = 4; offset < reData.length; offset += sampleSize) {
      samples.add(_parseSample(view, offset));
    }
    return DotExportPacket(
        dataNumber: view.getUint32(0, Endian.little), samples: samples);
  }

  DotSample _parseSample(ByteData view, int offset) {
    var timestamp = 0;
    var gyr = const [0.0, 0.0, 0.0];
    List<double>? acc;
    var status = 0;
    var gyrClipCount = 0;

    List<double> vector3(int at) => [
          for (var i = 0; i < 3; i++) view.getFloat32(at + 4 * i, Endian.little)
        ];

    for (final field in fields) {
      switch (field) {
        case DotExportField.timestamp:
          timestamp = view.getUint32(offset, Endian.little);
        case DotExportField.acceleration:
          acc = vector3(offset);
        case DotExportField.angularVelocity:
          gyr = vector3(offset);
        case DotExportField.status:
          status = view.getUint16(offset, Endian.little);
        case DotExportField.clipCountGyroscope:
          gyrClipCount = view.getUint8(offset);
        default:
          break;
      }
      offset += field.size;
    }

    return DotSample(
      sensorTimestampUs: timestamp,
      gx: gyr[0],
      gy: gyr[1],
      gz: gyr[2],
      ax: acc?[0] ?? double.nan,
      ay: acc?[1] ?? double.nan,
      az: acc?[2] ?? double.nan,
      status: status,
      gyrClipCount: gyrClipCount,
    );
  }
}

///
/// Content of the recording flash, built from the ReDATA of all the
/// ExportFlashInfo (0x51) notifications received before ExportFlashInfoDone.
///
/// Source: section 5.2.4.7. The first notification is the Flash Info Header,
/// the following ones are the File Indicators: one byte per sector, 0xEE for a
/// file header, 0xCC for a sector with data and 0xFF for an unused sector.
class DotFlashInfo {
  static const magicNumber = 0x466C6173;
  static const _fileHeaderBytes = 4 * 1000;
  static const _sectorBytes = 228 * 1000;

  /// False when the sensor sent no header: the flash must be erased first
  final bool isInitialized;
  final int fileCount;
  final int dataSectorCount;

  /// Size of the recording space in bytes, 0 if unknown
  final int recordingSpaceSize;

  DotFlashInfo({
    required this.isInitialized,
    required this.fileCount,
    required this.dataSectorCount,
    required this.recordingSpaceSize,
  });

  /// Index to use in RequestFileData for the most recent file, null if none
  int? get lastFileIndex => fileCount == 0 ? null : fileCount;

  /// Rough size used by the files, as explained in the specification
  int get approximateUsedBytes =>
      fileCount * _fileHeaderBytes + dataSectorCount * _sectorBytes;

  /// Rough used fraction of the recording space, null if the size is unknown
  double? get usedFraction => recordingSpaceSize <= 0
      ? null
      : (approximateUsedBytes / recordingSpaceSize).clamp(0.0, 1.0);

  factory DotFlashInfo.fromNotifications(List<Uint8List> reDatas) {
    if (reDatas.isEmpty) {
      return DotFlashInfo(
          isInitialized: false,
          fileCount: 0,
          dataSectorCount: 0,
          recordingSpaceSize: 0);
    }

    final header = ByteData.sublistView(reDatas.first);
    if (reDatas.first.length < 18 ||
        header.getUint32(0, Endian.little) != magicNumber) {
      throw DotFormatException('Flash info header is missing');
    }

    var fileCount = 0;
    var dataSectorCount = 0;
    for (final indicators in reDatas.skip(1)) {
      for (final byte in indicators) {
        if (byte == 0xEE) fileCount++;
        if (byte == 0xCC) dataSectorCount++;
      }
    }

    return DotFlashInfo(
      isInitialized: true,
      fileCount: fileCount,
      dataSectorCount: dataSectorCount,
      recordingSpaceSize: header.getUint32(14, Endian.little),
    );
  }
}

///
/// Header of a recording file, ReDATA of ExportFileInfo (0x61), section
/// 5.2.4.9.
class DotFileInfo {
  static const magicNumber = 0x5265636F;

  final DateTime startUtc;

  /// Duration requested in StartRecording, 0xFFFF for a recording without timer
  final int totalRecordingTimeSeconds;

  DotFileInfo(
      {required this.startUtc, required this.totalRecordingTimeSeconds});

  factory DotFileInfo.parse(Uint8List reData) {
    final view = ByteData.sublistView(reData);
    if (reData.length < 16 || view.getUint32(0, Endian.little) != magicNumber) {
      throw DotFormatException('Not a recording file header');
    }
    return DotFileInfo(
      startUtc: DateTime.fromMillisecondsSinceEpoch(
          view.getUint32(10, Endian.little) * 1000,
          isUtc: true),
      totalRecordingTimeSeconds: view.getUint16(14, Endian.little),
    );
  }
}
