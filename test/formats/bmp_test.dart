import 'dart:io';
import 'dart:typed_data';
import 'package:image/image.dart';
import 'package:test/test.dart';

import '../_test_util.dart';

void main() {
  group('Format', () {
    group('bmp', () {
      final dir = Directory('test/_data/bmp');
      final files = dir.listSync().whereType<File>();
      for (var f in files.whereType<File>()) {
        if (!f.path.endsWith('.bmp')) {
          continue;
        }

        final name = f.uri.pathSegments.last;
        test(name, () async {
          final image = await (Command()
                ..decodeBmp(f.readAsBytesSync())
                ..writeToFile('$testOutputPath/bmp/$name.bmp'))
              .getImage();
          expect(image, isNotNull);

          final image2 = await (Command()
                ..decodeBmpFile('$testOutputPath/bmp/$name.bmp')
                ..writeToFile('$testOutputPath/bmp/${name}2.bmp'))
              .getImage();
          expect(image2, isNotNull);

          testImageEquals(image2!, image!);
        });
      }

      // Issue #729: a non-BMP file that merely starts with the 'BM' signature
      // should be rejected rather than misdetected as a BMP and crashing.
      test('rejects a non-BMP file with a BM signature', () {
        final notBmp = Uint8List.fromList([
          0x42, 0x4d, 0x4c, 0x00, 0x00, 0x00, 0x00, 0x00, //
          0x00, 0x00, 0x1a, 0x00, 0x00, 0x00, 0x0c, 0x00, //
          0x18, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, //
        ]);
        expect(decodeBmp(notBmp), isNull);
        expect(() => decodeImage(notBmp), returnsNormally);
      });

      test('encodes 24-bit RGB as BI_RGB with padded BGR rows', () {
        final image = Image(width: 2, height: 2)
          ..setPixelRgb(0, 0, 1, 2, 3)
          ..setPixelRgb(1, 0, 4, 5, 6)
          ..setPixelRgb(0, 1, 7, 8, 9)
          ..setPixelRgb(1, 1, 10, 11, 12);
        final bmp = encodeBmp(image);
        final header = ByteData.sublistView(bmp);
        expect(header.getUint16(28, Endian.little), 24);
        expect(header.getUint32(30, Endian.little), 0); // BI_RGB
        expect(bmp.sublist(54, 70), everyElement(0)); // V5 channel masks

        // Each bottom-up row has two BGR triples and two padding bytes.
        final offset = header.getUint32(10, Endian.little);
        expect(header.getInt32(22, Endian.little), 2);
        expect(header.getUint32(34, Endian.little), 16);
        expect(bmp.length, offset + 16);
        expect(bmp.sublist(offset, offset + 8), [9, 8, 7, 12, 11, 10, 0, 0]);
        expect(bmp.sublist(offset + 8, offset + 16), [3, 2, 1, 6, 5, 4, 0, 0]);
      });

      test('encodes 32-bit RGBA with bitfields and alpha', () {
        final image = Image(width: 1, height: 1, numChannels: 4)
          ..setPixelRgba(0, 0, 12, 34, 56, 78);
        final bmp = encodeBmp(image);
        final header = ByteData.sublistView(bmp);
        expect(header.getUint16(28, Endian.little), 32);
        expect(header.getUint32(30, Endian.little), 3); // BI_BITFIELDS
        expect(header.getUint32(66, Endian.little), 0xff000000); // alpha mask
        testImageEquals(image, decodeBmp(bmp)!);
      });

      test('uint1', () async {
        await (Command()
              ..createImage(width: 256, height: 256)
              ..filter((image) {
                for (final p in image) {
                  p
                    ..r = p.x % 255
                    ..g = p.y % 255;
                }
                return image;
              })
              ..grayscale()
              ..quantize(numberOfColors: 2, dither: DitherKernel.floydSteinberg)
              ..convert(format: Format.uint1, withPalette: true)
              ..writeToFile('$testOutputPath/bmp/bmp_1.bmp'))
            .execute();
      });

      test('uint4', () async {
        await (Command()
              ..createImage(width: 256, height: 256, format: Format.uint4)
              ..filter((image) {
                for (final p in image) {
                  p
                    ..r = p.x ~/ p.maxChannelValue
                    ..g = p.y ~/ p.maxChannelValue
                    ..a = p.maxChannelValue - (p.y ~/ p.maxChannelValue);
                }
                return image;
              })
              ..writeToFile('$testOutputPath/bmp/bmp_16.bmp'))
            .execute();
      });
    });

    test('8-bit grayscale round trip', () {
      final img = Image(width: 4, height: 2, numChannels: 1);
      for (final p in img) {
        p.r = p.x * 60 + p.y;
      }
      final original = img.clone();
      final bmp = encodeBmp(img);
      final header = ByteData.sublistView(bmp);
      expect(header.getUint16(28, Endian.little), 8);
      expect(header.getUint32(30, Endian.little), 0); // BI_RGB
      final back = decodeBmp(bmp)!;
      testImageEquals(img, original);
      for (final p in back) {
        final v = p.x * 60 + p.y;
        expect([p.r, p.g, p.b], equals([v, v, v]));
      }
    });

    group('bmp RLE', () {
      test('RLE8 runs, absolute mode, end of line, delta, end of bitmap', () {
        final bmp = _rleBmp(5, 4, 8, 1, [
          2, 1, 0, 3, 2, 3, 4, 0, 0, 0, // runs and padded absolute run
          1, 5, 0, 0, // early end of line
          1, 6, 0, 2, 2, 1, 2, 7, // delta 2 right and 1 up
          0, 1, // end of bitmap
        ]);
        expect(
            _indices(decodeBmp(bmp)!),
            equals([
              [0, 0, 0, 7, 7],
              [6, 0, 0, 0, 0],
              [5, 0, 0, 0, 0],
              [1, 1, 2, 3, 4],
            ]));
      });

      test('RLE8 with forceRgba', () {
        final bmp = _rleBmp(3, 1, 8, 1, [1, 4, 0, 2, 1, 0, 0, 1]);
        final image = BmpDecoder(forceRgba: true).decode(bmp)!;
        expect(image.numChannels, 4);
        expect([for (final p in image) p.toList()],
            equals([_rgba(4), _rgba(0), _rgba(0)]));
      });

      test('RLE4 runs, absolute mode, end of line, delta, end of bitmap', () {
        final bmp = _rleBmp(7, 3, 4, 2, [
          4, 0x12, 0, 3, 0x34, 0x50, 0, 0, // alternating run, absolute run
          0, 5, 0x56, 0x7a, 0xb0, 0, 2, 0x89, 0, 0, // padded absolute run
          1, 0xc0, 0, 2, 3, 0, 1, 0xd0, 0, 1, // delta 3 right
        ]);
        final image = decodeBmp(bmp)!;
        expect(image.format, Format.uint4);
        expect(
            _indices(image),
            equals([
              [12, 0, 0, 0, 13, 0, 0],
              [5, 6, 7, 10, 11, 8, 9],
              [1, 2, 1, 2, 3, 4, 5],
            ]));
      });

      test('top-down RLE8', () {
        final bmp = _rleBmp(4, -2, 8, 1, [0, 4, 1, 2, 3, 4, 0, 0, 4, 9, 0, 1]);
        expect(
            _indices(decodeBmp(bmp)!),
            equals([
              [1, 2, 3, 4],
              [9, 9, 9, 9],
            ]));
      });

      test('RLE data without an end of bitmap marker', () {
        for (final data in [
          [2, 1, 0, 0, 2, 2, 0, 0],
          [2, 1, 0, 0, 2, 2],
        ]) {
          expect(
              _indices(decodeBmp(_rleBmp(2, 2, 8, 1, data))!),
              equals([
                [2, 2],
                [1, 1],
              ]));
        }
      });

      test('RLE pixels outside the image are ignored', () {
        final bmp = _rleBmp(3, 2, 8, 1, [
          5, 1, 0, 0, // run longer than the row
          0, 4, 1, 2, 3, 4, // absolute run longer than the row
          0, 2, 5, 5, 1, 2, // delta out of the image
          0, 1,
        ]);
        expect(
            _indices(decodeBmp(bmp)!),
            equals([
              [1, 2, 3],
              [1, 1, 1],
            ]));
      });

      test('truncated RLE data throws', () {
        for (final data in [
          [0, 5, 1, 2], // absolute run
          [0, 2, 1], // delta
          [2, 1, 3], // run
        ]) {
          expect(
              () => decodeBmp(_rleBmp(4, 2, 8, 1, data)),
              throwsA(isA<ImageException>().having(
                  (e) => e.message, 'message', 'Truncated BMP rle8 data')));
        }
      });

      test('RLE with the wrong bits per pixel throws', () {
        expect(() => decodeBmp(_rleBmp(2, 1, 4, 1, [2, 1, 0, 1])),
            throwsA(isA<ImageException>()));
        expect(() => decodeBmp(_rleBmp(2, 1, 8, 2, [2, 1, 0, 1])),
            throwsA(isA<ImageException>()));
      });

      test('RLE respects maxPixels', () {
        final bmp = _rleBmp(5, 4, 8, 1, [5, 1, 0, 1]);
        expect(() => BmpDecoder(maxPixels: 19).decode(bmp),
            throwsA(isA<ImageException>()));
        expect(BmpDecoder(maxPixels: 20).decode(bmp), isNotNull);
      });
    });
  });
}

