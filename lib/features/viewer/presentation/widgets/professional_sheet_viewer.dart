import 'dart:io';

import 'package:fadocx/core/presentation/widgets/pinch_zoom_detector.dart';
import 'package:file_picker/file_picker.dart';
import 'package:fadocx/features/viewer/domain/entities/sheet_entity.dart';
import 'package:fadocx/features/viewer/domain/sheet_layout.dart';
import 'package:fadocx/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

typedef _ColumnWindow = ({int first, int last});

/// Professional Spreadsheet Viewer — virtualized for 50k+ rows and many columns.
///
/// [작동원리]
/// - 열 폭은 파일에 저장된 값을 쓰고(없으면 내용 길이로 추정), 병합 셀과 '글이 길면 오른쪽
///   빈 칸으로 이어서 보여 주기'를 엑셀처럼 처리한다(sheet_layout.dart).
/// - 행은 화면에 보이는 것만, 열도 화면에 보이는 범위(+여유)만 위젯으로 만든다.
/// - 두 손가락 핀치로 확대/축소한다(글자 크기는 최소 [_minFontSize]로 읽을 수 있게 유지).
class ProfessionalSheetViewer extends StatefulWidget {
  final SheetEntity sheet;
  final void Function(String?, String)? onSelectionChanged;
  final double initialZoom;

  /// 핀치로 배율이 바뀌어 손가락을 뗐을 때 호출된다(부모가 배율 표시를 갱신).
  final ValueChanged<double>? onZoomChanged;

  const ProfessionalSheetViewer({
    required this.sheet,
    this.onSelectionChanged,
    this.initialZoom = 1.0,
    this.onZoomChanged,
    super.key,
  });

  @override
  State<ProfessionalSheetViewer> createState() =>
      _ProfessionalSheetViewerState();
}

class _ProfessionalSheetViewerState extends State<ProfessionalSheetViewer> {
  late ScrollController _hController;
  late ScrollController _vDataController;
  late ScrollController _vRowController;

  bool _syncingV = false;

  double _zoom = 1.0;
  final ValueNotifier<bool> _pinching = ValueNotifier<bool>(false);

  // Selection
  int? _selRow;
  int? _selCol;
  int? _selCellRow;
  int? _selCellCol;
  bool _selectAll = false;

  late List<List<String>> _rows;
  late List<String> _headers;

  // 열 폭(확대 100% 기준, 0 = 숨김 열). 사용자가 끌어서 바꿀 수 있다.
  late List<double> _colWidths;
  // 현재 배율을 곱한 열 폭과 누적 위치(길이 n+1).
  List<double> _scaledWidths = const [];
  List<double> _offsets = const [0.0];

  // 틀 고정: 첫 행(데이터 첫 줄)과 첫 열(A열)을 스크롤해도 계속 보이게 한다.
  // 위에서부터 고정할 행 수(0~4). 칩을 누를 때마다 0→1→2→3→4→0으로 바뀐다.
  int _freezeRows = 0;
  // 왼쪽에서부터 고정할 열 수(0~3). 칩을 누를 때마다 0→1→2→3→0으로 바뀐다.
  int _freezeCols = 0;
  // 스크롤되는 열이 최소 1개는 남도록 고정 열 수를 제한한다.
  int get _baseCol {
    final max = _colWidths.length - 1;
    return max <= 0 ? 0 : (_freezeCols > max ? max : _freezeCols);
  }

  // 필터·정렬: [_rowMap]이 null이 아니면 화면에는 그 목록의 행만, 그 순서로 보인다.
  int? _filterCol;
  String _filterText = '';
  int? _sortCol;
  bool _sortAsc = true;
  List<int>? _rowMap;
  double get _originX => _offsets.length > _baseCol ? _offsets[_baseCol] : 0.0;
  // 고정 열(A열) 하나만 그리기 위한 폭/위치 목록
  List<double> _frozenWidths = const [];
  List<double> _frozenOffsets = const [0.0];

  // 가로 병합(행 -> 첫 열 -> 열 개수)과 행별 '넓게 그릴 셀' 캐시(배율과 무관).
  late Map<int, Map<int, int>> _mergeSpans;
  final Map<int, Map<int, int>> _spanCache = <int, Map<int, int>>{};

  // 화면에 보이는 열 범위(가상화)
  final ValueNotifier<_ColumnWindow> _window =
      ValueNotifier<_ColumnWindow>((first: 0, last: 0));
  double _viewportWidth = 0;

  static const _baseCellH = 40.0;
  static const _baseRowHdrW = 52.0;
  static const _baseColHdrH = 40.0;
  static const _baseFontSize = 12.0;
  static const _minFontSize = 8.0;
  static const _minZoom = 0.3;
  static const _maxZoom = 3.0;

  // Drag state for column resize
  int? _resizingCol;
  double _resizeStartX = 0;
  double _resizeStartW = 0;

