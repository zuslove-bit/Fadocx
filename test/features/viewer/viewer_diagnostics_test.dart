import 'package:fadocx/features/viewer/domain/viewer_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('이유는 한 번만 꺼낼 수 있고, 첫 줄만 140자까지 남긴다', () {
    expect(ViewerDiagnostics.takeXlsxFallbackReason(), isNull);
    ViewerDiagnostics.recordXlsxFallback(Exception('${'x' * 300}\n두 번째 줄'));
    final r = ViewerDiagnostics.takeXlsxFallbackReason()!;
    expect(r.length, lessThanOrEqualTo(141));
    expect(r.contains('두 번째'), isFalse);
    expect(ViewerDiagnostics.takeXlsxFallbackReason(), isNull);
  });
}
