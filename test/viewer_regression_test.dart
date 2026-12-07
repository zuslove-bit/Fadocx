import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 성능 개선이 되돌려지지 않게 소스를 점검하는 회귀 테스트.
void main() {
  test('PDF 뷰어: 텍스트 추출이 페이지를 이미지로 렌더링하지 않는다', () {
    final s = File(
            'lib/features/viewer/presentation/widgets/modern_pdf_viewer.dart')
        .readAsStringSync();
    final start = s.indexOf('_extractAllPageTextsComprehensive');
    expect(start, greaterThanOrEqualTo(0));
    final body = s.substring(s.indexOf('{', s.indexOf(') async', start)));
    final end = body.indexOf('\n  }\n');
    expect(body.substring(0, end < 0 ? body.length : end),
        isNot(contains('.render(')));
  });

  test('LOKit: 이미지 PDF 변환에 PNG 압축 왕복이 없다', () {
    final s = File(
            'android/app/src/main/kotlin/com/fadseclab/fadocx/LOKitWrapper.kt')
        .readAsStringSync();
    final start = s.indexOf('fun saveAsImagePdf');
    expect(start, greaterThanOrEqualTo(0));
    final body = s.substring(start);
    expect(body, isNot(contains('Bitmap.CompressFormat.PNG')));
    expect(body, isNot(contains('BitmapFactory')));
  });

  test('엑셀 네이티브 파서: 빈 행을 건너뛰지 않고 열 폭·병합을 전달한다', () {
    final s = File(
            'android/app/src/main/kotlin/com/fadseclab/fadocx/NativeDocumentParser.kt')
        .readAsStringSync();
    expect(s, contains('colWidths'));
    expect(s, contains('merges'));
    expect(s, contains('lastRowNum'));
  });

  test('한글 뷰어: 확대 컨트롤러와 가로 보정이 연결되어 있다', () {
    final s = File('lib/features/viewer/presentation/widgets/hwp_viewer.dart')
        .readAsStringSync();
    expect(s, contains('RhwpViewerController'));
    expect(s, contains('PinchZoomDetector'));
    expect(s, contains('HwpxPageFixer'));
  });
}
