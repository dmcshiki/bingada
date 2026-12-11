import 'dart:typed_data';

/// No file picker outside the browser.
Future<Uint8List?> pickImageBytes() async => null;

/// No fetch outside the browser.
Future<Uint8List?> fetchImageBytes(String url) async => null;
