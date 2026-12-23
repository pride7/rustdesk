// Not in upstream RustDesk. The picture of a peer on the home page: its
// wallpaper as last seen in a session, or a painted one per platform.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:path_provider/path_provider.dart';

const _kMaxCoverBytes = 256 * 1024;

// Sessions of a phone save covers in this isolate, those of a computer in the
// isolate of their own window.
final _saved = ValueNotifier<int>(0);

Future<File?> _coverFile(String peerId) async {
  // An id may hold a server address and a key.
  final name = peerId.replaceAllMapped(RegExp('[^A-Za-z0-9_-]'),
      (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16)}');
  if (kIsWeb || name.isEmpty || name.length > 200) return null;
  final dir = await getApplicationSupportDirectory();
  return File('${dir.path}/peer-covers/cover-$name.jpg');
}

bool _isJpeg(Uint8List data) =>
    data.length > 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF;

Future<void> savePeerCover(String peerId, Uint8List jpeg) async {
  if (jpeg.length > _kMaxCoverBytes || !_isJpeg(jpeg)) {
    debugPrint('Refused a cover of ${jpeg.length} bytes');
    return;
  }
  try {
    final file = await _coverFile(peerId);
    if (file == null) return;
    await file.parent.create(recursive: true);
    // The home page may be reading the old one.
    final part = File('${file.path}.part');
    await part.writeAsBytes(jpeg, flush: true);
    await part.rename(file.path);
    _saved.value++;
  } catch (e) {
    debugPrint('Failed to save a cover: $e');
  }
}

Future<Uint8List?> loadPeerCover(String peerId) async {
  try {
    final file = await _coverFile(peerId);
    if (file == null || !await file.exists()) return null;
    if (await file.length() > _kMaxCoverBytes) return null;
    final data = await file.readAsBytes();
    return _isJpeg(data) ? data : null;
  } catch (e) {
    debugPrint('Failed to load a cover: $e');
    return null;
  }
}

/// Fills its parent where [width] or [height] is not given.
class PeerCover extends StatefulWidget {
  final String peerId;
  final String platform;
  final double? width;
  final double? height;

  const PeerCover(
      {Key? key,
      required this.peerId,
      required this.platform,
      this.width,
      this.height})
      : super(key: key);

  @override
  State<PeerCover> createState() => _PeerCoverState();
}

class _PeerCoverState extends State<PeerCover> with WidgetsBindingObserver {
  Uint8List? _jpeg;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _saved.addListener(_load);
    _load();
  }

  @override
  void didUpdateWidget(PeerCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peerId != widget.peerId) {
      _jpeg = null;
      _loaded = false;
      _load();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _saved.removeListener(_load);
    super.dispose();
  }

  // Back from the window of a session, which may have saved a new one.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final id = widget.peerId;
    final jpeg = await loadPeerCover(id);
    if (!mounted || id != widget.peerId) return;
    if (_loaded && listEquals(jpeg, _jpeg)) return;
    setState(() {
      _jpeg = jpeg;
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final jpeg = _jpeg;
    final Widget child;
    if (!_loaded) {
      child = const SizedBox.expand();
    } else if (jpeg == null) {
      child = _painted();
    } else {
      final width = widget.width;
      child = Image.memory(
        jpeg,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        cacheWidth: width == null
            ? null
            : (width * MediaQuery.devicePixelRatioOf(context)).ceil(),
        frameBuilder: (context, child, frame, synchronous) => synchronous
            ? child
            : AnimatedOpacity(
                opacity: frame == null ? 0 : 1,
                duration: const Duration(milliseconds: 180),
                child: child,
              ),
        errorBuilder: (_, __, ___) => _painted(),
      );
    }
    return SizedBox(width: widget.width, height: widget.height, child: child);
  }

  Widget _painted() => RepaintBoundary(
        child: CustomPaint(
          painter: _CoverPainter(
              widget.peerId.codeUnits
                  .fold(7, (h, c) => (h * 31 + c) & 0x3fffffff),
              widget.platform),
          child: const SizedBox.expand(),
        ),
      );
}

// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864.
class _CoverPainter extends CustomPainter {
  final int seed;
  final String platform;
  _CoverPainter(this.seed, this.platform);

  static const _palettes = <String, List<Color>>{
    kPeerPlatformWindows: [
      Color(0xFFB9CBE0),
      Color(0xFF6E9BD8),
      Color(0xFF1F5FD6),
      Color(0xFF0E3A9E),
    ],
    kPeerPlatformMacOS: [
      Color(0xFFF1D3DC),
      Color(0xFFD98BB8),
      Color(0xFF8A5AD0),
      Color(0xFF3B2A86),
    ],
    kPeerPlatformLinux: [
      Color(0xFFF3D9C4),
      Color(0xFFE79A6B),
      Color(0xFFC2544A),
      Color(0xFF6B2A4A),
    ],
    kPeerPlatformAndroid: [
      Color(0xFFCFE7DA),
      Color(0xFF6CB7A0),
      Color(0xFF237A6B),
      Color(0xFF0F3F44),
    ],
  };
  static const _otherPalette = [
    Color(0xFFD5DAE3),
    Color(0xFF9AA7BD),
    Color(0xFF5B6B8C),
    Color(0xFF2B3550),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final random = math.Random(seed);
    final p = _palettes[platform] ?? _otherPalette;
    final rect = Offset.zero & size;
    canvas.clipRect(rect);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p[0], Color.lerp(p[0], p[1], 0.5)!],
        ).createShader(rect),
    );
    for (var i = 0; i < 7; i++) {
      final path = Path();
      final baseY = size.height * (0.25 + 0.1 * i + random.nextDouble() * 0.1);
      final amp = size.height * (0.12 + random.nextDouble() * 0.18);
      final phase = random.nextDouble() * math.pi * 2;
      final thickness = size.height * (0.08 + random.nextDouble() * 0.12);
      path.moveTo(-20, baseY);
      for (double x = -20; x <= size.width + 20; x += 8) {
        path.lineTo(
            x, baseY + math.sin(x / size.width * math.pi * 1.6 + phase) * amp);
      }
      for (double x = size.width + 20; x >= -20; x -= 8) {
        path.lineTo(
            x,
            baseY +
                thickness +
                math.sin(x / size.width * math.pi * 1.6 + phase + 0.5) *
                    amp *
                    0.9);
      }
      path.close();
      canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            colors: [
              p[1 + i % 3].withOpacity(0.85),
              p[1 + (i + 1) % 3].withOpacity(0.55),
            ],
          ).createShader(rect),
      );
    }
  }

  @override
  bool shouldRepaint(_CoverPainter old) =>
      old.seed != seed || old.platform != platform;
}
