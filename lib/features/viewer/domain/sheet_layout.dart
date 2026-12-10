// 스프레드시트 화면의 레이아웃 계산(순수 함수 모음).
//
// [작동원리] 화면(위젯) 코드와 분리해 두어 단위 테스트로 검증할 수 있다.
// - 열 폭: 파일에 저장된 폭을 쓰고, 없으면 내용 길이로 추정한다.
// - 병합/넘침: 엑셀처럼 병합 셀은 넓게, 글이 길면 오른쪽 빈 칸으로 이어서 보여 준다.
// - 가상화: 화면에 보이는 열 범위만 계산해, 열이 많아도 위젯을 적게 만든다.

/// 기본 열 폭(확대 100%, 논리 px). 내용을 알 수 없을 때의 값.
const double kDefaultColumnWidth = 96.0;

/// 열 폭의 하한/상한(확대 100%).
const double kMinColumnWidth = 24.0;
const double kMaxColumnWidth = 600.0;

/// 글자 한 개의 대략적인 폭 비율(글자 크기 대비).
const double _asciiEm = 0.58;
const double _wideEm = 1.0;

bool _isWide(int codeUnit) {
  // 한글 자모/음절, 한자, 전각 기호 등은 영문보다 폭이 넓다.
  return codeUnit >= 0x1100;
}

/// 문자열이 한 줄로 그려질 때의 대략적인 폭(px).
double estimateTextWidth(String text, double fontSize) {
  var em = 0.0;
  for (final unit in text.codeUnits) {
    em += _isWide(unit) ? _wideEm : _asciiEm;
  }
  return em * fontSize;
}

/// 숫자처럼 보이는 문자열이면 true. (엑셀은 숫자를 옆 칸으로 넘치게 하지 않는다)
bool looksNumeric(String text) {
  final t = text.trim().replaceAll(',', '').replaceAll('%', '');
  if (t.isEmpty) return false;
  return double.tryParse(t) != null;
}

/// 열 하나의 폭을 내용으로 추정한다. (표본 행 [sampleRows]개까지만 본다)
double estimateColumnWidth(
  List<List<String>> rows,
  int col, {
  double fontSize = 12.0,
  int sampleRows = 300,
  double padding = 16.0,
}) {
  var widest = 0.0;
  final limit = rows.length < sampleRows ? rows.length : sampleRows;
  for (var r = 0; r < limit; r++) {
    final row = rows[r];
    if (col >= row.length) continue;
    final text = row[col];
    if (text.isEmpty) continue;
    final w = estimateTextWidth(text, fontSize);
    if (w > widest) widest = w;
  }
  final width = widest + padding;
  if (width < kMinColumnWidth + 32) return kMinColumnWidth + 32;
  // 자동 추정 폭은 너무 넓어지지 않게 제한한다(긴 글은 옆 칸으로 넘쳐 보이게 한다).
  return width > 280.0 ? 280.0 : width;
}

/// 파일의 열 폭([fileWidths], 0=숨김, 음수=모름, 길이가 모자라면 모름)을 바탕으로
/// 열마다 기본 폭(확대 100%)을 정한다.
List<double> resolveColumnWidths({
  required List<List<String>> rows,
  required int colCount,
  List<double> fileWidths = const [],
  double fontSize = 12.0,
}) {
  final out = List<double>.filled(colCount, kDefaultColumnWidth);
  for (var c = 0; c < colCount; c++) {
    final fw = c < fileWidths.length ? fileWidths[c] : -1.0;
    if (fw == 0) {
      out[c] = 0; // 숨김 열
    } else if (fw > 0) {
      out[c] = fw.clamp(kMinColumnWidth, kMaxColumnWidth).toDouble();
    } else {
      out[c] = estimateColumnWidth(rows, c, fontSize: fontSize);
    }
  }
  return out;
}

/// 폭 목록의 누적합(길이 n+1). offsets[i]는 i번째 열의 왼쪽 끝 위치.
List<double> prefixOffsets(List<double> widths) {
  final out = List<double>.filled(widths.length + 1, 0.0);
  for (var i = 0; i < widths.length; i++) {
    out[i + 1] = out[i] + widths[i];
  }
  return out;
}

