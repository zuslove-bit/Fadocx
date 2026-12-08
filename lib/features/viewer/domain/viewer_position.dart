/// 마지막으로 보던 위치를 문자열로 저장/복원하기 위한 값 객체.
///
/// 저장 형식: `page|zoom` (예: `12|1.50`). 잘못된 값은 null로 처리해 복원을 건너뛴다.
class ViewerPosition {
  const ViewerPosition({required this.page, this.zoom = 1.0});

  /// 1부터 시작하는 페이지 번호.
  final int page;
  final double zoom;

  String encode() => '$page|${zoom.toStringAsFixed(2)}';

  static ViewerPosition? decode(Object? raw) {
    if (raw is! String) return null;
    final parts = raw.split('|');
    if (parts.length != 2) return null;
    final page = int.tryParse(parts[0]);
    final zoom = double.tryParse(parts[1]);
    if (page == null || page < 1 || zoom == null || zoom <= 0) return null;
    return ViewerPosition(page: page, zoom: zoom);
  }

  /// 전체 쪽수 [total]을 넘지 않게 맞춘다(문서가 바뀌어 쪽수가 줄었을 때 대비).
  ViewerPosition clampTo(int total) {
    if (total < 1) return const ViewerPosition(page: 1);
    return ViewerPosition(page: page > total ? total : page, zoom: zoom);
  }
}
