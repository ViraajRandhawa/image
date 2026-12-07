import 'package:image/image.dart';
import 'package:test/test.dart';

void main() {
  group('Pixel.isValid', () {
    for (final format in Format.values) {
      test('covers the whole image for ${format.name}', () {
        final image = Image(width: 5, height: 3, format: format);
        for (final p in image) {
          expect(p.isValid, isTrue, reason: '${p.x},${p.y}');
        }

        final p = image.getPixel(0, 0);
        for (final (x, y) in [(-1, 0), (0, -1), (5, 0), (0, 3)]) {
          p.setPosition(x, y);
          expect(p.isValid, isFalse, reason: '$x,$y');
        }
      });
    }

    test('lets separableConvolution filter a one pixel wide image', () {
      final image = Image(width: 1, height: 5)
        ..setPixelRgb(0, 2, 255, 255, 255);
      gaussianBlur(image, radius: 1);
      expect(image.getPixel(0, 2).r, lessThan(255));
      expect(image.getPixel(0, 1).r, greaterThan(0));
    });
  });
}
