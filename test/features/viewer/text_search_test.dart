import 'package:fadocx/features/viewer/domain/text_search.dart';
import 'package:fadocx/features/viewer/domain/viewer_position.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('문서 안 검색(findMatches)', () {
    const pages = ['첫째 쪽 입니다. Hello World', '둘째 쪽 hello again hello', ''];

    test('쪽 번호는 1부터, 대소문자 무시', () {
      final r = findMatches(pages, 'HELLO');
      expect(r.map((m) => m.page).toList(), [1, 2, 2]);
    });

    test('한글도 찾는다', () {
      final r = findMatches(pages, '둘째');
      expect(r.length, 1);
      expect(r.first.page, 2);
      expect(r.first.snippet, contains('둘째'));
    });

    test('빈 검색어·없는 단어는 빈 결과', () {
      expect(findMatches(pages, '  '), isEmpty);
      expect(findMatches(pages, '없는단어'), isEmpty);
    });

    test('결과 수 제한', () {
      final many = [List.filled(500, 'a').join(' ')];
      expect(findMatches(many, 'a', limit: 50).length, 50);
    });
  });

  group('마지막 위치(ViewerPosition)', () {
    test('저장/복원 왕복', () {
      final p = ViewerPosition.decode(const ViewerPosition(page: 12, zoom: 1.5).encode());
      expect(p!.page, 12);
      expect(p.zoom, closeTo(1.5, 0.001));
    });

    test('잘못된 값은 null', () {
      expect(ViewerPosition.decode(null), isNull);
      expect(ViewerPosition.decode(7), isNull);
      expect(ViewerPosition.decode('abc'), isNull);
      expect(ViewerPosition.decode('0|1.0'), isNull);
      expect(ViewerPosition.decode('3|0'), isNull);
    });

    test('쪽수가 줄어든 문서에 맞춰 보정', () {
      expect(const ViewerPosition(page: 50).clampTo(10).page, 10);
      expect(const ViewerPosition(page: 5).clampTo(10).page, 5);
      expect(const ViewerPosition(page: 5).clampTo(0).page, 1);
    });
  });
}
