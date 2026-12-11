import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// The free-cell image travels inside the game as a small PNG `data:` URI.
///
/// A link to another site breaks for some players (that site may block their
/// network, demand a login, or go offline) and lets that site log the IP of
/// everyone in the room. A copy inside the game has neither problem.
const int kMaxEmbeddedImageChars = 150000;

final RegExp _dataImage = RegExp(
  r'^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$',
);

/// [s] is an image embedded with [embedImage] (or any small base64 image).
bool isDataImage(String s) =>
    s.length <= kMaxEmbeddedImageChars && _dataImage.hasMatch(s);

final Map<String, Uint8List> _decoded = {};

/// Bytes of a `data:` image, decoded once per URI.
Uint8List? dataImageBytes(String uri) {
  if (!isDataImage(uri)) return null;
  return _decoded[uri] ??= base64Decode(uri.substring(uri.indexOf(',') + 1));
}

/// Shrinks [bytes] (any format the browser decodes) to a PNG whose longest
/// side is at most [maxSide] and returns it as a `data:` URI.
/// Throws [FormatException] when it is not an image or stays too big.
Future<String> embedImage(Uint8List bytes, {int maxSide = 256}) async {
  for (final side in [maxSide, 160, 96]) {
    final uri = await _encode(bytes, side);
    if (uri.length <= kMaxEmbeddedImageChars) return uri;
  }
  throw const FormatException('Imagem grande demais');
}

Future<String> _encode(Uint8List bytes, int maxSide) async {
  // ImageDescriptor is not implemented on the web: decode once for the size,
  // then again at the target size.
  final ui.Image full;
  try {
    full = await _decode(bytes);
  } on Object {
    throw const FormatException('Não é uma imagem');
  }
  final w = full.width;
  final h = full.height;
  full.dispose();
  final scale = w >= h ? maxSide / w : maxSide / h;
  final img = scale < 1
      ? await _decode(
          bytes,
          width: (w * scale).round().clamp(1, maxSide),
          height: (h * scale).round().clamp(1, maxSide),
        )
      : await _decode(bytes);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  if (png == null) throw const FormatException('Não é uma imagem');
  return 'data:image/png;base64,${base64Encode(png.buffer.asUint8List())}';
}

Future<ui.Image> _decode(Uint8List bytes, {int? width, int? height}) async {
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: width,
    targetHeight: height,
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}
