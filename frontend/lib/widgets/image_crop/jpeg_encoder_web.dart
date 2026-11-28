import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Web: lets the browser's own encoder write the JPEG through a canvas —
/// far faster than encoding in Dart, which would run on the UI thread here.
Future<Uint8List> encodeRgbaAsJpeg(
  Uint8List rgba,
  int width,
  int height, {
  int quality = 90,
}) async {
  final canvas = web.HTMLCanvasElement()
    ..width = width
    ..height = height;
  final ctx = canvas.getContext('2d') as web.CanvasRenderingContext2D;
  final pixels = Uint8ClampedList.view(
    rgba.buffer,
    rgba.offsetInBytes,
    rgba.lengthInBytes,
  );
  ctx.putImageData(web.ImageData(pixels.toJS, width, height.toJS), 0, 0);
  final dataUrl = canvas.toDataURL('image/jpeg', (quality / 100).toJS);
  return base64Decode(dataUrl.substring(dataUrl.indexOf(',') + 1));
}
