import 'package:fadocx/features/viewer/domain/sheet_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('열 폭 계산', () {
    test('파일 폭이 있으면 그대로, 0은 숨김, 음수는 추정', () {
      final w = resolveColumnWidths(
        rows: const [
          ['가나다라마바사아자차카타파하', 'b', 'c'],
        ],
        colCount: 3,
        fileWidths: const [120.0, 0.0, -1.0],
      );
      expect(w[0], 120.0);
      expect(w[1], 0.0);
      expect(w[2], greaterThanOrEqualTo(kMinColumnWidth));
    });

    test('파일 폭은 최소~최대 범위로 제한', () {
      final w = resolveColumnWidths(
        rows: const [],
        colCount: 2,
        fileWidths: const [1.0, 5000.0],
      );
      expect(w[0], kMinColumnWidth);
      expect(w[1], kMaxColumnWidth);
    });

    test('긴 내용은 추정 폭이 280을 넘지 않는다', () {
      final w = estimateColumnWidth([
        ['x' * 500],
      ], 0);
      expect(w, 280.0);
    });

    test('숫자 판별', () {
      expect(looksNumeric('1,234'), isTrue);
      expect(looksNumeric('12.5%'), isTrue);
      expect(looksNumeric('abc'), isFalse);
      expect(looksNumeric(''), isFalse);
    });
  });

  group('가상화 범위', () {
    final offsets = prefixOffsets(List<double>.filled(100, 100.0));

    test('누적 위치', () {
      expect(offsets.length, 101);
      expect(offsets[10], 1000.0);
    });

    test('가로 위치 -> 열 번호', () {
      expect(columnAtOffset(offsets, -5), 0);
      expect(columnAtOffset(offsets, 250), 2);
      expect(columnAtOffset(offsets, 99999), 99);
    });

    test('보이는 범위는 화면 + 여유만 포함', () {
      final r = visibleColumnRange(offsets, 5000, 400);
      expect(r.first, lessThanOrEqualTo(47));
      expect(r.last, greaterThanOrEqualTo(55));
      expect(r.last - r.first, lessThan(15));
    });

    test('열이 없으면 빈 범위', () {
      expect(visibleColumnRange(const [0.0], 0, 400), (first: 0, last: 0));
    });
  });

  group('병합과 글 넘침', () {
    test('가로 병합만 추출', () {
      final m = horizontalMergeSpans([
        [2, 1, 2, 3], // 3칸
        [0, 0, 5, 0], // 세로 병합은 무시
      ]);
      expect(m[2]![1], 3);
      expect(m.containsKey(0), isFalse);
    });

    test('병합 셀은 지정 칸 수로 그려진다', () {
      final s = rowSpans(
        const ['제목', '', '', 'x'],
        const [50.0, 50.0, 50.0, 50.0],
        fontSize: 12,
        mergeSpans: const {0: 3},
      );
      expect(s[0], 3);
    });

    test('긴 글은 오른쪽 빈 칸으로 이어진다', () {
      final s = rowSpans(
        const ['아주 긴 제목 문장입니다 정말로', '', '', 'x'],
        const [50.0, 50.0, 50.0, 50.0],
        fontSize: 12,
      );
      expect(s[0], greaterThan(1));
      expect(s[0], lessThanOrEqualTo(3)); // 값이 있는 4번째 칸은 침범하지 않는다
    });

    test('숫자는 넘치지 않는다', () {
      final s = rowSpans(
        const ['123456789012345678901234567890', '', ''],
        const [30.0, 30.0, 30.0],
        fontSize: 12,
      );
      expect(s.containsKey(0), isFalse);
    });
  });
}
