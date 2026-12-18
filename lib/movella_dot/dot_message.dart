import 'dart:typed_data';

///
/// Generic message of the Movella DOT Message Service (0x7000).
///
/// Source: Movella DOT BLE Services Specifications, section 5.1.
/// Layout is `MID (1) | LEN (1) | DATA (LEN) | CHECKSUM (1)`, little-endian.
/// The sum of all the bytes, checksum included, is 0x00 modulo 256.
class DotMessage {
  static const midRecording = 0x01;
  static const midSynchronization = 0x02;
  static const midConfiguration = 0x03;

  /// Maximum number of bytes in the DATA field
  static const maxDataLength = 157;

  final int mid;
  final Uint8List data;

  DotMessage({required this.mid, required List<int> data})
      : data = Uint8List.fromList(data) {
    if (data.length > maxDataLength) {
      throw DotFormatException('DATA is limited to $maxDataLength bytes');
    }
  }

  ///
  /// The value of the checksum byte that makes the sum of [bytes] and the
  /// checksum itself equal to zero modulo 256.
  static int checksum(Iterable<int> bytes) {
    var sum = 0;
    for (final byte in bytes) {
      sum += byte;
    }
    return (-sum) & 0xFF;
  }

  Uint8List toBytes() {
    final out = Uint8List(data.length + 3);
    out[0] = mid;
    out[1] = data.length;
    out.setRange(2, 2 + data.length, data);
    out[out.length - 1] = checksum(out.take(out.length - 1));
    return out;
  }

  ///
  /// Parse a message. Bytes after the checksum are ignored as the
  /// characteristics of the Message Service are declared 160 bytes long.
  factory DotMessage.parse(List<int> bytes) {
    if (bytes.length < 3) throw DotFormatException('Message is too short');
    final length = bytes[1];
    final end = 2 + length;
    if (bytes.length < end + 1) {
      throw DotFormatException(
          'Message is truncated (LEN=$length, received ${bytes.length} bytes)');
    }
    if (checksum(bytes.take(end)) != bytes[end]) {
      throw DotFormatException('Invalid checksum');
    }
    return DotMessage(mid: bytes[0], data: bytes.sublist(2, end));
  }
}

class DotFormatException implements Exception {
  final String message;
  DotFormatException(this.message);

  @override
  String toString() => 'DotFormatException: $message';
}
