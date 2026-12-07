import 'dart:io';
import 'dart:typed_data';

import 'package:fadocx/core/presentation/widgets/pinch_zoom_detector.dart';
import 'package:fadocx/features/viewer/data/services/hwpx_page_fixer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_rhwp/flutter_rhwp.dart';
import 'package:logger/logger.dart';

/// HWP / HWPX 문서 뷰어.
///
/// [작동원리]
/// 1. 파일을 바이트로 읽는다.
/// 2. `Rhwp.open`이 rhwp(Rust) 파서로 HWP 5.0(.hwp) / OWPML(.hwpx)을 모두 해석한다.
/// 3. HWPX가 '가로 용지'인데 세로로 그려지면(오른쪽이 잘림) 용지 크기를 바로잡은
///    사본으로 다시 연다(HwpxPageFixer, 원본 파일은 그대로).
/// 4. `RhwpViewer`가 페이지를 SVG로 렌더링해 스크롤/확대 가능한 화면으로 보여준다.
///    두 손가락 핀치로 확대/축소하고, 더블탭으로 '폭 맞춤 ↔ 2배'를 오간다.
///
/// LibreOffice Kit(LOKit)과 독립적으로 동작하므로 doc/ppt 등 기존 경로에는 영향이 없다.
class HwpViewer extends StatefulWidget {
  final String filePath;
  final String? fileName;
  final VoidCallback? onTap;

  const HwpViewer({
    super.key,
    required this.filePath,
    this.fileName,
    this.onTap,
  });

  @override
  State<HwpViewer> createState() => _HwpViewerState();
}

class _HwpViewerState extends State<HwpViewer> {
  static final Logger _log = Logger();

  /// 문서 열기 결과. FutureBuilder가 로딩/오류/완료 상태를 나눠 처리한다.
  late Future<RhwpDocument> _documentFuture;
  RhwpDocument? _document;

  /// 확대/축소 배율을 관리한다(1.0 = 화면 폭에 맞춤).
  final RhwpViewerController _controller = RhwpViewerController();

  @override
  void initState() {
    super.initState();
    _documentFuture = _open();
  }

  /// 파일을 읽어 rhwp 문서 객체로 변환한다.
  Future<RhwpDocument> _open() async {
    _log.d('HWP open: ${widget.filePath}');
    final bytes = await File(widget.filePath).readAsBytes();
    final name = widget.fileName ?? widget.filePath.split('/').last;
    var doc = await Rhwp.open(bytes, fileName: name);
    doc = await _fixLandscapeIfNeeded(doc, bytes, name);
    _document = doc;
    return doc;
  }

  /// [작동원리] 가로 용지로 저장된 HWPX가 세로로 렌더링되면 보정본으로 바꿔 연다.
  /// 확인 순서: ① 파일이 가로라고 선언했는가 → ② 첫 페이지 SVG가 세로인가 →
  /// ③ 보정본을 열어 첫 페이지가 가로가 되었는가. 하나라도 아니면 원본 그대로 쓴다.
  Future<RhwpDocument> _fixLandscapeIfNeeded(
    RhwpDocument doc,
    Uint8List bytes,
    String name,
  ) async {
    try {
      if (!HwpxPageFixer.declaresLandscape(bytes)) return doc;

      final before = HwpxPageFixer.svgPageSize(await doc.renderPageSvg(0));
      if (before == null || before.width >= before.height) {
        return doc; // 이미 가로로 그려지고 있다.
      }

      final fixedBytes = HwpxPageFixer.swapLandscapePageSizes(bytes);
      if (fixedBytes == null) return doc;

      final fixed = await Rhwp.open(fixedBytes, fileName: name);
      final after = HwpxPageFixer.svgPageSize(await fixed.renderPageSvg(0));
      if (after != null && after.width > after.height) {
        _log.i('HWPX 가로 용지 보정 적용: ${before.width}x${before.height} → '
            '${after.width}x${after.height}');
        doc.close();
        return fixed;
      }
      fixed.close();
      _log.w('HWPX 가로 용지 보정이 효과가 없어 원본을 사용합니다.');
    } catch (e, st) {
      _log.w('HWPX 가로 용지 보정 실패, 원본을 사용합니다: $e', stackTrace: st);
    }
    return doc;
  }

  @override
  void dispose() {
    // 네이티브(Rust) 쪽 메모리를 해제한다.
    _document?.close();
    _controller.dispose();
    super.dispose();
  }

  void _setZoom(double zoom) {
    _controller.zoom = zoom;
  }

  /// 더블탭: 폭 맞춤(1.0)이면 2배로, 그 밖이면 폭 맞춤으로 돌아간다.
  void _toggleZoom() {
    final atFit = (_controller.zoom - 1.0).abs() < 0.05;
    _setZoom(atFit ? 2.0 : 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<RhwpDocument>(
      future: _documentFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError || snapshot.data == null) {
          _log.e('HWP open failed', error: snapshot.error);
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                '한글 문서를 열 수 없습니다.\n'
                '암호가 걸렸거나 손상된 파일일 수 있습니다.\n\n'
                '${snapshot.error ?? ''}',
                textAlign: TextAlign.center,
              ),
            ),
          );
        }
        return ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            return PinchZoomDetector(
              zoom: _controller.zoom,
              minZoom: RhwpViewerController.minZoom,
              maxZoom: RhwpViewerController.maxZoom,
              onZoomChanged: _setZoom,
              onDoubleTap: _toggleZoom,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: widget.onTap,
                child: RhwpViewer(
                  document: snapshot.data!,
                  controller: _controller,
                ),
              ),
            );
          },
        );
      },
    );
  }
}
