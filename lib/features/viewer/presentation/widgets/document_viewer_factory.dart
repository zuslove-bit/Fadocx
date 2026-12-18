import 'package:flutter/material.dart';
import 'package:fadocx/features/viewer/domain/entities/parsed_document_entity.dart';
import 'package:fadocx/features/viewer/domain/entities/sheet_entity.dart';
import 'package:fadocx/l10n/app_localizations.dart';
import 'professional_sheet_viewer.dart';
import 'modern_pdf_viewer.dart';
import 'text_document_viewer.dart';
import 'image_viewer.dart';

/// 엑셀 시트 이동을 위한 도우미.
///
/// [작동원리] 시트마다 따로 키를 두어(같은 키를 여러 시트에 쓰면 오류가 난다) 원하는 시트의
/// 표를 찾을 수 있게 하고, [goTo]가 호출되면 시트 탭을 먼저 바꾼 뒤 그 칸으로 스크롤한다.
class SheetNavigator {
  final Map<int, GlobalKey> _keys = {};
  final ValueNotifier<int> requestedSheet = ValueNotifier<int>(0);

  GlobalKey keyFor(int sheetIndex) =>
      _keys.putIfAbsent(sheetIndex, () => GlobalKey());

  /// [sheetIndex]번 시트로 바꾸고 [row],[col] 칸으로 이동한다.
  Future<void> goTo(int sheetIndex, int row, int col) async {
    if (requestedSheet.value != sheetIndex) {
      requestedSheet.value = sheetIndex;
      // 탭 전환 애니메이션 뒤에 표가 그려지므로 잠시 기다린다.
      await Future<void>.delayed(const Duration(milliseconds: 450));
    }
    final state = _keys[sheetIndex]?.currentState as dynamic;
    if (state != null) state.scrollToCell(row, col);
  }
}

/// 시트 탭 + 각 시트 표. 탭 컨트롤러를 직접 갖고 [SheetNavigator]의 요청에 따라 탭을 바꾼다.
class _SheetTabs extends StatefulWidget {
  final ParsedDocumentEntity document;
  final SheetNavigator navigator;
  final void Function(String?, String)? onSelectionChanged;
  final double zoom;
  final ValueChanged<double>? onZoomChanged;

  const _SheetTabs({
    required this.document,
    required this.navigator,
    required this.onSelectionChanged,
    required this.zoom,
    required this.onZoomChanged,
  });

  @override
  State<_SheetTabs> createState() => _SheetTabsState();
}

