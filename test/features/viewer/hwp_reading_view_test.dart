import 'package:fadocx/features/viewer/presentation/widgets/document_viewer_factory.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('SheetNavigator: 시트마다 다른 키를 주고, 같은 번호에는 같은 키를 준다', () {
    final nav = SheetNavigator();
    expect(identical(nav.keyFor(0), nav.keyFor(0)), isTrue);
    expect(identical(nav.keyFor(0), nav.keyFor(1)), isFalse);
  });

  test('SheetNavigator.goTo: 다른 시트면 탭 변경을 요청한다', () async {
    final nav = SheetNavigator();
    final seen = <int>[];
    nav.requestedSheet.addListener(() => seen.add(nav.requestedSheet.value));
    await nav.goTo(2, 0, 0);
    expect(seen, [2]);
  });
}
