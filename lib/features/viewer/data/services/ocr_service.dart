import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

/// 스캔한 PDF의 글자 인식(OCR).
///
/// [작동원리] pdfrx로 쪽을 그림으로 만들고, 앱에 내장된 한글 인식 모델(ML Kit)에 넘겨 글자를
/// 읽는다. 모두 기기 안에서 처리되며 인터넷을 쓰지 않는다. 결과는 저장하지 않는다.
class OcrService {
  static const _channel = MethodChannel('com.fadseclab.fadocx/ocr');

  /// 긴 변 기준 목표 픽셀 수. 작으면 글자가 뭉개지고 크면 느리고 메모리를 많이 쓴다.
  static const int targetLongSide = 2000;

  /// [pageNumber]는 1부터. 암호가 걸린 PDF는 [password]가 필요하다.
  static Future<String> recognizePage(PdfDocument doc, int pageNumber) async {
    final page = doc.pages[pageNumber - 1];
    final scale = targetLongSide / (page.width > page.height ? page.width : page.height);
    final w = (page.width * scale).round();
    final h = (page.height * scale).round();
    final img = await page.render(
      fullWidth: w.toDouble(),
      fullHeight: h.toDouble(),
    );
    if (img == null) return '';
    try {
      final Uint8List px = img.pixels;
      final text = await _channel.invokeMethod<String>('recognize', {
        'pixels': px,
        'width': img.width,
        'height': img.height,
      });
      return text ?? '';
    } finally {
      img.dispose();
    }
  }
}
