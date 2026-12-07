import 'package:fadocx/core/presentation/widgets/pinch_zoom_detector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('두 손가락으로 벌리면 배율이 커진다', (tester) async {
    var zoom = 1.0;
    await tester.pumpWidget(MaterialApp(
      home: StatefulBuilder(
        builder: (context, setState) => PinchZoomDetector(
          zoom: zoom,
          onZoomChanged: (z) => setState(() => zoom = z),
          child: const SizedBox.expand(),
        ),
      ),
    ));
    final a = await tester.startGesture(const Offset(200, 300), pointer: 1);
    final b = await tester.startGesture(const Offset(300, 300), pointer: 2);
    await b.moveTo(const Offset(400, 300));
    await tester.pump();
    expect(zoom, greaterThan(1.5));
    await a.up();
    await b.up();
  });

  testWidgets('더블탭이면 콜백이 불린다', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: PinchZoomDetector(
        zoom: 1.0,
        onZoomChanged: (_) {},
        onDoubleTap: () => taps++,
        child: const SizedBox.expand(),
      ),
    ));
    await tester.tapAt(const Offset(100, 100));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(const Offset(100, 100));
    await tester.pump(const Duration(milliseconds: 400));
    expect(taps, 1);
  });

  test('핀치 중에는 스크롤이 잠긴다', () {
    final lock = ValueNotifier<bool>(true);
    final physics = PinchLockScrollPhysics(lock);
    final pos = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 100,
      pixels: 10,
      viewportDimension: 50,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    expect(physics.applyPhysicsToUserOffset(pos, 20), 0.0);
    lock.value = false;
    expect(physics.applyPhysicsToUserOffset(pos, 20), isNot(0.0));
  });
}
