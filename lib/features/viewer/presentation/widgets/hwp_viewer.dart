import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fadocx/core/presentation/widgets/pinch_zoom_detector.dart';
import 'package:fadocx/features/viewer/data/services/hwpx_page_fixer.dart';
import 'package:fadocx/features/viewer/domain/text_search.dart';
import 'package:fadocx/features/viewer/domain/viewer_position.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rhwp/flutter_rhwp.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:hive_flutter/hive_flutter.dart';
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
/// 5. 마지막으로 보던 쪽·배율을 기억했다가 다시 열 때 그 자리로 돌아간다.
/// 6. 오른쪽 위 버튼으로 문서 안 검색, 현재 쪽 글자 복사, 쪽 번호 이동을 할 수 있다.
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

  // ── 위치 기억 ────────────────────────────────────────
  static const String _prefsBox = 'simple_prefs';
  String get _posKey => 'hwp|${widget.filePath}';
  int _pageCount = 0;
  Timer? _saveTimer;
  bool _restored = false;

  // ── 검색 ────────────────────────────────────────────
  List<String>? _pageTexts; // 0번째가 1쪽. 처음 검색할 때 한 번만 추출한다.
  bool _loadingText = false;
  // 읽기 모드: 쪽 모양 대신 글자만 뽑아 화면 폭에 맞춰 크게 보여 준다.
  bool _reading = false;
  // 스크롤 위치로 직접 계산한 현재 쪽(1부터). 라이브러리의 쪽 번호가 스크롤을 따라가지 않는 경우를
  // 대비해 쪽 표시는 이 값을 우선 쓴다. 쪽 크기가 비슷하다고 보고 전체 길이를 쪽 수로 나눠 구한다.
  int? _scrollPage;
  // 쪽 표시를 확실히 갱신하기 위한 보조 장치: 뷰어 안의 세로 스크롤을 직접 찾아 0.25초마다 읽는다.
  // (스크롤 알림이 전달되지 않거나 라이브러리 쪽 번호가 멈추는 기기에서도 동작하도록)
  final GlobalKey _viewerKey = GlobalKey();
  ScrollableState? _vScroll;
  Timer? _pagePoll;
  double _readFont = 18;
  int _readStartPage = 0;

  @override
  void initState() {
    super.initState();
    _documentFuture = _open();
    _controller.addListener(_scheduleSave);
    _pagePoll = Timer.periodic(const Duration(milliseconds: 250), (_) => _pollPage());
  }

  /// 파일을 읽어 rhwp 문서 객체로 변환한다.
  Future<RhwpDocument> _open() async {
    _log.d('HWP open: ${widget.filePath}');
    final bytes = await File(widget.filePath).readAsBytes();
    final name = widget.fileName ?? widget.filePath.split('/').last;
    var doc = await Rhwp.open(bytes, fileName: name);
    doc = await _fixLandscapeIfNeeded(doc, bytes, name);
    _document = doc;
    try {
      _pageCount = await doc.pageCount;
    } catch (_) {}
    unawaited(_restorePosition());
    return doc;
  }

  /// 저장된 쪽·배율로 돌아간다(문서가 그려진 다음에 한 번만).
  Future<void> _restorePosition() async {
    try {
      final box = await Hive.openBox(_prefsBox);
      final pos = ViewerPosition.decode(box.get(_posKey));
      if (pos == null || _pageCount < 1) {
        _restored = true;
        return;
      }
      final p = pos.clampTo(_pageCount);
      // 뷰어가 화면에 붙은 뒤여야 이동이 먹히므로 잠시 기다린다.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (!mounted) return;
      _controller.zoom = p.zoom;
      if (p.page > 1) await _controller.goToPage(p.page - 1);
    } catch (e) {
      _log.d('HWP 위치 복원 건너뜀: $e');
    } finally {
      _restored = true;
    }
  }

  /// 쪽·배율이 바뀌면 잠깐 모았다가(0.6초) 저장한다.
  void _scheduleSave() {
    if (!_restored) return; // 복원 중의 초기값으로 덮어쓰지 않는다.
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _savePosition);
  }

  Future<void> _savePosition() async {
    try {
      final box = await Hive.openBox(_prefsBox);
      final pos = ViewerPosition(
        page: _visiblePage0 + 1,
        zoom: _controller.zoom,
      );
      await box.put(_posKey, pos.encode());
    } catch (_) {}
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
    _pagePoll?.cancel();
    _saveTimer?.cancel();
    if (_restored) unawaited(_savePosition());
    _controller.removeListener(_scheduleSave);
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

  // ── 검색 / 복사 / 쪽 이동 ───────────────────────────
  /// 모든 쪽의 글자를 한 번만 뽑아 둔다(이후 검색은 메모리에서 바로 한다).
  Future<List<String>> _ensureTexts() async {
    final cached = _pageTexts;
    if (cached != null) return cached;
    final doc = _document;
    if (doc == null) return const [];
    setState(() => _loadingText = true);
    final out = <String>[];
    try {
      for (var i = 0; i < _pageCount; i++) {
        try {
          out.add(await doc.extractText(page: i));
        } catch (_) {
          out.add('');
        }
        // 긴 문서에서 화면이 멈추지 않도록 틈틈이 양보한다.
        if (i % 8 == 7) await Future<void>.delayed(Duration.zero);
      }
    } finally {
      if (mounted) setState(() => _loadingText = false);
    }
    _pageTexts = out;
    return out;
  }

  Future<void> _openSearch() async {
    final texts = await _ensureTexts();
    if (!mounted) return;
    final page = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _HwpSearchSheet(pageTexts: texts),
    );
    if (page != null) await _controller.goToPage(page - 1);
  }

  /// 지금 보고 있는 쪽(0부터). 스크롤 계산값이 있으면 그것을 우선한다.
  int get _visiblePage0 => (_scrollPage ?? (_controller.currentPage + 1)) - 1;

  /// 스크롤 위치(맨 위 = 1쪽, 맨 아래 = 마지막 쪽)로 현재 쪽을 계산한다.
  int? _pageFromMetrics(ScrollMetrics m) {
    if (m.axis != Axis.vertical || _pageCount < 1) return null;
    final total = m.maxScrollExtent + m.viewportDimension;
    if (total <= 0) return null;
    int page;
    if (m.pixels >= m.maxScrollExtent - 1) {
      page = _pageCount; // 맨 아래에서는 항상 마지막 쪽
    } else {
      final line = m.pixels + m.viewportDimension * 0.25;
      page = (line / (total / _pageCount)).floor() + 1;
    }
    return page.clamp(1, _pageCount);
  }

  void _applyScrollPage(int? page) {
    if (page == null || page == _scrollPage || !mounted) return;
    setState(() => _scrollPage = page);
  }

  bool _onScrollForPage(ScrollNotification n) {
    _applyScrollPage(_pageFromMetrics(n.metrics));
    return false;
  }

  /// 뷰어 안에서 세로로 스크롤되는 목록을 찾는다(가로 스크롤 바깥 틀은 건너뛴다).
  ScrollableState? _findVerticalScrollable() {
    final root = _viewerKey.currentContext;
    if (root is! Element) return null;
    ScrollableState? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement) {
        final st = e.state;
        if (st is ScrollableState &&
            axisDirectionToAxis(st.axisDirection) == Axis.vertical) {
          found = st;
          return;
        }
      }
      e.visitChildren(visit);
    }

    root.visitChildren(visit);
    return found;
  }

  void _pollPage() {
    if (!mounted || _reading || _pageCount < 1) return;
    var sc = _vScroll;
    if (sc == null || !sc.mounted) {
      sc = _findVerticalScrollable();
      _vScroll = sc;
    }
    if (sc == null) return;
    final pos = sc.position;
    if (!pos.hasPixels || !pos.hasContentDimensions) return;
    _applyScrollPage(_pageFromMetrics(pos));
  }

  Future<void> _enterReading() async {
    final texts = await _ensureTexts();
    if (!mounted) return;
    if (texts.every((t) => t.trim().isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('글자를 뽑을 수 없는 문서입니다(그림·스캔 문서 등).')));
      return;
    }
    setState(() {
      _readStartPage = _visiblePage0;
      _reading = true;
    });
  }

  Future<void> _exitReading(int page) async {
    setState(() => _reading = false);
    if (page != _visiblePage0) {
      await _controller.goToPage(page);
    }
  }

  Future<void> _copyCurrentPage() async {
    final doc = _document;
    if (doc == null) return;
    String text;
    try {
      text = (await doc.extractText(page: _visiblePage0)).trim();
    } catch (_) {
      text = '';
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (text.isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('이 쪽에는 복사할 글자가 없습니다.')));
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    messenger.showSnackBar(SnackBar(
        content: Text('${_visiblePage0 + 1}쪽 글자를 복사했습니다.')));
  }

  Future<void> _askPage() async {
    final input = TextEditingController();
    final page = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('쪽으로 이동'),
        content: TextField(
          controller: input,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: '1 ~ $_pageCount'),
          onSubmitted: (v) => Navigator.pop(ctx, int.tryParse(v)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(input.text)),
            child: const Text('이동'),
          ),
        ],
      ),
    );
    input.dispose();
    if (page != null && page >= 1) {
      await _controller.goToPage(page > _pageCount ? _pageCount - 1 : page - 1);
    }
  }

  Widget _overlayButtons() {
    final scheme = Theme.of(context).colorScheme;
    Widget btn(IconData icon, String tip, VoidCallback? onTap) => IconButton(
          tooltip: tip,
          icon: Icon(icon, size: 20),
          onPressed: onTap,
          visualDensity: VisualDensity.compact,
        );
    return Positioned(
      right: 8,
      bottom: 88,
      child: Material(
        color: scheme.surface.withValues(alpha: 0.92),
        elevation: 3,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _loadingText
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : btn(Icons.search, '문서 안 검색', _openSearch),
              btn(Icons.chrome_reader_mode_outlined, '읽기 모드', _enterReading),
              btn(Icons.copy_all_outlined, '현재 쪽 글자 복사', _copyCurrentPage),
              ListenableBuilder(
                listenable: _controller,
                builder: (context, _) => TextButton(
                  onPressed: _pageCount > 0 ? _askPage : null,
                  child: Text('${_scrollPage ?? (_controller.currentPage + 1)} / $_pageCount'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
        return Stack(
          children: [
            Positioned.fill(
              child: ListenableBuilder(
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
                      child: NotificationListener<ScrollNotification>(
                        onNotification: _onScrollForPage,
                        child: KeyedSubtree(
                          key: _viewerKey,
                          child: RhwpViewer(
                          document: snapshot.data!,
                          controller: _controller,
                          svgBuilder: hwpSvgBuilder,
                        ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            _overlayButtons(),
            if (_reading && _pageTexts != null)
              Positioned.fill(
                child: _HwpReadingView(
                  pageTexts: _pageTexts!,
                  startPage: _readStartPage,
                  fontSize: _readFont,
                  onFontChanged: (v) => setState(() => _readFont = v),
                  onClose: _exitReading,
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 검색창: 글자를 입력하면 일치하는 쪽과 앞뒤 문맥을 목록으로 보여 주고, 누르면 그 쪽으로 이동한다.
class _HwpSearchSheet extends StatefulWidget {
  const _HwpSearchSheet({required this.pageTexts});

  final List<String> pageTexts;

  @override
  State<_HwpSearchSheet> createState() => _HwpSearchSheetState();
}

class _HwpSearchSheetState extends State<_HwpSearchSheet> {
  final TextEditingController _query = TextEditingController();
  List<TextMatch> _results = const [];

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _query,
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: '찾을 글자를 입력하세요',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (v) =>
                    setState(() => _results = findMatches(widget.pageTexts, v)),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _query.text.trim().isEmpty
                      ? ''
                      : _results.isEmpty
                          ? '일치하는 내용이 없습니다.'
                          : '${_results.length}건${_results.length >= 200 ? ' 이상' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
            Expanded(
              child: ListView.separated(
                itemCount: _results.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (ctx, i) {
                  final m = _results[i];
                  return ListTile(
                    dense: true,
                    leading: Text('${m.page}쪽'),
                    title: Text(m.snippet, maxLines: 2, overflow: TextOverflow.ellipsis),
                    onTap: () => Navigator.pop(context, m.page),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}


/// 읽기 모드: 쪽마다 뽑아 둔 글자를 큰 글씨로 보여 준다. 좌우로 쓸어 쪽을 넘기고, 글자 크기를 바꿀 수 있다.
/// 닫으면 지금 보던 쪽으로 원래 화면이 이동한다.
class _HwpReadingView extends StatefulWidget {
  const _HwpReadingView({
    required this.pageTexts,
    required this.startPage,
    required this.fontSize,
    required this.onFontChanged,
    required this.onClose,
  });

  final List<String> pageTexts;
  final int startPage; // 0부터
  final double fontSize;
  final ValueChanged<double> onFontChanged;
  final ValueChanged<int> onClose;

  @override
  State<_HwpReadingView> createState() => _HwpReadingViewState();
}

class _HwpReadingViewState extends State<_HwpReadingView> {
  late final PageController _pages;
  late int _page;

  @override
  void initState() {
    super.initState();
    _page = widget.startPage.clamp(0, widget.pageTexts.length - 1);
    _pages = PageController(initialPage: _page);
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      child: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: '원래 화면으로',
                  icon: const Icon(Icons.close),
                  onPressed: () => widget.onClose(_page),
                ),
                Text('읽기 모드  ${_page + 1} / ${widget.pageTexts.length}'),
                const Spacer(),
                IconButton(
                  tooltip: '글자 작게',
                  icon: const Icon(Icons.text_decrease),
                  onPressed: widget.fontSize > 12
                      ? () => widget.onFontChanged(widget.fontSize - 2)
                      : null,
                ),
                IconButton(
                  tooltip: '글자 크게',
                  icon: const Icon(Icons.text_increase),
                  onPressed: widget.fontSize < 36
                      ? () => widget.onFontChanged(widget.fontSize + 2)
                      : null,
                ),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: PageView.builder(
                controller: _pages,
                itemCount: widget.pageTexts.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (ctx, i) {
                  final t = widget.pageTexts[i].trim();
                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 96),
                    child: SelectableText(
                      t.isEmpty ? '(이 쪽에는 글자가 없습니다)' : t,
                      style: TextStyle(
                        fontSize: widget.fontSize,
                        height: 1.6,
                        color: t.isEmpty ? scheme.outline : null,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}


/// 표 칸 안 글자 잘림 방지용 SVG 가공.
///
/// 한글 문서 렌더러는 표 칸마다 "칸 크기만큼만 보이게" 하는 자르기 영역(clip-path)을 둔다.
/// 그런데 휴대폰에는 문서가 쓴 글꼴이 없어 대체 글꼴로 그려지고, 글자 폭이 달라져
/// 칸 오른쪽 끝의 숫자·글자가 잘려 보였다(예: 35,735 → 35,73).
/// 칸 자르기 영역만 제거해 글자가 끝까지 보이게 한다(본문 영역 자르기는 유지).
String hwpRelaxCellClips(String svg) {
  return svg.replaceAll(RegExp(r'\sclip-path="url\(#cell-clip-[^")]*\)"'), '');
}

/// RhwpViewer에 넘기는 쪽 그리기 함수: 가공한 SVG를 기본 방식 그대로 그린다.
Widget hwpSvgBuilder(BuildContext context, String svg) {
  return SvgPicture.string(
    hwpRelaxCellClips(svg),
    fit: BoxFit.contain,
    clipBehavior: Clip.antiAlias,
  );
}
