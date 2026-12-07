import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// 두 손가락으로 확대/축소하는 동안 스크롤을 잠그는 스크롤 물리.
///
/// [작동원리] 손가락이 움직일 때마다 호출되는 applyPhysicsToUserOffset이 0을 돌려주면
/// 스크롤 위치가 바뀌지 않는다. 확대 중 화면이 같이 밀리는 것을 막는다.
class PinchLockScrollPhysics extends ClampingScrollPhysics {
  const PinchLockScrollPhysics(this.lock, {super.parent});

  final ValueListenable<bool> lock;

  @override
  PinchLockScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return PinchLockScrollPhysics(lock, parent: buildParent(ancestor));
  }

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (lock.value) return 0.0;
    return super.applyPhysicsToUserOffset(position, offset);
  }
}

/// 핀치(두 손가락) 확대/축소와 더블탭을 감지하는 래퍼.
///
/// [작동원리]
/// - Listener로 손가락 위치를 직접 추적한다. 제스처 경쟁(arena)에 참여하지 않아서
///   안쪽의 스크롤/탭 동작을 방해하지 않고, 한 번 탭하는 반응도 늦어지지 않는다.
/// - 손가락 두 개가 닿으면 처음 거리 대비 현재 거리의 비율로 배율을 바꾼다.
/// - 확대하는 동안 [pinching]이 true가 되어, 안쪽 스크롤은 움직이지 않는다
///   (기본 스크롤 설정에 PinchLockScrollPhysics를 적용한다).
/// - 더블탭은 짧게 두 번 연달아 같은 자리를 누른 경우다.
class PinchZoomDetector extends StatefulWidget {
  const PinchZoomDetector({
    super.key,
    required this.zoom,
    required this.onZoomChanged,
    required this.child,
    this.minZoom = 0.25,
    this.maxZoom = 3.0,
    this.onZoomEnd,
    this.onDoubleTap,
    this.pinching,
  });

  /// 현재 배율(부모가 관리).
  final double zoom;
  final double minZoom;
  final double maxZoom;

  /// 확대/축소 중 배율이 바뀔 때마다 호출된다.
  final ValueChanged<double> onZoomChanged;

  /// 손가락을 떼어 확대/축소가 끝났을 때 한 번 호출된다.
  final VoidCallback? onZoomEnd;

  /// 더블탭 시 호출된다.
  final VoidCallback? onDoubleTap;

  /// 확대 중인지 알려 주는 값. 직접 만든 스크롤에 [PinchLockScrollPhysics]를 쓰려면
  /// 같은 객체를 넘긴다. 없으면 내부에서 만든다.
  final ValueNotifier<bool>? pinching;

  final Widget child;

  @override
  State<PinchZoomDetector> createState() => _PinchZoomDetectorState();
}

class _PinchZoomDetectorState extends State<PinchZoomDetector> {
  static const Duration _tapMaxDuration = Duration(milliseconds: 300);
  static const Duration _doubleTapGap = Duration(milliseconds: 320);
  static const double _tapSlop = 18.0;
  static const double _doubleTapSlop = 48.0;

  final Map<int, Offset> _pointers = <int, Offset>{};
  ValueNotifier<bool>? _ownPinching;
  double _startDistance = 1.0;
  double _startZoom = 1.0;

  Offset? _downPosition;
  DateTime? _downTime;
  bool _moved = false;
  DateTime? _lastTapTime;
  Offset? _lastTapPosition;

  ValueNotifier<bool> get _pinching =>
      widget.pinching ?? (_ownPinching ??= ValueNotifier<bool>(false));

  @override
  void dispose() {
    _ownPinching?.dispose();
    super.dispose();
  }

  double _currentDistance() {
    final points = _pointers.values.take(2).toList();
    if (points.length < 2) return _startDistance;
    final d = (points[0] - points[1]).distance;
    return d < 1.0 ? 1.0 : d;
  }

  void _beginPinch() {
    _startDistance = _currentDistance();
    _startZoom = widget.zoom;
    _moved = true;
    _pinching.value = true;
  }

  void _endPinchIfNeeded() {
    if (_pinching.value && _pointers.length < 2) {
      _pinching.value = false;
      widget.onZoomEnd?.call();
    }
  }

  void _onDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.position;
    if (_pointers.length == 1) {
      _downPosition = e.position;
      _downTime = DateTime.now();
      _moved = false;
    } else if (_pointers.length == 2) {
      _beginPinch();
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.position;
    if (_pointers.length >= 2) {
      if (!_pinching.value) return;
      final ratio = _currentDistance() / _startDistance;
      final next = (_startZoom * ratio).clamp(widget.minZoom, widget.maxZoom);
      if ((next - widget.zoom).abs() > 0.005) {
        widget.onZoomChanged(next.toDouble());
      }
    } else if (_downPosition != null &&
        (e.position - _downPosition!).distance > _tapSlop) {
      _moved = true;
    }
  }

  void _onUp(PointerUpEvent e) {
    final wasSingle = _pointers.length == 1;
    _pointers.remove(e.pointer);
    _endPinchIfNeeded();
    if (wasSingle && !_moved) {
      _maybeDoubleTap(e.position);
    }
  }

  void _onCancel(PointerCancelEvent e) {
    _pointers.remove(e.pointer);
    _endPinchIfNeeded();
  }

  void _maybeDoubleTap(Offset position) {
    if (widget.onDoubleTap == null) return;
    final down = _downTime;
    final now = DateTime.now();
    if (down == null || now.difference(down) > _tapMaxDuration) return;
    final lastTime = _lastTapTime;
    final lastPos = _lastTapPosition;
    if (lastTime != null &&
        lastPos != null &&
        now.difference(lastTime) < _doubleTapGap &&
        (position - lastPos).distance < _doubleTapSlop) {
      _lastTapTime = null;
      _lastTapPosition = null;
      widget.onDoubleTap!.call();
    } else {
      _lastTapTime = now;
      _lastTapPosition = position;
    }
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context).copyWith(
      physics: PinchLockScrollPhysics(_pinching),
    );
    return ScrollConfiguration(
      behavior: behavior,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: _onUp,
        onPointerCancel: _onCancel,
        child: widget.child,
      ),
    );
  }
}
