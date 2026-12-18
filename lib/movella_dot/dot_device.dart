import 'dart:convert';
import 'dart:typed_data';

import 'package:flight_time/movella_dot/dot_message.dart';

///
/// UUIDs of the services and characteristics of the Movella DOT.
///
/// Source: Movella DOT BLE Services Specifications, section 1.1 and the tables
/// of each service.
abstract final class DotUuid {
  static String fromShort(int short) =>
      '1517${short.toRadixString(16).padLeft(4, '0')}'
      '-4947-11e9-8646-d663bd873d93';

  static final configurationService = fromShort(0x1000);
  static final deviceInfo = fromShort(0x1001);
  static final deviceControl = fromShort(0x1002);
  static final deviceReport = fromShort(0x1004);

  static final batteryService = fromShort(0x3000);
  static final battery = fromShort(0x3001);

  static final messageService = fromShort(0x7000);
  static final messageControl = fromShort(0x7001);
  static final messageAcknowledge = fromShort(0x7002);
  static final messageNotification = fromShort(0x7003);

  /// Bluetooth company identifier of Movella Technologies B.V.
  static const companyId = 0x0886;

  /// Advertised names: "Xsens DOT" up to firmware 2.4.0, "Movella DOT" after
  static const advertisedNames = ['Movella DOT', 'Xsens DOT'];

  static bool isDotName(String name) =>
      advertisedNames.any((e) => e.toLowerCase() == name.trim().toLowerCase());
}

///
/// Device Info characteristic (0x1001), 34 bytes, section 2.1 Table 6.
class DotDeviceInfo {
  static const length = 34;

  /// Movella DOT sensors have a MAC address in the D4:22:CD:XX:XX:XX range
  static const _macPrefix = [0xD4, 0x22, 0xCD];

  /// Formatted as `D4:22:CD:XX:XX:XX`
  final String macAddress;
  final int versionMajor;
  final int versionMinor;
  final int versionRevision;
  final int serialNumber;
  final String productCode;

  DotDeviceInfo({
    required this.macAddress,
    required this.versionMajor,
    required this.versionMinor,
    required this.versionRevision,
    required this.serialNumber,
    required this.productCode,
  });

  String get firmwareVersion => '$versionMajor.$versionMinor.$versionRevision';

  factory DotDeviceInfo.parse(List<int> bytes) {
    if (bytes.length < length) {
      throw DotFormatException('Device info must be $length bytes long');
    }
    final view = ByteData.sublistView(Uint8List.fromList(bytes));

    // The specification does not give the byte order of the address. It is
    // stored as received unless the known prefix shows it is reversed.
    var mac = bytes.sublist(0, 6);
    final isReversed = mac[5] == _macPrefix[0] &&
        mac[4] == _macPrefix[1] &&
        mac[3] == _macPrefix[2];
    if (isReversed) mac = mac.reversed.toList();

    return DotDeviceInfo(
      macAddress: mac
          .map((e) => e.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join(':'),
      versionMajor: bytes[6],
      versionMinor: bytes[7],
      versionRevision: bytes[8],
      serialNumber: view.getUint64(20, Endian.little),
      productCode: ascii
          .decode(bytes.sublist(28, 34), allowInvalid: true)
          .replaceAll('\u0000', '')
          .trim(),
    );
  }
}

///
/// Device Control characteristic (0x1002), 32 bytes, section 2.2 Table 7.
///
/// Offsets: visit index (0), identifying (1), power options (2), power saving
/// timeouts (3 to 6), tag length (7), tag (8 to 23), output rate (24, uint16
/// in Hz), filter profile index (26), reserved (27 to 31).
class DotDeviceControl {
  static const length = 32;

  static const visitIdentifying = 0x01;
  static const visitOutputRate = 0x10;
  static const visitFilterProfile = 0x20;

  static const _outputRateOffset = 24;
  static const _filterProfileOffset = 26;

  /// 120 Hz is only available for recording, not for real-time streaming
  static const validOutputRates = [1, 4, 10, 12, 15, 20, 30, 60, 120];
  static const recordingOutputRate = 120;

  final String tag;
  final int outputRate;
  final int filterProfileIndex;

  DotDeviceControl({
    required this.tag,
    required this.outputRate,
    required this.filterProfileIndex,
  });

  factory DotDeviceControl.parse(List<int> bytes) {
    if (bytes.length < length) {
      throw DotFormatException('Device control must be $length bytes long');
    }
    final tagLength = bytes[7].clamp(0, 16);
    return DotDeviceControl(
      tag: utf8.decode(bytes.sublist(8, 8 + tagLength), allowMalformed: true),
      outputRate:
          bytes[_outputRateOffset] | (bytes[_outputRateOffset + 1] << 8),
      filterProfileIndex: bytes[_filterProfileOffset],
    );
  }

  ///
  /// The bytes to write to change the output rate only. It cannot be changed
  /// during a measurement, a recording or a synchronization. The
  /// characteristic must be read back to confirm the change.
  static Uint8List setOutputRate(int rateHz) {
    if (!validOutputRates.contains(rateHz)) {
      throw ArgumentError.value(rateHz, 'rateHz', 'Not a valid output rate');
    }
    final out = Uint8List(length);
    out[0] = visitOutputRate;
    out[_outputRateOffset] = rateHz & 0xFF;
    out[_outputRateOffset + 1] = rateHz >> 8;
    return out;
  }

  /// The bytes to write to make the LED of the sensor blink for 10 seconds
  static Uint8List identify() {
    final out = Uint8List(length);
    out[0] = visitIdentifying;
    out[1] = 0x01;
    return out;
  }
}

///
/// Battery characteristic (0x3001), 2 bytes, section 4.1 Table 21.
class DotBattery {
  /// In percent
  final int level;
  final bool isCharging;

  DotBattery({required this.level, required this.isCharging});

  factory DotBattery.parse(List<int> bytes) {
    if (bytes.length < 2) {
      throw DotFormatException('Battery must be 2 bytes long');
    }
    return DotBattery(level: bytes[0], isCharging: bytes[1] == 1);
  }
}
