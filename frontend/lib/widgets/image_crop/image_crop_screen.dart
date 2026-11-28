import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/glass_toast.dart';
import 'jpeg_encoder_io.dart'
    if (dart.library.js_interop) 'jpeg_encoder_web.dart';

/// True when [bytes] start with the PNG signature.
bool isPngBytes(Uint8List bytes) =>
    bytes.length > 4 &&
    bytes[0] == 0x89 &&
    bytes[1] == 0x50 &&
    bytes[2] == 0x4E &&
    bytes[3] == 0x47;

/// A crop shape the user can choose when the caller hasn't locked one.
/// A null [value] means "Full": the frame takes the image's own shape, so
/// the whole picture is kept unless the user zooms in.
class _CropRatio {
  final String label;
  final IconData icon;
  final double? value;

  const _CropRatio(this.label, this.icon, this.value);
}

const List<_CropRatio> _kCropRatios = [
  _CropRatio('Full', Icons.fullscreen_rounded, null),
  _CropRatio('1:1', Icons.crop_square_rounded, 1),
  _CropRatio('4:3', Icons.crop_landscape_rounded, 4 / 3),
  _CropRatio('3:4', Icons.crop_portrait_rounded, 3 / 4),
  _CropRatio('16:9', Icons.crop_16_9_rounded, 16 / 9),
];

const double _kMinZoom = 1;
const double _kMaxZoom = 6;
const double _kZoomStep = 1.25;

/// Full-screen crop editor. The frame stays put; the user drags, pinches,
/// scrolls or uses the zoom controls to place the picture inside it. Pops
/// with the cropped image bytes (PNG stays PNG, anything else becomes JPEG),
/// or null on cancel.
///
/// Everything on screen is drawn from one decoded [ui.Image] on a canvas, so
/// moving, zooming and rotating cost only a repaint; the image is encoded
/// once, when Done is pressed.
class ImageCropScreen extends StatefulWidget {
  final Uint8List bytes;

  /// Locks the frame to a square with a round guide (profile photos).
  final bool circle;

  /// Locks the frame to this width / height ratio. Ignored with [circle].
  final double? aspectRatio;

  /// The saved image's longest side never exceeds this.
  final int maxOutputSide;

  const ImageCropScreen({
    super.key,
    required this.bytes,
    this.circle = false,
    this.aspectRatio,
    this.maxOutputSide = 2048,
  });

  @override
  State<ImageCropScreen> createState() => _ImageCropScreenState();
}

class _ImageCropScreenState extends State<ImageCropScreen> {
  ui.Image? _image;
  late final bool _keepPng = isPngBytes(widget.bytes);

  int _turns = 0; // clockwise quarter turns
  late double? _ratio = _initialRatio;
  double _zoom = _kMinZoom;

  /// The point of the (rotated) image at the frame's centre, in image
  /// pixels; null means the image's own centre.
  Offset? _center;

  Size _viewport = Size.zero;
  bool _cropping = false;

  double _gestureStartZoom = _kMinZoom;
  Offset _lastFocal = Offset.zero;
  Offset _doubleTapAt = Offset.zero;

