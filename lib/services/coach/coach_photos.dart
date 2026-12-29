import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';

import 'coach_request.dart';

/// Photos of a program, for the Coach to copy. Picked by the user, sent with
/// one message, and never stored.
abstract final class CoachPhotos {
  static const int maxPhotos = 3;

  /// Sent as it is up to this size. A request can carry about 20 MB, and
  /// base64 adds a third.
  static const int maxBytes = 3 * 1024 * 1024;

  /// The longest side of a photo made smaller. A page of small print is still
  /// sharp at this size.
  static const int maxSide = 1600;

  static const Map<String, String> _types = {
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
    'heic': 'image/heic',
    'heif': 'image/heif',
  };

  /// Opens the system picker. Returns at most [room] photos: none when the
  /// user backed out, and fewer than they chose when some can't be read.
  static Future<({List<CoachImage> photos, bool skipped})> pick(
    int room,
  ) async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    final photos = <CoachImage>[];
    for (final file in files.take(room)) {
      final photo = await prepare(file.name, await file.readAsBytes());
      if (photo != null) photos.add(photo);
    }
    return (photos: photos, skipped: photos.length < files.length);
  }

  /// [bytes] ready to send: as they are when small enough and in a format
  /// Google reads, otherwise drawn again smaller. Null when it isn't a photo
  /// this phone can open.
  static Future<CoachImage?> prepare(String name, Uint8List bytes) async {
    final type = _types[name.split('.').last.toLowerCase()];
    if (type != null && bytes.length <= maxBytes) {
      return CoachImage(bytes: bytes, mimeType: type);
    }
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final wide = descriptor.width >= descriptor.height;
      final longest = wide ? descriptor.width : descriptor.height;
      final side = longest > maxSide ? maxSide : longest;
      codec = await descriptor.instantiateCodec(
        targetWidth: wide ? side : null,
        targetHeight: wide ? null : side,
      );
      image = (await codec.getNextFrame()).image;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data == null
          ? null
          : CoachImage(
            bytes: data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            ),
            mimeType: 'image/png',
          );
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}
