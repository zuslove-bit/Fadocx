import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:logger/logger.dart';

/// HWPX 가로 문서 용지 방향 보정 도구(순수 Dart, 네이티브 라이브러리 불필요).
///
/// [작동원리]
/// HWPX는 가로 용지도 용지 크기를 세로 값(예: 너비 59528, 높이 84188)으로 저장하고,
/// 가로인지는 `<hp:pagePr landscape="...">` 속성으로 따로 적는다(한컴 파일에서
/// 가로는 "NARROWLY", 세로는 "WIDELY"로 저장된다).
/// 렌더러가 이 속성을 반영하지 않으면 가로 문서가 세로 용지로 그려져, 가로 폭에 맞춘
/// 표가 용지 오른쪽에서 잘린다.
/// 그래서 (1) 파일이 가로라고 선언했고, (2) 실제 렌더 결과가 세로일 때만
/// 구역 파일의 용지 너비/높이를 맞바꾼 사본을 만들어 다시 연다(원본 파일은 건드리지 않는다).
class HwpxPageFixer {
  HwpxPageFixer._();

  static final Logger _log = Logger();

  /// `<hp:pagePr ...>` 시작 태그.
  static final RegExp _pagePrTag = RegExp(r'<(?:[\w.-]+:)?pagePr\b[^>]*>');

  /// 구역 XML 파일 이름(Contents/section0.xml ...).
  static final RegExp _sectionName =
      RegExp(r'^contents/section\d+\.xml$', caseSensitive: false);

  /// 속성 값을 읽는다(속성 이름은 정확히 일치해야 한다).
  static String? _attr(String tag, String name) {
    final m = RegExp('\\b$name\\s*=\\s*"([^"]*)"').firstMatch(tag);
    return m?.group(1);
  }

  /// pagePr 태그가 '가로인데 크기는 세로 값'이면 true.
  static bool tagNeedsSwap(String tag) {
    final landscape = _attr(tag, 'landscape');
    final width = int.tryParse(_attr(tag, 'width') ?? '');
    final height = int.tryParse(_attr(tag, 'height') ?? '');
    if (landscape == null || width == null || height == null) return false;
    return landscape.toUpperCase() == 'NARROWLY' && width < height;
  }

  /// pagePr 태그의 width와 height 값을 맞바꾼다.
  static String swapTag(String tag) {
    final width = _attr(tag, 'width');
    final height = _attr(tag, 'height');
    if (width == null || height == null) return tag;
    var out = tag.replaceFirstMapped(
      RegExp(r'\bwidth\s*=\s*"[^"]*"'),
      (_) => 'width="$height"',
    );
    out = out.replaceFirstMapped(
      RegExp(r'\bheight\s*=\s*"[^"]*"'),
      (_) => 'height="$width"',
    );
    return out;
  }

  /// 파일(zip)이 HWPX 형태인지 대략 확인한다(zip 시그니처 'PK').
  static bool looksLikeZip(Uint8List bytes) =>
      bytes.length > 4 && bytes[0] == 0x50 && bytes[1] == 0x4B;

  /// 어떤 구역이든 '가로 선언 + 세로 크기'이면 true.
  static bool declaresLandscape(Uint8List bytes) {
    if (!looksLikeZip(bytes)) return false;
    try {
      final archive = ZipDecoder().decodeBytes(bytes);
      for (final file in archive.files) {
        if (!file.isFile || !_sectionName.hasMatch(file.name)) continue;
        final xml = utf8.decode(file.content as List<int>, allowMalformed: true);
        for (final m in _pagePrTag.allMatches(xml)) {
          if (tagNeedsSwap(m.group(0)!)) return true;
        }
      }
    } catch (e) {
      _log.w('HWPX 용지 방향 확인 실패: $e');
    }
    return false;
  }

  /// 가로 선언된 구역의 용지 너비/높이를 맞바꾼 새 HWPX 바이트를 만든다.
  /// 바꿀 곳이 없거나 실패하면 null.
  static Uint8List? swapLandscapePageSizes(Uint8List bytes) {
    if (!looksLikeZip(bytes)) return null;
    try {
      final source = ZipDecoder().decodeBytes(bytes);
      final result = Archive();
      var changed = false;
      for (final file in source.files) {
        if (!file.isFile) continue;
        final data = file.content as List<int>;
        if (_sectionName.hasMatch(file.name)) {
          final xml = utf8.decode(data, allowMalformed: true);
          final patched = xml.replaceAllMapped(_pagePrTag, (m) {
            final tag = m.group(0)!;
            return tagNeedsSwap(tag) ? swapTag(tag) : tag;
          });
          if (patched != xml) {
            changed = true;
            result.add(ArchiveFile.bytes(file.name, utf8.encode(patched)));
            continue;
          }
        }
        // mimetype은 압축하지 않고 그대로 둔다(OPC/HWPX 규칙).
        if (file.name == 'mimetype') {
          result.add(ArchiveFile.noCompress(file.name, data.length, data));
        } else {
          result.add(ArchiveFile.bytes(file.name, data));
        }
      }
      if (!changed) return null;
      final encoded = ZipEncoder().encode(result);
      // ignore: unnecessary_null_comparison
      if (encoded == null) return null;
      return Uint8List.fromList(encoded);
    } catch (e) {
      _log.w('HWPX 용지 크기 보정 실패: $e');
      return null;
    }
  }

  /// SVG 첫머리(<svg ...>)에서 페이지 크기를 읽는다. viewBox를 우선하고, 없으면 width/height.
  static ({double width, double height})? svgPageSize(String svg) {
    final head = RegExp(r'<svg\b[^>]*>', caseSensitive: false).firstMatch(svg);
    if (head == null) return null;
    final tag = head.group(0)!;

    final vb = RegExp(r'viewBox\s*=\s*"([^"]+)"').firstMatch(tag);
    if (vb != null) {
      final parts = vb
          .group(1)!
          .trim()
          .split(RegExp(r'[\s,]+'))
          .map(double.tryParse)
          .toList();
      if (parts.length == 4 && parts[2] != null && parts[3] != null) {
        return (width: parts[2]!, height: parts[3]!);
      }
    }

    double? number(String name) {
      final m = RegExp('\\b$name\\s*=\\s*"([0-9.]+)').firstMatch(tag);
      return m == null ? null : double.tryParse(m.group(1)!);
    }

    final w = number('width');
    final h = number('height');
    if (w != null && h != null) return (width: w, height: h);
    return null;
  }
}
