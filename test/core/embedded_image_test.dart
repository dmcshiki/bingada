import 'package:flutter_test/flutter_test.dart';
import 'package:tokingo/core/ui/embedded_image.dart';

void main() {
  test('only small embedded png/jpeg/webp count as free-cell images', () {
    expect(isDataImage('data:image/png;base64,iVBORw0KGgo='), isTrue);
    expect(isDataImage('https://blog.example/logo.png'), isFalse);
    expect(isDataImage('data:image/svg+xml;base64,AAAA'), isFalse);
    expect(isDataImage('data:image/png;base64,<script>'), isFalse);
    expect(
      isDataImage('data:image/png;base64,${'A' * kMaxEmbeddedImageChars}'),
      isFalse,
    );
  });
}
