import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Android/iOS/desktop: encodes RGBA pixels as JPEG on a background isolate
/// so the UI stays responsive.
Future<Uint8List> encodeRgbaAsJpeg(
  Uint8List rgba,
  int width,
  int height, {
  int quality = 90,
}) {
  return compute(_encode, (rgba, width, height, quality));
}

Uint8List _encode((Uint8List, int, int, int) args) {
  final (rgba, width, height, quality) = args;
  // fromBytes reads the whole buffer, so a view into a larger one is copied.
  final pixels = rgba.offsetInBytes == 0 &&
          rgba.lengthInBytes == rgba.buffer.lengthInBytes
      ? rgba
      : Uint8List.fromList(rgba);
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: pixels.buffer,
    numChannels: 4,
  );
  return img.encodeJpg(image, quality: quality);
}
