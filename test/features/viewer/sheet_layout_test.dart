import 'package:fadocx/features/viewer/domain/sheet_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  filterSortAndCsvTests();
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

void filterSortAndCsvTests() {
  group('필터·정렬', () {
    final rows = [
      ['구분', '면적'],
      ['A', '1,200'],
      ['B', '35'],
      ['C', ''],
      ['D', '8.5'],
      ['a2', 'x'],
    ];

    test('조건이 없으면 시작 행부터 전부', () {
      expect(filterSortRows(rows: rows, startRow: 1), [1, 2, 3, 4, 5]);
    });

    test('필터: 대소문자 무시, 맞는 행만', () {
      expect(
          filterSortRows(rows: rows, startRow: 1, filterCol: 0, filterText: 'a'),
          [1, 5]);
    });

    test('숫자 오름차순: 숫자 크기순 → 글자 → 빈 칸은 맨 뒤', () {
      final r = filterSortRows(rows: rows, startRow: 1, sortCol: 1);
      expect(r, [4, 2, 1, 5, 3]); // 8.5, 35, 1200, x, (빈칸)
    });

    test('내림차순에서도 빈 칸은 맨 뒤', () {
      final r = filterSortRows(
          rows: rows, startRow: 1, sortCol: 1, ascending: false);
      expect(r.last, 3);
      expect(r.first, 5);
    });

    test('고정한 제목 행(startRow 앞)은 정렬 대상이 아니다', () {
      final r = filterSortRows(rows: rows, startRow: 2, sortCol: 1);
      expect(r.contains(0), isFalse);
      expect(r.contains(1), isFalse);
    });
  });

  group('CSV', () {
    test('쉼표·따옴표·줄바꿈을 올바르게 감싼다', () {
      final csv = rowsToCsv([
        ['a,b', 'say "hi"', 'x\ny'],
        ['1', '', '3'],
      ]);
      expect(csv.startsWith('﻿'), isTrue);
      expect(csv, contains('"a,b","say ""hi""","x\ny"\r\n'));
      expect(csv, contains('1,,3\r\n'));
    });

    test('숨김 열은 제외', () {
      final csv = rowsToCsv([
        ['a', 'b', 'c'],
      ], hiddenCols: {1});
      expect(csv, contains('a,c\r\n'));
    });
  });
}