/// A BMP with a BITMAPINFOHEADER, the 16 colors of [_rgba] and the given
/// pixel [data], compressed with RLE8 ([compression] 1) or RLE4 (2).
Uint8List _rleBmp(
    int width, int height, int bitsPerPixel, int compression, List<int> data) {
  const numColors = 16;
  const offset = 14 + 40 + 4 * numColors;
  final bytes = ByteData(offset + data.length)
    ..setUint8(0, 0x42) // BM
    ..setUint8(1, 0x4d)
    ..setUint32(2, offset + data.length, Endian.little)
    ..setUint32(10, offset, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, width, Endian.little)
    ..setInt32(22, height, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, bitsPerPixel, Endian.little)
    ..setUint32(30, compression, Endian.little)
    ..setUint32(34, data.length, Endian.little)
    ..setUint32(46, numColors, Endian.little);
  for (var i = 0; i < numColors; ++i) {
    final c = _rgba(i);
    bytes
      ..setUint8(54 + i * 4, c[2])
      ..setUint8(55 + i * 4, c[1])
      ..setUint8(56 + i * 4, c[0]);
  }
  return bytes.buffer.asUint8List()..setAll(offset, data);
}

List<int> _rgba(int index) => [index * 10, 100 + index, 255 - index, 255];

List<List<int>> _indices(Image image) => [
      for (var y = 0; y < image.height; ++y)
        [
          for (var x = 0; x < image.width; ++x)
            image.getPixel(x, y).index.toInt()
        ]
    ];
