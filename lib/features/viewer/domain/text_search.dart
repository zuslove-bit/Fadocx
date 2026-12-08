/// 문서 안 검색용 순수 함수 모음(화면과 분리해 테스트하기 쉽게 만든다).

/// 검색 결과 한 건: [page]는 1부터 시작하는 페이지 번호, [snippet]은 앞뒤 문맥.
class TextMatch {
  const TextMatch({required this.page, required this.offset, required this.snippet});

  final int page;
  final int offset;
  final String snippet;

  @override
  bool operator ==(Object other) =>
      other is TextMatch &&
      other.page == page &&
      other.offset == offset &&
      other.snippet == snippet;

  @override
  int get hashCode => Object.hash(page, offset, snippet);
}

/// 페이지별 본문([pageTexts], 0번째가 1쪽)에서 [query]를 찾는다.
/// - 대소문자와 앞뒤 공백을 무시한다.
/// - 결과가 너무 많아 화면이 멈추지 않도록 [limit]건에서 멈춘다.
List<TextMatch> findMatches(
  List<String> pageTexts,
  String query, {
  int limit = 200,
  int context = 24,
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final out = <TextMatch>[];
  for (var p = 0; p < pageTexts.length; p++) {
    final text = pageTexts[p];
    if (text.isEmpty) continue;
    final lower = text.toLowerCase();
    var from = 0;
    while (true) {
      final i = lower.indexOf(q, from);
      if (i < 0) break;
      out.add(TextMatch(
        page: p + 1,
        offset: i,
        snippet: _snippet(text, i, q.length, context),
      ));
      if (out.length >= limit) return out;
      from = i + q.length;
    }
  }
  return out;
}

String _snippet(String text, int at, int len, int context) {
  final start = at - context < 0 ? 0 : at - context;
  final end = at + len + context > text.length ? text.length : at + len + context;
  final s = text.substring(start, end).replaceAll(RegExp(r'\s+'), ' ').trim();
  return '${start > 0 ? '…' : ''}$s${end < text.length ? '…' : ''}';
}
