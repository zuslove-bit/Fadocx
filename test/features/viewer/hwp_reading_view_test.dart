import 'package:fadocx/features/viewer/presentation/widgets/document_viewer_factory.dart';
import 'package:fadocx/features/viewer/presentation/widgets/hwp_viewer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('표 칸 자르기만 제거하고 본문 자르기는 유지', () {
    const svg = '<g clip-path="url(#cell-clip-12)"><text>35,735</text></g>'
        '<g clip-path="url(#body-clip-0)"></g>';
    final out = hwpRelaxCellClips(svg);
    expect(out.contains('cell-clip'), isFalse);
    expect(out.contains('body-clip-0'), isTrue);
    expect(out.contains('35,735'), isTrue);
  });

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

