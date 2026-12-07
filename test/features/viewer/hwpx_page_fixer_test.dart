import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fadocx/features/viewer/data/services/hwpx_page_fixer.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _hwpx(String pagePr) {
  final a = Archive();
  final mime = utf8.encode('application/hwp+zip');
  a.add(ArchiveFile.noCompress('mimetype', mime.length, mime));
  final xml = utf8.encode(
      '<hs:sec xmlns:hs="x"><hp:secPr><hp:pagePr $pagePr><hp:margin left="1"/></hp:pagePr></hp:secPr></hs:sec>');
  a.add(ArchiveFile.bytes('Contents/section0.xml', xml));
  return Uint8List.fromList(ZipEncoder().encode(a));
}

String _section(Uint8List bytes) {
  final z = ZipDecoder().decodeBytes(bytes);
  final f = z.files.firstWhere((e) => e.name == 'Contents/section0.xml');
  return utf8.decode(f.content as List<int>);
}

void main() {
  const landscapeTag =
      'landscape="NARROWLY" width="59528" height="84188" gutterType="LEFT_ONLY"';
  const portraitTag =
      'landscape="WIDELY" width="59528" height="84188" gutterType="LEFT_ONLY"';

  test('가로 선언 + 세로 크기만 보정 대상', () {
    expect(HwpxPageFixer.tagNeedsSwap('<hp:pagePr $landscapeTag>'), isTrue);
    expect(HwpxPageFixer.tagNeedsSwap('<hp:pagePr $portraitTag>'), isFalse);
    expect(
        HwpxPageFixer.tagNeedsSwap(
            '<hp:pagePr landscape="NARROWLY" width="84188" height="59528">'),
        isFalse);
  });

  test('swapTag는 너비와 높이를 맞바꾼다', () {
    final out = HwpxPageFixer.swapTag('<hp:pagePr $landscapeTag>');
    expect(out, contains('width="84188"'));
    expect(out, contains('height="59528"'));
  });

  test('가로 문서 감지 및 보정, 세로 문서는 건드리지 않음', () {
    final land = _hwpx(landscapeTag);
    expect(HwpxPageFixer.declaresLandscape(land), isTrue);
    final fixed = HwpxPageFixer.swapLandscapePageSizes(land)!;
    expect(_section(fixed), contains('width="84188"'));
    expect(HwpxPageFixer.declaresLandscape(fixed), isFalse);

    final port = _hwpx(portraitTag);
    expect(HwpxPageFixer.declaresLandscape(port), isFalse);
    expect(HwpxPageFixer.swapLandscapePageSizes(port), isNull);
  });

  test('zip이 아닌 데이터는 안전하게 무시', () {
    final junk = Uint8List.fromList([1, 2, 3, 4, 5, 6]);
    expect(HwpxPageFixer.declaresLandscape(junk), isFalse);
    expect(HwpxPageFixer.swapLandscapePageSizes(junk), isNull);
  });

  test('SVG 페이지 크기 읽기', () {
    final s = HwpxPageFixer.svgPageSize(
        '<svg xmlns="x" width="10" height="10" viewBox="0 0 842 595">');
    expect(s!.width, 842);
    expect(s.height, 595);
    expect(HwpxPageFixer.svgPageSize('<html/>'), isNull);
  });
}
