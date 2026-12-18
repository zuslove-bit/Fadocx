import 'package:fadocx/features/viewer/data/services/ocr_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

/// "글자 인식" 버튼을 눌렀을 때의 흐름: 범위 선택 → 진행률 → 결과(복사·검색용 글자 보기).
///
/// 결과는 메모리에서만 쓰고 파일로 저장하지 않는다.
Future<void> runOcrFlow(
  BuildContext context, {
  required String filePath,
  required int currentPage,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  PdfDocument? doc;
  try {
    doc = await PdfDocument.openFile(filePath);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('PDF를 열 수 없어 글자 인식을 못 합니다: $e')));
    return;
  }
  final total = doc.pages.length;
  if (!context.mounted) {
    doc.dispose();
    return;
  }

  final scope = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('글자 인식(OCR)'),
      content: Text('스캔한 쪽의 글자를 읽어 복사할 수 있게 합니다.\n'
          '기기 안에서만 처리하며 인터넷을 쓰지 않습니다.\n전체 $total쪽'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('취소')),
        TextButton(
            onPressed: () => Navigator.pop(ctx, 'current'),
            child: Text('현재 $currentPage쪽')),
        TextButton(
            onPressed: () => Navigator.pop(ctx, 'all'),
            child: const Text('전체 쪽')),
      ],
    ),
  );
  if (scope == null || !context.mounted) {
    doc.dispose();
    return;
  }

  final pages = scope == 'all'
      ? List<int>.generate(total, (i) => i + 1)
      : <int>[currentPage.clamp(1, total)];
  final progress = ValueNotifier<int>(0);
  var cancelled = false;

  // 진행률 창(닫기 = 취소)
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: const Text('글자를 읽는 중...'),
      content: ValueListenableBuilder<int>(
        valueListenable: progress,
        builder: (_, done, __) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(value: pages.isEmpty ? 0 : done / pages.length),
            const SizedBox(height: 12),
            Text('$done / ${pages.length}쪽'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            cancelled = true;
            Navigator.pop(ctx);
          },
          child: const Text('취소'),
        ),
      ],
    ),
  );

  final out = StringBuffer();
  String? error;
  for (final p in pages) {
    if (cancelled) break;
    try {
      final text = (await OcrService.recognizePage(doc, p)).trim();
      out.writeln('── $p쪽 ──');
      out.writeln(text.isEmpty ? '(글자를 찾지 못했습니다)' : text);
      out.writeln();
    } catch (e) {
      error = e.toString();
      break;
    }
    progress.value++;
  }
  doc.dispose();
  progress.dispose();

  if (!context.mounted) return;
  if (!cancelled) Navigator.of(context, rootNavigator: true).pop(); // 진행률 창 닫기
  if (cancelled) return;
  if (error != null) {
    messenger.showSnackBar(SnackBar(
        duration: const Duration(seconds: 10),
        content: Text('글자 인식에 실패했습니다: $error')));
    return;
  }

  final result = out.toString().trim();
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SizedBox(
      height: MediaQuery.of(ctx).size.height * 0.75,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                const Expanded(
                    child: Text('인식된 글자',
                        style: TextStyle(fontWeight: FontWeight.bold))),
                TextButton.icon(
                  icon: const Icon(Icons.copy_all),
                  label: const Text('전체 복사'),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: result));
                    messenger.showSnackBar(
                        const SnackBar(content: Text('복사했습니다.')));
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SelectableText(result, style: const TextStyle(height: 1.6)),
            ),
          ),
        ],
      ),
    ),
  );
}