/// 가로 위치 [x]가 속한 열 번호(범위를 벗어나면 양 끝으로 맞춘다).
int columnAtOffset(List<double> offsets, double x) {
  final n = offsets.length - 1;
  if (n <= 0) return 0;
  if (x <= 0) return 0;
  if (x >= offsets[n]) return n - 1;
  var lo = 0;
  var hi = n - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (offsets[mid] <= x) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

/// 화면에 보이는 열 범위 [first, last)(여유 [margin] px 포함).
({int first, int last}) visibleColumnRange(
  List<double> offsets,
  double scrollX,
  double viewportWidth, {
  double margin = 240.0,
}) {
  final n = offsets.length - 1;
  if (n <= 0) return (first: 0, last: 0);
  final first = columnAtOffset(offsets, scrollX - margin);
  var last = columnAtOffset(offsets, scrollX + viewportWidth + margin) + 1;
  if (last > n) last = n;
  return (first: first, last: last);
}

/// 병합 셀 목록에서 '가로 병합'만 뽑아 행 -> (첫 열 -> 열 개수)로 만든다.
/// merges 항목: [첫 행, 첫 열, 끝 행, 끝 열]. 세로 병합은 위쪽 셀만 값이 있으므로
/// 첫 행에서의 가로 폭만 적용한다.
Map<int, Map<int, int>> horizontalMergeSpans(List<List<int>> merges) {
  final out = <int, Map<int, int>>{};
  for (final m in merges) {
    if (m.length < 4) continue;
    final span = m[3] - m[1] + 1;
    if (span <= 1) continue;
    (out[m[0]] ??= <int, int>{})[m[1]] = span;
  }
  return out;
}

/// 한 행에서 폭이 1칸보다 넓게 그려질 셀의 '첫 열 -> 열 개수'를 구한다.
/// - 병합 셀: [mergeSpans]를 그대로 따른다.
/// - 글이 칸보다 길고 오른쪽 칸들이 비어 있으면 엑셀처럼 오른쪽으로 이어서 보여 준다
///   (숫자는 넘치지 않는다).
/// 반환에 없는 열은 1칸이다. 어떤 셀에 덮인 열은 따로 그리지 않는다.
Map<int, int> rowSpans(
  List<String> row,
  List<double> widths, {
  required double fontSize,
  double padding = 16.0,
  Map<int, int>? mergeSpans,
}) {
  final n = widths.length;
  final spans = <int, int>{};
  var c = 0;
  while (c < n) {
    final merge = mergeSpans == null ? null : mergeSpans[c];
    if (merge != null && merge > 1) {
      final span = merge > n - c ? n - c : merge;
      if (span > 1) spans[c] = span;
      c += span < 1 ? 1 : span;
      continue;
    }
    final text = c < row.length ? row[c] : '';
    if (text.isEmpty || looksNumeric(text)) {
      c++;
      continue;
    }
    final need = estimateTextWidth(text, fontSize) + padding;
    var have = widths[c];
    var span = 1;
    while (have < need &&
        c + span < n &&
        (c + span >= row.length || row[c + span].isEmpty) &&
        (mergeSpans == null || mergeSpans[c + span] == null)) {
      have += widths[c + span];
      span++;
    }
    if (span > 1) spans[c] = span;
    c += span;
  }
  return spans;
}

// ── 필터 · 정렬 · CSV 내보내기 (화면과 분리한 순수 함수) ─────────────────

/// 칸 글자를 숫자로 읽을 수 있으면 숫자, 아니면 null (쉼표·% 허용).
double? parseCellNumber(String text) {
  final t = text.trim().replaceAll(',', '').replaceAll('%', '');
  if (t.isEmpty) return null;
  return double.tryParse(t);
}

/// 표에서 [startRow] 이후의 행 중 필터에 맞는 행 번호를 정렬해서 돌려준다.
///
/// - [filterCol]의 글자에 [filterText]가 들어 있는 행만 남긴다(대소문자 무시, 빈 필터는 전체).
/// - [sortCol]이 있으면 그 열로 정렬한다. 숫자는 숫자끼리 크기순, 글자는 가나다순,
///   숫자가 글자보다 앞, 빈 칸은 항상 맨 뒤. 같은 값은 원래 순서를 유지한다(안정 정렬).
List<int> filterSortRows({
  required List<List<String>> rows,
  required int startRow,
  int? filterCol,
  String filterText = '',
  int? sortCol,
  bool ascending = true,
}) {
  final needle = filterText.trim().toLowerCase();
  final out = <int>[];
  for (var r = startRow; r < rows.length; r++) {
    if (filterCol != null && needle.isNotEmpty) {
      final row = rows[r];
      final v = filterCol < row.length ? row[filterCol] : '';
      if (!v.toLowerCase().contains(needle)) continue;
    }
    out.add(r);
  }
  if (sortCol == null) return out;

  String cell(int r) {
    final row = rows[r];
    return sortCol < row.length ? row[sortCol] : '';
  }

  int cmp(int a, int b) {
    final ta = cell(a), tb = cell(b);
    final ea = ta.trim().isEmpty, eb = tb.trim().isEmpty;
    if (ea || eb) {
      if (ea && eb) return a.compareTo(b);
      return ea ? 1 : -1; // 빈 칸은 방향과 관계없이 맨 뒤
    }
    final na = parseCellNumber(ta), nb = parseCellNumber(tb);
    int c;
    if (na != null && nb != null) {
      c = na.compareTo(nb);
    } else if (na != null) {
      c = -1;
    } else if (nb != null) {
      c = 1;
    } else {
      c = ta.toLowerCase().compareTo(tb.toLowerCase());
    }
    if (c == 0) return a.compareTo(b);
    return ascending ? c : -c;
  }

  out.sort(cmp);
  return out;
}

/// 행들을 CSV 글자로 만든다. 쉼표·따옴표·줄바꿈이 든 칸은 따옴표로 감싼다.
/// [hiddenCols]에 든 열은 뺀다. 엑셀에서 한글이 깨지지 않도록 맨 앞에 BOM을 붙인다.
String rowsToCsv(List<List<String>> rows, {Set<int> hiddenCols = const {}}) {
  String esc(String v) {
    if (v.contains(',') || v.contains('"') || v.contains('\n') || v.contains('\r')) {
      return '"${v.replaceAll('"', '""')}"';
    }
    return v;
  }

  final b = StringBuffer('﻿');
  for (final row in rows) {
    final cells = <String>[];
    for (var c = 0; c < row.length; c++) {
      if (hiddenCols.contains(c)) continue;
      cells.add(esc(row[c]));
    }
    b.write(cells.join(','));
    b.write('\r\n');
  }
  return b.toString();
}
