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

  test('한글 뷰어: 검색·쪽 이동·위치 기억이 연결되어 있다', () {
    final s = File('lib/features/viewer/presentation/widgets/hwp_viewer.dart')
        .readAsStringSync();
    expect(s, contains('findMatches'));
    expect(s, contains('ViewerPosition'));
    expect(s, contains('extractText'));
  });

  test('보안: 인터넷 권한이 제거되고 백업이 꺼져 있다', () {
    final s = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(s, contains('android.permission.INTERNET" tools:node="remove"'));
    expect(s, contains('android:allowBackup="false"'));
  });

  test('시작 시 임시 변환 파일 정리가 연결되어 있다', () {
    final s = File('lib/main.dart').readAsStringSync();
    expect(s, contains('TempCacheCleaner.clean'));
  });

  test('엑셀(xlsx/xls)은 이미지 PDF가 아니라 표 화면(parseXLSX)으로 연결된다', () {
    final s = File(
            'lib/features/viewer/presentation/providers/document_viewer_notifier.dart')
        .readAsStringSync();
    final i = s.indexOf("case 'xlsx':");
    expect(i, greaterThanOrEqualTo(0));
    final block = s.substring(i, s.indexOf("case 'csv':", i));
    expect(block, contains('repository.parseXLSX'));
    // 실패했을 때만 ODS(LibreOffice) 대체 경로가 있어야 한다.
    expect(block, contains('catch'));
  });

  test('엑셀 표 파싱 실패로 이미지 화면으로 대체될 때 이유를 알려 준다', () {
    final n = File(
            'lib/features/viewer/presentation/providers/document_viewer_notifier.dart')
        .readAsStringSync();
    final v = File('lib/features/viewer/presentation/screens/viewer_screen.dart')
        .readAsStringSync();
    expect(n, contains('ViewerDiagnostics.recordXlsxFallback'));
    expect(v, contains('ViewerDiagnostics.takeXlsxFallbackReason'));
  });

  test('암호 걸린 엑셀: 암호 오류 코드가 이미지 대체 없이 암호 입력으로 이어진다', () {
    final k = File('android/app/src/main/kotlin/com/fadseclab/fadocx/NativeDocumentParser.kt')
        .readAsStringSync();
    final n = File(
            'lib/features/viewer/presentation/providers/document_viewer_notifier.dart')
        .readAsStringSync();
    expect(k, contains('PASSWORD_REQUIRED'));
    expect(n, contains("e.code == 'PASSWORD_REQUIRED'"));
    expect(n, contains('loadWithPassword'));
    // 암호로 연 문서는 캐시에 풀린 내용을 남기지 않는다.
    final r = File('lib/features/viewer/data/repositories/document_parsing_repository_impl.dart')
        .readAsStringSync();
    expect(r, contains('if (password == null) await cacheParsing'));
  });

  test('글자 인식(OCR): 인터넷 권한 없이 내장 모델을 쓰고, 화면에 연결되어 있다', () {
    final g = File('android/app/build.gradle.kts').existsSync()
        ? File('android/app/build.gradle.kts').readAsStringSync()
        : File('android/app/build.gradle').readAsStringSync();
    // 내장(bundled) 모델: com.google.mlkit (Play 서비스 다운로드 방식인 com.google.android.gms가 아님)
    expect(g, contains('com.google.mlkit:text-recognition-korean'));
    expect(g, isNot(contains('play-services-mlkit-text-recognition')));
    final v = File('lib/features/viewer/presentation/screens/viewer_screen.dart')
        .readAsStringSync();
    expect(v, contains('runOcrFlow'));
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(m, contains('android.permission.INTERNET" tools:node="remove"'));
  });
}
