/// 화면에 보이는 '조용한 대체 동작'의 이유를 한 번 알려 주기 위한 작은 저장소.
///
/// [작동원리] 엑셀 표 화면 파싱이 실패하면 이미지(PDF) 화면으로 대체하는데, 그 사실을 모르면
/// "고쳤는데 그대로"처럼 보인다. 대체가 일어난 이유를 여기에 남겨 두고, 화면이 한 번 꺼내서
/// 안내 메시지로 보여 준다.
class ViewerDiagnostics {
  static String? _xlsxFallbackReason;

  static void recordXlsxFallback(Object error) {
    final text = error.toString().split('\n').first.trim();
    _xlsxFallbackReason = text.length > 140 ? '${text.substring(0, 140)}…' : text;
  }

  /// 저장된 이유를 돌려주고 비운다(같은 안내를 반복해서 보여 주지 않도록).
  static String? takeXlsxFallbackReason() {
    final r = _xlsxFallbackReason;
    _xlsxFallbackReason = null;
    return r;
  }
}
