/// Browser-only ways to get image bytes (file picker, fetch by link).
/// The VM/test build gets stubs that return nothing.
library;

export 'image_source_stub.dart'
    if (dart.library.js_interop) 'image_source_web.dart';
