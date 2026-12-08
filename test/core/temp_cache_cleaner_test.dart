import 'dart:io';

import 'package:fadocx/core/services/temp_cache_cleaner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('cleaner_test_'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  File make(String name, int bytes, DateTime modified) {
    final f = File('${dir.path}/$name')..writeAsBytesSync(List.filled(bytes, 1));
    f.setLastModifiedSync(modified);
    return f;
  }

  test('오래된 변환 파일만 지우고 다른 파일은 건드리지 않는다', () async {
    final now = DateTime(2026, 12, 8);
    final old = make('lo2_pdf_1.pdf', 10, now.subtract(const Duration(days: 30)));
    final fresh = make('lo2_pdf_2.pdf', 10, now.subtract(const Duration(days: 1)));
    final other = make('important.docx', 10, now.subtract(const Duration(days: 90)));

    final n = await TempCacheCleaner.clean(dir, now: now);

    expect(n, 1);
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
    expect(other.existsSync(), isTrue);
  });

  test('용량 한도를 넘으면 오래된 것부터 지운다', () async {
    final now = DateTime(2026, 12, 8);
    final a = make('lo2_pdf_a.pdf', 100, now.subtract(const Duration(days: 3)));
    final b = make('lo2_pdf_b.pdf', 100, now.subtract(const Duration(days: 2)));
    final c = make('lo2_pdf_c.pdf', 100, now.subtract(const Duration(days: 1)));

    final n = await TempCacheCleaner.clean(dir, maxBytes: 200, now: now);

    expect(n, 1);
    expect(a.existsSync(), isFalse);
    expect(b.existsSync(), isTrue);
    expect(c.existsSync(), isTrue);
  });

  test('폴더가 없어도 오류 없이 0', () async {
    final n = await TempCacheCleaner.clean(Directory('${dir.path}/nope'));
    expect(n, 0);
  });
}
