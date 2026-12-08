import 'dart:io';

import 'package:logger/logger.dart';

/// 변환 과정에서 생긴 임시 파일(PDF 캐시 등)을 정리한다.
///
/// [작동원리] 지정한 폴더에서 [prefixes]로 시작하는 파일만 대상으로 한다(다른 파일은 건드리지 않음).
/// 1) [maxAge]보다 오래된 파일은 지운다.
/// 2) 남은 파일의 합계가 [maxBytes]를 넘으면 오래된 것부터 지워 한도 안으로 줄인다.
/// 문서 원본은 이 폴더에 없으므로 영향을 받지 않는다.
class TempCacheCleaner {
  static final Logger _log = Logger();

  static const List<String> defaultPrefixes = ['lo2_pdf_', 'lo_pdf_'];

  /// 지운 파일 수를 돌려준다. 폴더가 없거나 오류가 나도 앱 동작에는 영향이 없다.
  static Future<int> clean(
    Directory dir, {
    List<String> prefixes = defaultPrefixes,
    Duration maxAge = const Duration(days: 14),
    int maxBytes = 500 * 1024 * 1024,
    DateTime? now,
  }) async {
    var removed = 0;
    try {
      if (!await dir.exists()) return 0;
      final current = now ?? DateTime.now();
      final entries = <_Entry>[];
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.isEmpty ? '' : e.uri.pathSegments.last;
        if (!prefixes.any(name.startsWith)) continue;
        final stat = await e.stat();
        entries.add(_Entry(e, stat.modified, stat.size));
      }

      final keep = <_Entry>[];
      for (final e in entries) {
        if (current.difference(e.modified) > maxAge) {
          if (await _delete(e.file)) removed++;
        } else {
          keep.add(e);
        }
      }

      keep.sort((a, b) => a.modified.compareTo(b.modified)); // 오래된 것 먼저
      var total = keep.fold<int>(0, (sum, e) => sum + e.size);
      for (final e in keep) {
        if (total <= maxBytes) break;
        if (await _delete(e.file)) {
          removed++;
          total -= e.size;
        }
      }
    } catch (e) {
      _log.w('임시 파일 정리 중 오류(무시): $e');
    }
    return removed;
  }

  static Future<bool> _delete(File f) async {
    try {
      await f.delete();
      return true;
    } catch (_) {
      return false;
    }
  }
}

class _Entry {
  _Entry(this.file, this.modified, this.size);
  final File file;
  final DateTime modified;
  final int size;
}
