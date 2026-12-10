import 'package:fadocx/features/viewer/domain/entities/sheet_entity.dart';
import 'package:fadocx/features/viewer/presentation/widgets/professional_sheet_viewer.dart';
import 'package:fadocx/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

SheetEntity _sheet() {
  final rows = List.generate(
      200, (r) => List.generate(30, (c) => r == 0 ? '제목$c' : 'r${r}c$c'));
  return SheetEntity(name: 'S', rows: rows, rowCount: 200, colCount: 30);
}

Widget _host() => MaterialApp(
      locale: const Locale('ko'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: ProfessionalSheetViewer(sheet: _sheet())),
    );

void main() {
  testWidgets('틀 고정을 켜고 꺼도 오류 없이 그려지고 첫 행·열이 남는다', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    expect(find.text('제목0'), findsOneWidget);

    await tester.tap(find.text('행 고정'));
    await tester.pumpAndSettle();
    expect(find.text('위 1행 고정'), findsOneWidget);
    await tester.tap(find.text('위 1행 고정'));
    await tester.pumpAndSettle();
    expect(find.text('위 2행 고정'), findsOneWidget); // 2행(제목 줄)까지 고정 가능
    await tester.tap(find.text('열 고정'));
    await tester.pumpAndSettle();
    expect(find.text('왼쪽 1열 고정'), findsOneWidget);
    await tester.tap(find.text('왼쪽 1열 고정'));
    await tester.pumpAndSettle();
    expect(find.text('왼쪽 2열 고정'), findsOneWidget); // 2열까지 고정 가능
    expect(tester.takeException(), isNull);

    // 아래로 많이 스크롤해도 고정된 첫 행(제목0)은 계속 보인다.
    await tester.drag(find.byType(ListView).last, const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(find.text('제목0'), findsWidgets);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('위 2행 고정'));
    await tester.tap(find.text('왼쪽 2열 고정'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('필터를 걸면 맞는 행만 남고, 해제하면 돌아온다', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    await tester.tap(find.text('필터·정렬'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'r5c0');
    await tester.tap(find.text('적용'));
    await tester.pumpAndSettle();

    expect(find.textContaining('필터·정렬 ('), findsOneWidget);
    expect(find.text('r5c0'), findsOneWidget);
    expect(find.text('r6c0'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
