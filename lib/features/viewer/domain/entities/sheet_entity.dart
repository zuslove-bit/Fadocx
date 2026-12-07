/// Represents a spreadsheet sheet/tab
class SheetEntity {
  final String name;
  final List<List<String>> rows;
  final int rowCount;
  final int colCount;

  /// [작동원리] 파일에 저장된 열 폭(화면 기준 px, 확대 100%일 때).
  /// 0이면 숨김 열, 음수이면 알 수 없음(화면에서 내용 길이로 자동 계산).
  /// 비어 있으면(CSV 등) 전부 자동 계산한다.
  final List<double> colWidths;

  /// 병합 셀 목록. 각 항목은 [첫 행, 첫 열, 끝 행, 끝 열](0부터).
  final List<List<int>> merges;

  SheetEntity({
    required this.name,
    required this.rows,
    required this.rowCount,
    required this.colCount,
    this.colWidths = const [],
    this.merges = const [],
  });

  /// Create a copy with optional changes
  SheetEntity copyWith({
    String? name,
    List<List<String>>? rows,
    int? rowCount,
    int? colCount,
    List<double>? colWidths,
    List<List<int>>? merges,
  }) {
    return SheetEntity(
      name: name ?? this.name,
      rows: rows ?? this.rows,
      rowCount: rowCount ?? this.rowCount,
      colCount: colCount ?? this.colCount,
      colWidths: colWidths ?? this.colWidths,
      merges: merges ?? this.merges,
    );
  }
}