  double? get _initialRatio => widget.circle ? 1 : widget.aspectRatio;
  bool get _ratioLocked => widget.circle || widget.aspectRatio != null;
  bool get _ready => _image != null && !_cropping;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  /// Decodes with the platform's own image decoder — fast, and off the Dart
  /// thread — rather than in Dart.
  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() => _image = frame.image);
    } catch (_) {
      if (!mounted) return;
      ToastService.show(
        title: 'Image Error',
        message: 'Could not open this image. Try another one.',
        type: ToastType.error,
      );
      Navigator.of(context).pop();
    }
  }

  // ---- Geometry ----------------------------------------------------------

  /// Image size after rotation, in image pixels.
  Size get _source {
    final image = _image!;
    final w = image.width.toDouble();
    final h = image.height.toDouble();
    return _turns.isOdd ? Size(h, w) : Size(w, h);
  }

  double get _aspect => _ratio ?? _source.width / _source.height;

  /// The crop frame, centred in the viewport.
  Rect get _frame {
    const margin = 20.0;
    final availW = math.max(1.0, _viewport.width - margin * 2);
    final availH = math.max(1.0, _viewport.height - margin * 2);
    var w = availW;
    var h = w / _aspect;
    if (h > availH) {
      h = availH;
      w = h * _aspect;
    }
    return Rect.fromCenter(
      center: _viewport.center(Offset.zero),
      width: w,
      height: h,
    );
  }

  /// Screen pixels per image pixel at zoom 1: the image just covers the frame.
  double get _baseScale {
    final frame = _frame;
    final source = _source;
    return math.max(frame.width / source.width, frame.height / source.height);
  }

  double get _scale => _baseScale * _zoom;

  Offset get _currentCenter => _center ?? _source.center(Offset.zero);

  /// Keeps the frame inside the image, so the crop never shows empty space.
  Offset _clampCenter(Offset center, double scale) {
    final frame = _frame;
    final source = _source;
    final halfW = math.min(frame.width / (2 * scale), source.width / 2);
    final halfH = math.min(frame.height / (2 * scale), source.height / 2);
    return Offset(
      center.dx.clamp(halfW, source.width - halfW),
      center.dy.clamp(halfH, source.height - halfH),
    );
  }

  // ---- Interaction -------------------------------------------------------

  /// Zooms to [zoom], keeping the image point under [focal] (screen
  /// position; defaults to the frame centre) where it is.
  void _zoomTo(double zoom, {Offset? focal}) {
    if (_image == null) return;
    final frame = _frame;
    final target = zoom.clamp(_kMinZoom, _kMaxZoom);
    final focus = focal ?? frame.center;
    final point = _currentCenter + (focus - frame.center) / _scale;
    final newScale = _baseScale * target;
    setState(() {
      _zoom = target;
      _center = _clampCenter(point - (focus - frame.center) / newScale, newScale);
    });
  }

  void _onScaleStart(ScaleStartDetails details) {
    _gestureStartZoom = _zoom;
    _lastFocal = details.localFocalPoint;
  }

  /// One handler for drag and pinch: the image point that was under the
  /// fingers stays under them while they move and spread.
  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (_image == null) return;
    final frame = _frame;
    final zoom = (_gestureStartZoom * details.scale).clamp(_kMinZoom, _kMaxZoom);
    final newScale = _baseScale * zoom;
    final point = _currentCenter + (_lastFocal - frame.center) / _scale;
    final center = point - (details.localFocalPoint - frame.center) / newScale;
    _lastFocal = details.localFocalPoint;
    setState(() {
      _zoom = zoom;
      _center = _clampCenter(center, newScale);
    });
  }

  /// Mouse wheel / trackpad scroll zooms on web and desktop.
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      _zoomTo(
        _zoom * math.exp(-event.scrollDelta.dy / 400),
        focal: event.localPosition,
      );
    }
  }

  void _onDoubleTap() {
    _zoomTo(_zoom > 1.05 ? _kMinZoom : 2.5, focal: _doubleTapAt);
  }

  void _rotate({required bool clockwise}) {
    if (_image == null) return;
    setState(() {
      _turns = (_turns + (clockwise ? 1 : 3)) % 4;
      _zoom = _kMinZoom;
      _center = null;
    });
  }

  void _setRatio(double? ratio) {
    if (_image == null) return;
    setState(() {
      _ratio = ratio;
      if (_center != null) _center = _clampCenter(_center!, _scale);
    });
  }

  void _reset() {
    if (_image == null) return;
    setState(() {
      _turns = 0;
      _ratio = _initialRatio;
      _zoom = _kMinZoom;
      _center = null;
    });
  }

  // ---- Output ------------------------------------------------------------

  Future<void> _done() async {
    final image = _image;
    if (image == null || _cropping) return;
    setState(() => _cropping = true);

    try {
      final frame = _frame;
      final scale = _scale;
      final crop = Rect.fromCenter(
        center: _currentCenter,
        width: frame.width / scale,
        height: frame.height / scale,
      );
      final outScale = math.min(
        1.0,
        widget.maxOutputSide / math.max(crop.width, crop.height),
      );
      final outW = math.max(1, (crop.width * outScale).round());
      final outH = math.max(1, (crop.height * outScale).round());

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      // JPEG has no transparency; lay the picture on white, not black.
      if (!_keepPng) canvas.drawColor(Colors.white, BlendMode.src);
      canvas.scale(outW / crop.width, outH / crop.height);
      canvas.translate(-crop.left, -crop.top);
      _drawRotated(
        canvas,
        image,
        _turns,
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      final output = await picture.toImage(outW, outH);
      picture.dispose();

      final Uint8List bytes;
      if (_keepPng) {
        final data = await output.toByteData(format: ui.ImageByteFormat.png);
        bytes = data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } else {
        final data =
            await output.toByteData(format: ui.ImageByteFormat.rawRgba);
        bytes = await encodeRgbaAsJpeg(
          data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          outW,
          outH,
        );
      }
      output.dispose();

      if (!mounted) return;
      Navigator.of(context).pop(bytes);
    } catch (_) {
      if (!mounted) return;
      setState(() => _cropping = false);
      ToastService.show(
        title: 'Crop Failed',
        message: 'Could not crop this image. Try again.',
        type: ToastType.error,
      );
    }
  }

  // ---- UI ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.ink950,
      appBar: AppBar(
        backgroundColor: AppColors.ink950,
        foregroundColor: AppColors.kTextOnDark,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Cancel',
          icon: const Icon(Icons.close_rounded),
          onPressed: _cropping ? null : () => Navigator.of(context).pop(),
        ),
        title: Text(
          widget.circle ? 'Adjust Photo' : 'Crop Image',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.kGold,
                foregroundColor: Colors.white,
                disabledBackgroundColor: AppColors.kGold.withValues(alpha: 0.4),
                disabledForegroundColor: Colors.white70,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: _ready ? _done : null,
              icon: _cropping
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.check_rounded, size: 18),
              label: const Text(
                'Done',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(child: _buildEditor()),
            _buildToolbar(),
          ],
        ),
      ),
    );
  }

  Widget _buildEditor() {
    final image = _image;
    if (image == null) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.kGold),
      );
    }

    return LayoutBuilder(builder: (context, constraints) {
      _viewport = constraints.biggest;
      return Listener(
        onPointerSignal: _onPointerSignal,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onScaleStart: _onScaleStart,
          onScaleUpdate: _onScaleUpdate,
          onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
          onDoubleTap: _onDoubleTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.move,
            child: CustomPaint(
              size: _viewport,
              painter: _CropPainter(
                image: image,
                turns: _turns,
                frame: _frame,
                scale: _scale,
                center: _clampCenter(_currentCenter, _scale),
                circle: widget.circle,
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildToolbar() {
    final enabled = _ready;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: const BoxDecoration(
        color: AppColors.ink900,
        border: Border(top: BorderSide(color: AppColors.kPanelDarkBorder)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!_ratioLocked) ...[
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final ratio in _kCropRatios)
                      _RatioChip(
                        ratio: ratio,
                        selected: _ratio == ratio.value,
                        onTap: enabled ? () => _setRatio(ratio.value) : null,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
              ],

              // Zoom: out button, slider, in button, current level.
              Row(
                children: [
                  IconButton(
                    tooltip: 'Zoom out',
                    color: AppColors.kTextOnDark,
                    disabledColor: AppColors.kTextOnDarkMuted,
                    icon: const Icon(Icons.zoom_out_rounded),
                    onPressed: enabled && _zoom > _kMinZoom
                        ? () => _zoomTo(_zoom / _kZoomStep)
                        : null,
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: AppColors.kGold,
                        inactiveTrackColor: AppColors.kPanelDarkBorder,
                        thumbColor: AppColors.gold400,
                        overlayColor: AppColors.kGold.withValues(alpha: 0.2),
                        trackHeight: 3,
                      ),
                      child: Slider(
                        min: _kMinZoom,
                        max: _kMaxZoom,
                        value: _zoom.clamp(_kMinZoom, _kMaxZoom),
                        onChanged: enabled ? (v) => _zoomTo(v) : null,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Zoom in',
                    color: AppColors.kTextOnDark,
                    disabledColor: AppColors.kTextOnDarkMuted,
                    icon: const Icon(Icons.zoom_in_rounded),
                    onPressed: enabled && _zoom < _kMaxZoom
                        ? () => _zoomTo(_zoom * _kZoomStep)
                        : null,
                  ),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${(_zoom * 100).round()}%',
                      textAlign: TextAlign.end,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.kTextOnDarkMuted,
                      ),
                    ),
                  ),
                ],
              ),

              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _ToolButton(
                    icon: Icons.rotate_left_rounded,
                    label: 'Rotate left',
                    onTap: enabled ? () => _rotate(clockwise: false) : null,
                  ),
                  const SizedBox(width: 16),
                  _ToolButton(
                    icon: Icons.rotate_right_rounded,
                    label: 'Rotate right',
                    onTap: enabled ? () => _rotate(clockwise: true) : null,
                  ),
                  const SizedBox(width: 16),
                  _ToolButton(
                    icon: Icons.restart_alt_rounded,
                    label: 'Reset',
                    onTap: enabled ? _reset : null,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Drag to move · pinch, scroll or double-tap to zoom',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.kTextOnDarkMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Draws [image] turned [turns] clockwise quarter turns, with its rotated
/// top-left corner at the canvas origin.
void _drawRotated(Canvas canvas, ui.Image image, int turns, Paint paint) {
  final w = image.width.toDouble();
  final h = image.height.toDouble();
  canvas.save();
  switch (turns) {
    case 1:
      canvas.translate(h, 0);
      canvas.rotate(math.pi / 2);
    case 2:
      canvas.translate(w, h);
      canvas.rotate(math.pi);
    case 3:
      canvas.translate(0, w);
      canvas.rotate(-math.pi / 2);
  }
  canvas.drawImage(image, Offset.zero, paint);
  canvas.restore();
}

class _CropPainter extends CustomPainter {
  final ui.Image image;
  final int turns;
  final Rect frame;
  final double scale;
  final Offset center;
  final bool circle;

  _CropPainter({
    required this.image,
    required this.turns,
    required this.frame,
    required this.scale,
    required this.center,
    required this.circle,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // The picture, positioned so [center] sits at the frame centre.
    canvas.save();
    canvas.translate(frame.center.dx, frame.center.dy);
    canvas.scale(scale);
    canvas.translate(-center.dx, -center.dy);
    _drawRotated(
      canvas,
      image,
      turns,
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.restore();

    // Dim everything outside the frame.
    final mask = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size);
    circle ? mask.addOval(frame) : mask.addRect(frame);
    canvas.drawPath(mask, Paint()..color = const Color(0xB3000000));

    // Rule-of-thirds guides.
    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    canvas.save();
    if (circle) canvas.clipPath(Path()..addOval(frame));
    for (var i = 1; i < 3; i++) {
      final x = frame.left + frame.width * i / 3;
      final y = frame.top + frame.height * i / 3;
      canvas.drawLine(Offset(x, frame.top), Offset(x, frame.bottom), grid);
      canvas.drawLine(Offset(frame.left, y), Offset(frame.right, y), grid);
    }
    canvas.restore();

    // Frame outline, plus corner marks on a rectangular frame.
    final border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = Colors.white.withValues(alpha: 0.9);
    if (circle) {
      canvas.drawOval(frame, border);
    } else {
      canvas.drawRect(frame, border);
      final corner = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.square
        ..color = AppColors.gold400;
      final len = math.min(22.0, math.min(frame.width, frame.height) / 4);
      for (final (point, dx, dy) in [
        (frame.topLeft, 1.0, 1.0),
        (frame.topRight, -1.0, 1.0),
        (frame.bottomLeft, 1.0, -1.0),
        (frame.bottomRight, -1.0, -1.0),
      ]) {
        canvas.drawLine(point, point + Offset(len * dx, 0), corner);
        canvas.drawLine(point, point + Offset(0, len * dy), corner);
      }
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) =>
      old.image != image ||
      old.turns != turns ||
      old.frame != frame ||
      old.scale != scale ||
      old.center != center ||
      old.circle != circle;
}

class _RatioChip extends StatelessWidget {
  final _CropRatio ratio;
  final bool selected;
  final VoidCallback? onTap;

  const _RatioChip({
    required this.ratio,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.kGold : AppColors.ink800,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? AppColors.gold400 : AppColors.kPanelDarkBorder,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                ratio.icon,
                size: 16,
                color: selected ? Colors.white : AppColors.kTextOnDarkMuted,
              ),
              const SizedBox(width: 6),
              Text(
                ratio.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: selected ? Colors.white : AppColors.kTextOnDark,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  const _ToolButton({required this.icon, required this.label, this.onTap});

  @override
  Widget build(BuildContext context) {
    final color =
        onTap == null ? AppColors.kTextOnDarkMuted : AppColors.kTextOnDark;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(fontSize: 12, color: color)),
          ],
        ),
      ),
    );
  }
}