  @override
  void initState() {
    super.initState();
    _hController = ScrollController();
    _vDataController = ScrollController();
    _vRowController = ScrollController();
    _zoom = widget.initialZoom.clamp(_minZoom, _maxZoom).toDouble();

    _vRowController.addListener(_syncRowToData);
    _vDataController.addListener(_syncDataToRow);
    _hController.addListener(_updateWindow);
    _prepareData();
  }

  @override
  void didUpdateWidget(covariant ProfessionalSheetViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialZoom != widget.initialZoom) {
      final next = widget.initialZoom.clamp(_minZoom, _maxZoom).toDouble();
      if ((next - _zoom).abs() > 0.001) {
        setState(() {
          _zoom = next;
          _recomputeLayout();
        });
      }
    }
  }

  void _prepareData() {
    final colCount = widget.sheet.colCount;
    _headers = _colLabels(colCount);
    _rows = widget.sheet.rows.map((row) {
      final r = List<String>.from(row);
      if (r.length < colCount) {
        r.addAll(List.filled(colCount - r.length, ''));
      } else {
        r.length = colCount;
      }
      return r;
    }).toList();
    _colWidths = resolveColumnWidths(
      rows: _rows,
      colCount: colCount,
      fileWidths: widget.sheet.colWidths,
      fontSize: _baseFontSize,
    );
    _mergeSpans = horizontalMergeSpans(widget.sheet.merges);
    _spanCache.clear();
    _rebuildRowMap();
    _recomputeLayout();
  }

  /// 배율이나 열 폭이 바뀔 때 폭 목록과 누적 위치를 다시 계산한다.
  void _recomputeLayout() {
    _scaledWidths =
        List<double>.generate(_colWidths.length, (i) => _colWidths[i] * _zoom);
    _offsets = prefixOffsets(_scaledWidths);
    _frozenWidths = _scaledWidths.take(_baseCol).toList();
    _frozenOffsets = prefixOffsets(_frozenWidths);
    _updateWindow();
  }

  /// 가로 스크롤 위치와 화면 폭으로 '지금 그릴 열 범위'를 구한다.
  void _updateWindow() {
    final x = (_hController.hasClients ? _hController.offset : 0.0) + _originX;
    final width = _viewportWidth > 0 ? _viewportWidth : 600.0;
    final next = visibleColumnRange(_offsets, x, width);
    if (_window.value != next) {
      _window.value = next;
    }
  }

  Map<int, int> _spansFor(int ri) {
    if (_spanCache.length > 4000) _spanCache.clear();
    return _spanCache.putIfAbsent(
      ri,
      () => rowSpans(
        _rows[ri],
        _colWidths,
        fontSize: _baseFontSize,
        mergeSpans: _mergeSpans[ri],
      ),
    );
  }

  List<String> _colLabels(int count) {
    final h = <String>[];
    for (int i = 0; i < count; i++) {
      var v = i;
      var l = '';
      do {
        l = String.fromCharCode(65 + (v % 26)) + l;
        v = (v ~/ 26) - 1;
      } while (v >= 0);
      h.add(l);
    }
    return h;
  }

  void _syncRowToData() {
    if (_syncingV || !_vDataController.hasClients) return;
    _syncingV = true;
    _vDataController.jumpTo(_vRowController.offset);
    _syncingV = false;
  }

  void _syncDataToRow() {
    if (_syncingV || !_vRowController.hasClients) return;
    _syncingV = true;
    _vRowController.jumpTo(_vDataController.offset);
    _syncingV = false;
  }

  double get _cellH => _baseCellH * _zoom;
  double get _rowHdrW => _baseRowHdrW * _zoom;
  double get _colHdrH => _baseColHdrH * _zoom;
  double get _totalW => _offsets.isEmpty ? 0.0 : _offsets.last - _originX;

  /// 글자 크기: 배율을 따라가되 너무 작아져 읽을 수 없게 되지는 않는다.
  double get _fontSize =>
      (_baseFontSize * _zoom).clamp(_minFontSize, 40.0).toDouble();
  double get _headerFontSize =>
      (11.0 * _zoom).clamp(_minFontSize, 32.0).toDouble();

  String _formatNumber(BuildContext context, int value) {
    final locale = Localizations.localeOf(context);
    return NumberFormat.decimalPattern(locale.toLanguageTag()).format(value);
  }

  // ── Pinch zoom ─────────────────────────────────────────
  /// 핀치로 배율을 바꾼다. 보던 위치가 크게 밀리지 않게 스크롤 위치도 같은 비율로 옮긴다.
  void _applyZoom(double zoom) {
    final next = zoom.clamp(_minZoom, _maxZoom).toDouble();
    if ((next - _zoom).abs() < 0.001) return;
    final ratio = next / _zoom;
    final hOff = _hController.hasClients ? _hController.offset : 0.0;
    final vOff = _vDataController.hasClients ? _vDataController.offset : 0.0;
    setState(() {
      _zoom = next;
      _recomputeLayout();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_hController.hasClients) {
        _hController.jumpTo((hOff * ratio)
            .clamp(0.0, _hController.position.maxScrollExtent)
            .toDouble());
      }
      if (_vDataController.hasClients) {
        _vDataController.jumpTo((vOff * ratio)
            .clamp(0.0, _vDataController.position.maxScrollExtent)
            .toDouble());
      }
    });
  }

  // ── Selection ──────────────────────────────────────────
  void _toggleRow(int r) {
    setState(() {
      _selectAll = false;
      if (_selRow == r) {
        _selRow = null;
      } else {
        _selRow = r;
        _selCol = null;
        _selCellRow = null;
        _selCellCol = null;
      }
    });
    _notifySelection();
  }

  void _toggleCol(int c) {
    setState(() {
      _selectAll = false;
      if (_selCol == c) {
        _selCol = null;
      } else {
        _selCol = c;
        _selRow = null;
        _selCellRow = null;
        _selCellCol = null;
      }
    });
    _notifySelection();
  }

  void _toggleCell(int r, int c) {
    setState(() {
      _selectAll = false;
      if (_selCellRow == r && _selCellCol == c) {
        _selCellRow = null;
        _selCellCol = null;
      } else {
        _selCellRow = r;
        _selCellCol = c;
        _selRow = null;
        _selCol = null;
      }
    });
    _notifySelection();
  }

  void _toggleSelectAll() {
    setState(() {
      if (_selectAll) {
        _selectAll = false;
        _selRow = null;
        _selCol = null;
        _selCellRow = null;
        _selCellCol = null;
      } else {
        _selectAll = true;
        _selRow = null;
        _selCol = null;
        _selCellRow = null;
        _selCellCol = null;
      }
    });
    _notifySelection();
  }

  void _clearSelection() => setState(() {
        _selectAll = false;
        _selRow = null;
        _selCol = null;
        _selCellRow = null;
        _selCellCol = null;
      });

  /// Public method to scroll to cell - called from viewer screen search
  void scrollToCell(int row, int col) {
    if (row < 0 || col < 0 || row >= _rows.length || col >= _headers.length) {
      return;
    }
    final pos = _rowMap != null ? _rowMap!.indexOf(row) : row - _freezeSkip;
    final targetY = (pos < 0 ? 0 : pos) * _cellH;
    if (_vDataController.hasClients) {
      _vDataController.animateTo(
          targetY.clamp(0.0, _vDataController.position.maxScrollExtent),
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut);
    }
    final targetX = (_offsets[col] - _originX).clamp(0.0, double.infinity).toDouble();
    if (_hController.hasClients) {
      _hController.animateTo(
          targetX.clamp(0.0, _hController.position.maxScrollExtent),
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut);
    }
    setState(() {
      _selCellRow = row;
      _selCellCol = col;
      _selRow = null;
      _selCol = null;
      _selectAll = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _notifySelection());
  }

  void _notifySelection() {
    if (widget.onSelectionChanged == null) return;
    if (_selectAll) {
      final allData = _rows.map((r) => r.join(',')).join('\n');
      widget.onSelectionChanged!(
        'All (${_formatNumber(context, _rows.length)}×${_formatNumber(context, _headers.length)})',
        allData,
      );
    } else if (_selCellRow != null && _selCellCol != null) {
      final cellRef = '${_headers[_selCellCol!]}${_selCellRow! + 1}';
      final value = _rows[_selCellRow!][_selCellCol!];
      widget.onSelectionChanged!(cellRef, value);
    } else if (_selRow != null) {
      final rowValues = _rows[_selRow!].join(', ');
      widget.onSelectionChanged!(
        'Row ${_formatNumber(context, _selRow! + 1)}',
        rowValues,
      );
    } else if (_selCol != null) {
      final colValues = _rows.map((r) => r[_selCol!]).join(', ');
      widget.onSelectionChanged!('Col ${_headers[_selCol!]}', colValues);
    } else {
      widget.onSelectionChanged!(null, '');
    }
  }

  bool _isHighlighted(int ri, int ci) {
    if (_selectAll) return true;
    if (_selRow == ri) return true;
    if (_selCol == ci) return true;
    if (_selCellRow == ri && _selCellCol == ci) return true;
    return false;
  }

  bool _isCellSelected(int ri, int ci) =>
      _selCellRow == ri && _selCellCol == ci;

  // ── Column resize ──────────────────────────────────────
  void _onColResizeStart(int ci, double startX) {
    setState(() {
      _resizingCol = ci;
      _resizeStartX = startX;
      _resizeStartW = _colWidths[ci];
    });
  }

  void _onColResizeUpdate(double globalX) {
    if (_resizingCol == null) return;
    final dx = (globalX - _resizeStartX) / _zoom;
    final newW =
        (_resizeStartW + dx).clamp(40.0, 800.0).toDouble(); // Max 800 for wide cols
    setState(() {
      _colWidths[_resizingCol!] = newW;
      _spanCache.clear();
      _recomputeLayout();
    });
  }

  void _onColResizeEnd() {
    setState(() => _resizingCol = null);
  }

  /// 실제로 고정되는 행 수(전체 행 수를 넘지 않게).
  int get _freezeSkip => _freezeRows > _rows.length ? _rows.length : _freezeRows;

  void _toggleFreezeRow() {
    setState(() {
      _freezeRows = (_freezeRows + 1) % 5;
      _rebuildRowMap();
    });
  }

  /// 필터·정렬 조건에 맞춰 화면에 보일 행 목록을 다시 만든다(조건이 없으면 null).
  void _rebuildRowMap() {
    final active = (_filterCol != null && _filterText.trim().isNotEmpty) ||
        _sortCol != null;
    _rowMap = active
        ? filterSortRows(
            rows: _rows,
            startRow: _freezeSkip,
            filterCol: _filterCol,
            filterText: _filterText,
            sortCol: _sortCol,
            ascending: _sortAsc,
          )
        : null;
  }

  int get _displayCount =>
      _rowMap != null ? _rowMap!.length : _rows.length - _freezeSkip;

  int _displayRow(int i) => _rowMap != null ? _rowMap![i] : i + _freezeSkip;

  /// 열 이름(A, B…)에 첫 제목 줄의 글자를 덧붙여 고르기 쉽게 한다.
  String _colChoiceLabel(int c) {
    final hdrRow = _rows[(_freezeSkip > 0 ? _freezeSkip - 1 : 0)
        .clamp(0, _rows.length - 1)];
    var t = c < hdrRow.length ? hdrRow[c].replaceAll('\n', ' ').trim() : '';
    if (t.length > 14) t = '${t.substring(0, 14)}…';
    return t.isEmpty ? _headers[c] : '${_headers[c]}  $t';
  }

  Future<void> _openFilterSheet() async {
    var col = _filterCol ?? _sortCol ?? 0;
    if (col >= _colWidths.length || _colWidths[col] <= 0) {
      // 숨김 열은 목록에 없으므로 처음 보이는 열로 맞춘다.
      col = _colWidths.indexWhere((w) => w > 0);
      if (col < 0) return;
    }
    final input = TextEditingController(text: _filterText);
    var sortMode = _sortCol == null ? 0 : (_sortAsc ? 1 : 2); // 0 없음, 1 오름, 2 내림
    final applied = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('필터 · 정렬'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('열 선택'),
                DropdownButton<int>(
                  isExpanded: true,
                  value: col,
                  items: [
                    for (var c = 0; c < _headers.length; c++)
                      if (_colWidths[c] > 0)
                        DropdownMenuItem(value: c, child: Text(_colChoiceLabel(c), overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (v) => setLocal(() => col = v ?? col),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: input,
                  decoration: const InputDecoration(
                    labelText: '이 글자가 들어간 행만 보기',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                const Text('정렬'),
                Wrap(spacing: 8, children: [
                  ChoiceChip(label: const Text('안 함'), selected: sortMode == 0, onSelected: (_) => setLocal(() => sortMode = 0)),
                  ChoiceChip(label: const Text('오름차순'), selected: sortMode == 1, onSelected: (_) => setLocal(() => sortMode = 1)),
                  ChoiceChip(label: const Text('내림차순'), selected: sortMode == 2, onSelected: (_) => setLocal(() => sortMode = 2)),
                ]),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                input.text = '';
                sortMode = 0;
                Navigator.pop(ctx, true);
              },
              child: const Text('해제'),
            ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('적용')),
          ],
        ),
      ),
    );
    // 대화상자가 닫히는 애니메이션 동안 입력칸이 아직 쓰이므로 여기서 dispose하지 않는다(오류 방지).
    final text = input.text;
    if (applied != true || !mounted) return;
    setState(() {
      _filterCol = text.trim().isEmpty ? null : col;
      _filterText = text;
      _sortCol = sortMode == 0 ? null : col;
      _sortAsc = sortMode != 2;
      _rebuildRowMap();
    });
    if (_vDataController.hasClients) _vDataController.jumpTo(0);
  }

  /// 지금 화면에 보이는 그대로(고정 행 + 필터·정렬 결과, 숨김 열 제외) CSV 파일로 저장한다.
  Future<void> _exportCsv() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final visible = <List<String>>[
        for (var r = 0; r < _freezeSkip; r++) _rows[r],
        for (var i = 0; i < _displayCount; i++) _rows[_displayRow(i)],
      ];
      final hidden = <int>{
        for (var c = 0; c < _colWidths.length; c++)
          if (_colWidths[c] <= 0) c,
      };
      final csv = rowsToCsv(visible, hiddenCols: hidden);
      final dir = await FilePicker.getDirectoryPath(dialogTitle: 'CSV를 저장할 폴더 선택');
      if (dir == null) return;
      final base = widget.sheet.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      var target = File('$dir/$base.csv');
      var n = 1;
      while (target.existsSync()) {
        target = File('$dir/$base ($n).csv');
        n++;
      }
      await target.writeAsString(csv);
      messenger.showSnackBar(SnackBar(content: Text('저장했습니다: ${target.path}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('저장하지 못했습니다: $e')));
    }
  }

  void _toggleFreezeCol() {
    setState(() {
      _freezeCols = (_freezeCols + 1) % 4;
      _recomputeLayout();
    });
    // 열 기준점이 바뀌었으므로 가로 위치를 처음으로 되돌린다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _hController.hasClients) _hController.jumpTo(0);
    });
  }

  @override
  void dispose() {
    _vRowController.removeListener(_syncRowToData);
    _vDataController.removeListener(_syncDataToRow);
    _hController.removeListener(_updateWindow);
    _hController.dispose();
    _vDataController.dispose();
    _vRowController.dispose();
    _window.dispose();
    _pinching.dispose();
    super.dispose();
  }

  /// 한 줄(데이터 행)을 만드는 공통 함수. 위쪽 고정 줄과 스크롤 목록이 같이 쓴다.
  Widget _dataRowWidget(int ri, double ch, double fontSize, _ColumnWindow win,
      _ThemeColors colors) {
    return _DataRow(
      row: _rows[ri],
      ri: ri,
      widths: _scaledWidths,
      offsets: _offsets,
      window: win,
      baseCol: _baseCol,
      originX: _originX,
      spans: _spansFor(ri),
      ch: ch,
      colors: colors,
      odd: ri.isOdd,
      isHighlighted: _isHighlighted,
      isCellSelected: _isCellSelected,
      onCellTap: _toggleCell,
      fontSize: fontSize,
    );
  }

  /// 왼쪽 패널의 한 줄: 행 번호 + (열 고정이면) A열 셀.
  Widget _leftRowWidget(BuildContext ctx, int ri, double ch, double rhw,
      double fontSize, double hdrFontSize, _ThemeColors colors) {
    final hdr = _RowHdrCell(
      label: _formatNumber(ctx, ri + 1),
      h: ch,
      colors: colors,
      sel: _selRow == ri || _selectAll,
      fontSize: hdrFontSize,
      onTap: () => _toggleRow(ri),
    );
    if (_baseCol == 0) return hdr;
    return Row(children: [
      SizedBox(width: rhw, height: ch, child: hdr),
      _DataRow(
        row: _rows[ri],
        ri: ri,
        widths: _frozenWidths,
        offsets: _frozenOffsets,
        window: (first: 0, last: _baseCol),
        baseCol: 0,
        originX: 0,
        spans: const <int, int>{},
        ch: ch,
        colors: colors,
        odd: ri.isOdd,
        isHighlighted: _isHighlighted,
        isCellSelected: _isCellSelected,
        onCellTap: _toggleCell,
        fontSize: fontSize,
      ),
    ]);
  }

  Widget _freezeButtons(_ThemeColors c) {
    Widget chip(String label, bool on, VoidCallback onTap) => FilterChip(
          label: Text(label, style: const TextStyle(fontSize: 12)),
          selected: on,
          onSelected: (_) => onTap(),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        );
    return Positioned(
      left: 8,
      right: 8,
      bottom: 88,
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 6,
        runSpacing: 2,
        children: [
          chip(_freezeRows == 0 ? '행 고정' : '위 $_freezeRows행 고정',
              _freezeRows > 0, _toggleFreezeRow),
          chip(_freezeCols == 0 ? '열 고정' : '왼쪽 $_freezeCols열 고정',
              _freezeCols > 0, _toggleFreezeCol),
          chip(_rowMap == null ? '필터·정렬' : '필터·정렬 (${_rowMap!.length}행)',
              _rowMap != null, _openFilterSheet),
          chip('CSV 저장', false, _exportCsv),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_rows.isEmpty) {
      return Center(
          child: Text(
              AppLocalizations.of(context)!.sheetNoData(widget.sheet.name)));
    }

    final colors = _ThemeColors.of(context);
    final ch = _cellH;
    final rhw = _rowHdrW;
    final chh = _colHdrH;
    final totalW = _totalW;
    final fontSize = _fontSize;
    final hdrFontSize = _headerFontSize;
    final physics = PinchLockScrollPhysics(_pinching);
    final skip = _freezeSkip;
    final leftW = rhw + _offsets[_baseCol];

    return Stack(
      children: [
        Positioned.fill(
          child: PinchZoomDetector(
            zoom: _zoom,
            minZoom: _minZoom,
            maxZoom: _maxZoom,
            pinching: _pinching,
            onZoomChanged: _applyZoom,
            onZoomEnd: () => widget.onZoomChanged?.call(_zoom),
            child: GestureDetector(
              // Global drag handler when resizing
              onHorizontalDragUpdate: _resizingCol != null
                  ? (d) => _onColResizeUpdate(d.globalPosition.dx)
                  : null,
              onHorizontalDragEnd:
                  _resizingCol != null ? (_) => _onColResizeEnd() : null,
              onTap: _clearSelection,
              behavior: HitTestBehavior.translucent,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 왼쪽 고정 패널: 모서리 + 행 번호(+ 고정된 A열)
                  SizedBox(
                    width: leftW,
                    child: Column(
                      children: [
                        Row(children: [
                          _cornerCell(rhw, chh, colors, hdrFontSize),
                          for (var fc = 0; fc < _baseCol; fc++)
                            _ColHdrCell(
                              label: _headers[fc],
                              w: _scaledWidths[fc],
                              h: chh,
                              colors: colors,
                              sel: _selCol == fc || _selectAll,
                              fontSize: hdrFontSize,
                              onTap: () => _toggleCol(fc),
                              onResizeStart: (dx) => _onColResizeStart(fc, dx),
                              onResizeUpdate:
                                  _resizingCol == fc ? _onColResizeUpdate : null,
                              onResizeEnd:
                                  _resizingCol == fc ? _onColResizeEnd : null,
                              isResizing: _resizingCol == fc,
                            ),
                        ]),
                        for (var fr = 0; fr < skip; fr++)
                          _leftRowWidget(
                              context, fr, ch, rhw, fontSize, hdrFontSize, colors),
                        Expanded(
                          child: ListView.builder(
                            controller: _vRowController,
                            physics: physics,
                            itemExtent: ch,
                            itemCount: _displayCount,
                            cacheExtent: 800,
                            padding: EdgeInsets.zero,
                            itemBuilder: (ctx, i) => _leftRowWidget(ctx,
                                _displayRow(i), ch, rhw, fontSize, hdrFontSize, colors),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (ctx, constraints) {
                        if ((constraints.maxWidth - _viewportWidth).abs() > 1) {
                          _viewportWidth = constraints.maxWidth;
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _updateWindow();
                          });
                        }
                        final availableHeight = constraints.maxHeight;
                        final dataHeight = availableHeight - chh - skip * ch;
                        return SingleChildScrollView(
                          controller: _hController,
                          scrollDirection: Axis.horizontal,
                          physics: physics,
                          child: SizedBox(
                            width: totalW,
                            child: ValueListenableBuilder<_ColumnWindow>(
                              valueListenable: _window,
                              builder: (ctx, win, _) => Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _colHeadersRow(colors, chh, hdrFontSize, win),
                                  for (var fr = 0; fr < skip; fr++)
                                    SizedBox(
                                      height: ch,
                                      child: _dataRowWidget(
                                          fr, ch, fontSize, win, colors),
                                    ),
                                  SizedBox(
                                    height: dataHeight < 0 ? 0 : dataHeight,
                                    child: ListView.builder(
                                      controller: _vDataController,
                                      physics: physics,
                                      itemExtent: ch,
                                      itemCount: _displayCount,
                                      cacheExtent: 800,
                                      padding: EdgeInsets.zero,
                                      itemBuilder: (ctx, i) => _dataRowWidget(
                                          _displayRow(i), ch, fontSize, win, colors),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        _freezeButtons(colors),
      ],
    );
  }

  Widget _cornerCell(double w, double h, _ThemeColors c, double fontSize) =>
      GestureDetector(
        onTap: _toggleSelectAll,
        child: Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: _selectAll ? c.selCellBg : c.header,
            border: Border(
              right: BorderSide(color: c.border, width: 0.5),
              bottom: BorderSide(color: c.border, width: 0.5),
            ),
          ),
          alignment: Alignment.center,
          child: Icon(
            _selectAll ? Icons.deselect : Icons.select_all,
            size: fontSize + 2,
            color: _selectAll ? c.selCellFg : c.headerText,
          ),
        ),
      );

  /// 열 머리글 줄: 보이는 열 범위만 만든다(고정 열은 왼쪽 패널에서 따로 그린다).
  Widget _colHeadersRow(
      _ThemeColors c, double ch, double fontSize, _ColumnWindow win) {
    final children = <Widget>[];
    final first = win.first < _baseCol ? _baseCol : win.first;
    if (first < _offsets.length && _offsets[first] - _originX > 0) {
      children.add(SizedBox(width: _offsets[first] - _originX, height: ch));
    }
    final last = win.last > _headers.length ? _headers.length : win.last;
    for (var i = first; i < last; i++) {
      final cw = _scaledWidths[i];
      if (cw <= 0.5) continue; // 숨김 열
      children.add(_ColHdrCell(
        label: _headers[i],
        w: cw,
        h: ch,
        colors: c,
        sel: _selCol == i || _selectAll,
        fontSize: fontSize,
        onTap: () => _toggleCol(i),
        onResizeStart: (dx) => _onColResizeStart(i, dx),
        onResizeUpdate: _resizingCol == i ? _onColResizeUpdate : null,
        onResizeEnd: _resizingCol == i ? _onColResizeEnd : null,
        isResizing: _resizingCol == i,
      ));
    }
    return SizedBox(height: ch, child: Row(children: children));
  }
}

// ── Row header cell ──────────────────────────────────────
class _RowHdrCell extends StatelessWidget {
  final String label;
  final double h;
  final _ThemeColors colors;
  final bool sel;
  final double fontSize;
  final VoidCallback onTap;

  const _RowHdrCell({
    required this.label,
    required this.h,
    required this.colors,
    required this.sel,
    required this.fontSize,
    required this.onTap,
  });

  @override
  Widget build(_) => GestureDetector(
        onTap: onTap,
        child: Container(
          height: h,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: sel ? colors.selRowBg : colors.header,
            border: Border(
              right: BorderSide(color: colors.border, width: 0.5),
              bottom: BorderSide(color: colors.border, width: 0.5),
            ),
          ),
          child: Text(label,
              style: TextStyle(
                color: sel ? colors.selCellFg : colors.headerText,
                fontWeight: sel ? FontWeight.w700 : FontWeight.w600,
                fontSize: fontSize,
              )),
        ),
      );
}

// ── Column header cell with RESIZABLE and VISIBLE handle ────────────────
class _ColHdrCell extends StatefulWidget {
  final String label;
  final double w;
  final double h;
  final _ThemeColors colors;
  final bool sel;
  final double fontSize;
  final VoidCallback onTap;
  final void Function(double globalX) onResizeStart;
  final void Function(double globalX)? onResizeUpdate;
  final VoidCallback? onResizeEnd;
  final bool isResizing;

  const _ColHdrCell({
    required this.label,
    required this.w,
    required this.h,
    required this.colors,
    required this.sel,
    required this.fontSize,
    required this.onTap,
    required this.onResizeStart,
    required this.onResizeUpdate,
    required this.onResizeEnd,
    required this.isResizing,
  });

  @override
  State<_ColHdrCell> createState() => _ColHdrCellState();
}

class _ColHdrCellState extends State<_ColHdrCell> {
  bool _hovering = false;

  @override
  Widget build(_) => Stack(
        clipBehavior: Clip.none,
        children: [
          // Main cell - tap to select column
          GestureDetector(
            onTap: widget.onTap,
            child: Container(
              width: widget.w,
              height: widget.h,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color:
                    widget.sel ? widget.colors.selRowBg : widget.colors.header,
                border: Border(
                  right: BorderSide(color: widget.colors.border, width: 0.5),
                  bottom: BorderSide(color: widget.colors.border, width: 0.5),
                ),
              ),
              child: Text(widget.label,
                  style: TextStyle(
                    color: widget.sel
                        ? widget.colors.selCellFg
                        : widget.colors.headerText,
                    fontWeight: FontWeight.w700,
                    fontSize: widget.fontSize,
                  )),
            ),
          ),
          // PROMINENT resize handle on right edge - vertical line with hover effect
          Positioned(
            right: -8, // Extend beyond the cell for easier grabbing
            top: 0,
            bottom: 0,
            child: MouseRegion(
              onEnter: (_) => setState(() => _hovering = true),
              onExit: (_) => setState(() => _hovering = false),
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (d) =>
                    widget.onResizeStart(d.globalPosition.dx),
                onHorizontalDragUpdate: widget.onResizeUpdate != null
                    ? (d) => widget.onResizeUpdate!(d.globalPosition.dx)
                    : null,
                onHorizontalDragEnd: widget.onResizeEnd != null
                    ? (_) => widget.onResizeEnd!()
                    : null,
                child: Container(
                  width: 16, // Wider touch area (16px)
                  alignment: Alignment.centerRight,
                  child: Container(
                    width: 4,
                    height: widget.h * 0.6,
                    decoration: BoxDecoration(
                      color: widget.isResizing
                          ? widget.colors.selCellFg
                          : (_hovering
                              ? widget.colors.selCellFg.withValues(alpha: 0.8)
                              : widget.colors.border.withValues(alpha: 0.5)),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
}

// ── Data row ─────────────────────────────────────────────
/// 한 행. 화면에 보이는 열 범위([window])만 위젯으로 만든다.
/// [spans]에 있는 셀은 여러 열 폭으로 넓게 그리고(병합/글 넘침), 덮인 열은 그리지 않는다.
class _DataRow extends StatelessWidget {
  final List<String> row;
  final int ri;
  final List<double> widths;
  final List<double> offsets;
  final _ColumnWindow window;
  final int baseCol;
  final double originX;
  final Map<int, int> spans;
  final double ch;
  final _ThemeColors colors;
  final bool odd;
  final bool Function(int ri, int ci) isHighlighted;
  final bool Function(int ri, int ci) isCellSelected;
  final void Function(int r, int c) onCellTap;
  final double fontSize;

  const _DataRow({
    required this.row,
    required this.ri,
    required this.widths,
    required this.offsets,
    required this.window,
    required this.baseCol,
    required this.originX,
    required this.spans,
    required this.ch,
    required this.colors,
    required this.odd,
    required this.isHighlighted,
    required this.isCellSelected,
    required this.onCellTap,
    required this.fontSize,
  });

  @override
  Widget build(BuildContext context) {
    final n = widths.length;
    final children = <Widget>[];
    var started = false;
    var ci = baseCol;
    while (ci < n) {
      final span = spans[ci] ?? 1;
      final end = ci + span > n ? n : ci + span;
      if (end <= window.first) {
        ci = end; // 화면 왼쪽 밖
        continue;
      }
      if (ci >= window.last) break; // 화면 오른쪽 밖
      if (!started) {
        started = true;
        if (offsets[ci] - originX > 0) {
          children.add(SizedBox(width: offsets[ci] - originX, height: ch));
        }
      }
      final w = offsets[end] - offsets[ci];
      if (w > 0.5) children.add(_cell(ci, w));
      ci = end;
    }
    return Row(children: children);
  }

  Widget _cell(int ci, double width) {
    final highlighted = isHighlighted(ri, ci);
    final cellSel = isCellSelected(ri, ci);
    final text = ci < row.length ? row[ci].replaceAll('\n', ' ') : '';

    return GestureDetector(
      onTap: () => onCellTap(ri, ci),
      child: Container(
        width: width,
        height: ch,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          color: cellSel
              ? colors.selCellBg
              : highlighted
                  ? colors.selRowBg
                  : (odd ? colors.oddRow : colors.evenRow),
          border: Border(
            right: BorderSide(color: colors.border, width: 0.5),
            bottom: BorderSide(color: colors.border, width: 0.5),
          ),
        ),
        child: cellSel
            ? Container(
                decoration: BoxDecoration(
                  border: Border.all(color: colors.selCellFg, width: 1.5),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text(text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.selCellFg,
                      fontSize: fontSize,
                      fontWeight: FontWeight.w600,
                    )),
              )
            : Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color:
                      highlighted ? colors.highlightText : colors.primaryText,
                  fontSize: fontSize,
                  fontWeight: highlighted ? FontWeight.w600 : FontWeight.normal,
                )),
      ),
    );
  }
}

// ── Grayscale theme colors (no blue) ─────────────────────
class _ThemeColors {
  final Color header;
  final Color headerText;
  final Color evenRow;
  final Color oddRow;
  final Color primaryText;
  final Color secondaryText;
  final Color border;
  final Color statusBar;
  final Color toolbar;
  final Color toolbarText;
  final Color toolbarIcon;
  final Color toolbarBtnBg;
  final Color selCellBg;
  final Color selCellFg;
  final Color selRowBg;
  final Color highlightText;

  const _ThemeColors({
    required this.header,
    required this.headerText,
    required this.evenRow,
    required this.oddRow,
    required this.primaryText,
    required this.secondaryText,
    required this.border,
    required this.statusBar,
    required this.toolbar,
    required this.toolbarText,
    required this.toolbarIcon,
    required this.toolbarBtnBg,
    required this.selCellBg,
    required this.selCellFg,
    required this.selRowBg,
    required this.highlightText,
  });

  factory _ThemeColors.of(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;

    if (dark) {
      return const _ThemeColors(
        header: Color(0xFF2D2D2D),
        headerText: Color(0xFFE0E0E0),
        evenRow: Color(0xFF141414),
        oddRow: Color(0xFF1C1C1C),
        primaryText: Color(0xFFE0E0E0),
        secondaryText: Color(0xFF999999),
        border: Color(0xFF393939),
        statusBar: Color(0xFF242424),
        toolbar: Color(0xFF1A1A1A),
        toolbarText: Color(0xFFD0D0D0),
        toolbarIcon: Color(0xFFB0B0B0),
        toolbarBtnBg: Color(0xFF2D2D2D),
        selCellBg: Color(0xFF3D5A6A),
        selCellFg: Color(0xFFFFFFFF),
        selRowBg: Color(0xFF2D4A5A),
        highlightText: Color(0xFFF5F5F5),
      );
    }

    return const _ThemeColors(
      header: Color(0xFFD4D4D4),
      headerText: Color(0xFF333333),
      evenRow: Color(0xFFFFFFFF),
      oddRow: Color(0xFFF5F5F5),
      primaryText: Color(0xFF333333),
      secondaryText: Color(0xFF777777),
      border: Color(0xFFCCCCCC),
      statusBar: Color(0xFFF5F5F5),
      toolbar: Color(0xFFF2F2F2),
      toolbarText: Color(0xFF444444),
      toolbarIcon: Color(0xFF666666),
      toolbarBtnBg: Color(0xFFE0E0E0),
      selCellBg: Color(0xFFC8C8C8),
      selCellFg: Color(0xFF111111),
      selRowBg: Color(0xFFE0E0E0),
      highlightText: Color(0xFF111111),
    );
  }
}