class _SheetTabsState extends State<_SheetTabs>
    with SingleTickerProviderStateMixin {
  late final TabController _controller;

  @override
  void initState() {
    super.initState();
    _controller =
        TabController(length: widget.document.sheetCount, vsync: this);
    widget.navigator.requestedSheet.addListener(_onRequest);
  }

  void _onRequest() {
    final i = widget.navigator.requestedSheet.value;
    if (i >= 0 && i < _controller.length && i != _controller.index) {
      _controller.animateTo(i);
    }
  }

  @override
  void dispose() {
    widget.navigator.requestedSheet.removeListener(_onRequest);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sheets = widget.document.sheets;
    return Column(
      children: [
        TabBar(
          controller: _controller,
          isScrollable: true,
          tabs: sheets.map((sheet) => Tab(text: sheet.name)).toList(),
        ),
        Expanded(
          child: TabBarView(
            controller: _controller,
            children: [
              for (var i = 0; i < sheets.length; i++)
                DocumentViewerFactory._buildSheetTable(
                  sheets[i],
                  widget.onSelectionChanged,
                  widget.navigator.keyFor(i),
                  zoom: widget.zoom,
                  onZoomChanged: widget.onZoomChanged,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Returns embedded viewer content only.
/// The owning screen provides the outer Scaffold/AppBar.
class DocumentViewerFactory {
  static Widget createViewer({
    required ParsedDocumentEntity document,
    required String filePath,
    String? fileName,
    bool invertColors = false,
    bool textMode = false,
    VoidCallback? onInvertToggle,
    VoidCallback? onTextModeToggle,
    VoidCallback? onTap,
    Function(int currentPage, int totalPages)? onPageChanged,
    void Function(String? cellRef, String value)? onSheetSelectionChanged,
    SheetNavigator? sheetNavigator,
    double sheetZoom = 1.0,
    ValueChanged<double>? onSheetZoomChanged,
  }) {
    return switch (document.format.toUpperCase()) {
      'XLSX' || 'XLS' || 'CSV' || 'ODS' => _buildSpreadsheetViewer(
          document, onSheetSelectionChanged, sheetNavigator,
          zoom: sheetZoom, onZoomChanged: onSheetZoomChanged),
      'PDF' => _buildPdfViewer(filePath, fileName, invertColors, textMode,
          onInvertToggle, onTextModeToggle, onTap, onPageChanged),
      'PNG' ||
      'JPG' ||
      'JPEG' ||
      'GIF' ||
      'WEBP' ||
      'BMP' ||
      'SVG' ||
      'ICO' ||
      'PSD' =>
        _buildImageViewer(filePath, onTap),
      'TXT' => _buildTextViewer(document, onTap: onTap),
      _ => _buildUnsupportedViewer(document.format),
    };
  }

  static Widget _buildSpreadsheetViewer(ParsedDocumentEntity document,
      void Function(String?, String)? onSelectionChanged,
      SheetNavigator? navigator,
      {double zoom = 1.0, ValueChanged<double>? onZoomChanged}) {
    final nav = navigator ?? SheetNavigator();
    if (document.sheets.isEmpty) {
      return Center(
        child: Builder(
            builder: (ctx) => Text(
                AppLocalizations.of(ctx)!.documentNoSheets(document.format))),
      );
    }

    return Directionality(
      textDirection: TextDirection.ltr,
      child: document.sheetCount == 1
          ? _buildSheetTable(
              document.sheets.first,
              onSelectionChanged,
              nav.keyFor(0),
              zoom: zoom,
              onZoomChanged: onZoomChanged,
            )
          : _SheetTabs(
              document: document,
              navigator: nav,
              onSelectionChanged: onSelectionChanged,
              zoom: zoom,
              onZoomChanged: onZoomChanged,
            ),
    );
  }

  static Widget _buildSheetTable(SheetEntity sheet,
      void Function(String?, String)? onSelectionChanged, Key? sheetViewerKey,
      {double zoom = 1.0, ValueChanged<double>? onZoomChanged}) {
    if (sheet.rows.isEmpty) {
      return Center(
        child: Builder(
            builder: (ctx) =>
                Text(AppLocalizations.of(ctx)!.sheetNoData(sheet.name))),
      );
    }

    return ProfessionalSheetViewer(
      key: sheetViewerKey,
      sheet: sheet,
      onSelectionChanged: onSelectionChanged,
      initialZoom: zoom,
      onZoomChanged: onZoomChanged,
    );
  }

  static Widget _buildPdfViewer(
    String filePath,
    String? fileName,
    bool invertColors,
    bool textMode,
    VoidCallback? onInvertToggle,
    VoidCallback? onTextModeToggle,
    VoidCallback? onTap,
    Function(int currentPage, int totalPages)? onPageChanged,
  ) {
    return ModernPdfViewer(
      filePath: filePath,
      fileName: fileName,
      invertColors: invertColors,
      textMode: textMode,
      onInvertToggle: onInvertToggle,
      onTextModeToggle: onTextModeToggle,
      onTap: onTap,
      onPageChanged: onPageChanged,
    );
  }

  static Widget _buildTextViewer(
    ParsedDocumentEntity document, {
    VoidCallback? onTap,
  }) {
    final textContent = document.searchableText;

    return GestureDetector(
      onTap: onTap,
      child: TextDocumentViewer(
        textContent: textContent,
        onTap: onTap,
      ),
    );
  }

  static Widget _buildImageViewer(String filePath, VoidCallback? onTap) {
    return ImageViewer(
      filePath: filePath,
      onTap: onTap,
    );
  }

  static Widget _buildUnsupportedViewer(String format) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.error_outline, size: 64, color: Colors.grey),
          const SizedBox(height: 16),
          Text(
            'Format not supported: $format',
            style: const TextStyle(fontSize: 16),
          ),
        ],
      ),
    );
  }
}
