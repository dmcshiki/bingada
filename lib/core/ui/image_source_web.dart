import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Opens the browser file picker (images only) and returns the chosen
/// file's bytes, or null if nothing was chosen.
Future<Uint8List?> pickImageBytes() async {
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = 'image/png,image/jpeg,image/webp,image/gif';
  final done = Completer<Uint8List?>();
  input
    ..onchange = (web.Event _) {
      final file = input.files?.item(0);
      if (file == null) {
        done.complete(null);
        return;
      }
      file.arrayBuffer().toDart.then(
        (b) => done.complete(b.toDart.asUint8List()),
        onError: (Object _) => done.complete(null),
      );
    }.toJS
    ..oncancel = (web.Event _) {
      if (!done.isCompleted) done.complete(null);
    }.toJS
    ..click();
  return done.future;
}

/// Downloads [url] from this page. Null when the site refuses to share it
/// with other sites (no CORS), blocks this network or is offline.
Future<Uint8List?> fetchImageBytes(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https') return null;
  try {
    final res = await web.window
        .fetch(
          url.toJS,
          web.RequestInit(mode: 'cors', credentials: 'omit', cache: 'no-store'),
        )
        .toDart;
    if (!res.ok) return null;
    final buf = await res.arrayBuffer().toDart;
    return buf.toDart.asUint8List();
  } on Object {
    return null;
  }
}
