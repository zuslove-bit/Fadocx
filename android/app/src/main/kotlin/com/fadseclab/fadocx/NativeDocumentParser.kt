package com.fadseclab.fadocx

import android.app.Activity
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import org.apache.poi.ss.usermodel.Cell
import org.apache.poi.ss.usermodel.DateUtil
import org.apache.poi.ss.usermodel.FormulaError
import org.apache.poi.ss.usermodel.CellType
import org.apache.poi.ss.usermodel.FormulaEvaluator
import org.apache.poi.ss.usermodel.Sheet
import org.apache.poi.ss.usermodel.WorkbookFactory
import org.apache.poi.hssf.usermodel.HSSFWorkbook
import org.apache.poi.hssf.record.crypto.Biff8EncryptionKey
import org.apache.poi.EncryptedDocumentException
import org.apache.poi.hwpf.HWPFDocument
import org.apache.poi.hwpf.extractor.WordExtractor
import org.apache.poi.xwpf.usermodel.BodyElementType
import org.apache.poi.xwpf.usermodel.IBodyElement
import org.apache.poi.xwpf.usermodel.UnderlinePatterns
import org.apache.poi.xwpf.usermodel.XWPFDocument
import org.apache.poi.xwpf.usermodel.XWPFHyperlinkRun
import org.apache.poi.xwpf.usermodel.XWPFParagraph
import org.apache.poi.xwpf.usermodel.XWPFRun
import org.apache.poi.xwpf.usermodel.XWPFTable
import org.apache.poi.xwpf.usermodel.XWPFTableCell
import org.apache.poi.xwpf.usermodel.XWPFTableRow
import java.io.File
import java.io.FileInputStream
import java.io.PrintWriter
import java.io.StringWriter

class NativeDocumentParser(private val TAG: String) {
    companion object {
        // 암호 걸린 엑셀을 열 때 Dart에서 받은 암호. 한 번 쓰면 비운다(메모리에 오래 두지 않기 위해).
        @Volatile
        @JvmStatic
        var nextPassword: String? = null
    }


    private fun logStep(step: String) {
        Log.i(TAG, "POI step: $step")
    }

    private fun logCauseChain(prefix: String, throwable: Throwable?) {
        var current = throwable
        var depth = 0
        while (current != null && depth < 12) {
            Log.e(TAG, "$prefix cause[$depth]: ${current::class.java.name}: ${current.message}")
            current = current.cause
            depth += 1
        }
    }

    private fun probeClass(className: String) {
        try {
            val clazz = Class.forName(className)
            Log.i(TAG, "POI probe OK: $className from ${clazz.protectionDomain?.codeSource?.location}")
        } catch (t: Throwable) {
            Log.e(TAG, "POI probe FAILED: $className", t)
            logCauseChain("POI probe FAILED: $className", t)
        }
    }

    fun handleParseDocument(
        filePath: String?,
        format: String?,
        maxRows: Int?,
        maxCols: Int?,
        maxSheets: Int?,
        result: MethodChannel.Result,
        activity: Activity,
    ) {
        try {
            if (filePath == null || format == null) {
                activity.runOnUiThread { result.error("INVALID_ARGS", "Missing filePath or format", null) }
                return
            }

            Log.i(TAG, "Parsing document: $filePath (format: $format)")
            probeClass("org.apache.logging.log4j.LogManager")
            probeClass("org.apache.poi.util.IOUtils")
            probeClass("org.apache.poi.poifs.filesystem.FileMagic")
            val startTime = System.currentTimeMillis()

            val parsedData = when (format.uppercase()) {
                "XLSX" -> parseXLSX(filePath, maxRows, maxCols, maxSheets)
                "XLS" -> parseXLS(filePath, maxRows, maxCols, maxSheets)
                "CSV" -> parseCSV(filePath, maxRows, maxCols)
                "DOCX" -> parseDOCX(filePath)
                "DOC" -> parseDOC(filePath)
                "PDF" -> mapOf("format" to "PDF", "filePath" to filePath) // PDF page count handled in MainActivity for now
                "PPT", "PPTX", "ODP", "ODS" -> throw IllegalArgumentException("${format.uppercase()} is handled by LOKit renderer")
                else -> throw IllegalArgumentException("Unsupported format: $format")
            }

            val duration = System.currentTimeMillis() - startTime
            Log.i(TAG, "Parse completed in ${duration}ms")
            activity.runOnUiThread { result.success(parsedData) }
        } catch (e: EncryptedDocumentException) {
            // 암호가 없거나 틀린 경우: 화면에서 암호를 물어볼 수 있게 별도 코드로 알린다.
            Log.w(TAG, "Encrypted document: ${e.message}")
            activity.runOnUiThread { result.error("PASSWORD_REQUIRED", e.message ?: "encrypted", null) }
        } catch (e: Exception) {
            Log.e(TAG, "Parse error", e)
            logCauseChain("Parse error", e)
            val sw = StringWriter()
            e.printStackTrace(PrintWriter(sw))
            activity.runOnUiThread { result.error("PARSE_ERROR", "${e.message}\n${sw.toString()}", null) }
        }
    }

    // 한 시트에서 읽을 최대 행 수(메모리 보호). 서식만 있는 빈 행이 엑셀 끝(104만 행)까지
    // 이어진 파일에서 수십만 개의 빈 목록을 만드는 것을 막는다.
    private val maxSheetRows = 300_000
    // 병합 셀 정보 개수 상한(비정상 파일 방어)
    private val maxMergedRegions = 20_000

    // [작동원리] 칸의 글자를 만든다. POI의 DataFormatter는 안드로이드에 없는 java.awt.Color를
    // 건드려 "NoClassDefFoundError: java/awt/Color"로 파싱이 통째로 실패했다. 그래서 DataFormatter를
    // 쓰지 않고 숫자·날짜 서식을 직접 처리한다(표시 서식의 흔한 경우만: 일반, 소수·천 단위 쉼표,
    // 퍼센트, 통화 기호, 날짜·시간). 알 수 없는 서식은 '일반' 숫자로 보여 준다.
    private fun cellText(cell: Cell, evaluator: FormulaEvaluator): String {
        return try {
            var type = cell.cellType
            var num = 0.0
            var str = ""
            var bool = false
            var errCode = 0
            if (type == CellType.FORMULA) {
                try {
                    val v = evaluator.evaluate(cell)
                    when (v.cellType) {
                        CellType.NUMERIC -> { type = CellType.NUMERIC; num = v.numberValue }
                        CellType.STRING -> { type = CellType.STRING; str = v.stringValue }
                        CellType.BOOLEAN -> { type = CellType.BOOLEAN; bool = v.booleanValue }
                        CellType.ERROR -> { type = CellType.ERROR; errCode = v.errorValue.toInt() }
                        else -> type = CellType.BLANK
                    }
                } catch (e: Exception) {
                    // 수식 계산에 실패하면(지원하지 않는 함수 등) 저장된 값을 그대로 보여 준다.
                    when (cell.cachedFormulaResultType) {
                        CellType.NUMERIC -> { type = CellType.NUMERIC; num = cell.numericCellValue }
                        CellType.STRING -> { type = CellType.STRING; str = cell.stringCellValue }
                        CellType.BOOLEAN -> { type = CellType.BOOLEAN; bool = cell.booleanCellValue }
                        else -> type = CellType.BLANK
                    }
                }
            } else {
                when (type) {
                    CellType.NUMERIC -> num = cell.numericCellValue
                    CellType.STRING -> str = cell.stringCellValue
                    CellType.BOOLEAN -> bool = cell.booleanCellValue
                    CellType.ERROR -> errCode = cell.errorCellValue.toInt()
                    else -> {}
                }
            }
            when (type) {
                CellType.STRING -> str
                CellType.BOOLEAN -> if (bool) "TRUE" else "FALSE"
                CellType.ERROR -> try {
                    FormulaError.forInt(errCode.toByte()).string
                } catch (e: Exception) { "#ERR" }
                CellType.NUMERIC -> {
                    val style = cell.cellStyle
                    formatNumber(num, style?.dataFormat?.toInt() ?: 0, style?.dataFormatString ?: "General")
                }
                else -> ""
            }
        } catch (e: Exception) {
            ""
        }
    }

    private fun generalNumber(v: Double): String {
        if (v.isNaN() || v.isInfinite()) return v.toString()
        if (v == Math.rint(v) && Math.abs(v) < 1e15) return v.toLong().toString()
        return java.math.BigDecimal(v).round(java.math.MathContext(15)).stripTrailingZeros().toPlainString()
    }

    private fun formatNumber(v: Double, fmtIndex: Int, fmtRaw: String): String {
        val fmt = fmtRaw.trim()
        if (fmt.isEmpty() || fmt.equals("General", ignoreCase = true)) return generalNumber(v)
        try {
            if (DateUtil.isADateFormat(fmtIndex, fmt)) {
                val date = DateUtil.getJavaDate(v) ?: return generalNumber(v)
                val lower = fmt.lowercase()
                val hasTime = lower.contains("h") || lower.contains("s")
                val hasDate = lower.contains("y") || lower.contains("d")
                val pattern = when {
                    hasTime && hasDate -> "yyyy-MM-dd HH:mm"
                    hasTime -> "HH:mm:ss"
                    else -> "yyyy-MM-dd"
                }
                return java.text.SimpleDateFormat(pattern, java.util.Locale.KOREA).format(date)
            }
            // 양수 구역(첫 구역)만 쓴다. 음수는 DecimalFormat이 '-'를 붙여 준다.
            var section = fmt.split(";")[0]
            // [Red], [$₩-412] 같은 대괄호: 통화 기호만 남기고 나머지는 버린다.
            section = Regex("\\[\\$([^\\]-]*)[^\\]]*\\]").replace(section) { it.groupValues[1] }
            section = Regex("\\[[^\\]]*\\]").replace(section, "")
            // _x(공백 칸), *x(채움) 제거, 역슬래시 글자는 그대로 남김
            section = Regex("_.").replace(section, " ")
            section = Regex("\\*.").replace(section, "")
            section = section.replace("\\", "").replace("\"", "")
            val first = section.indexOfFirst { it == '#' || it == '0' || it == '?' }
            if (first < 0) return generalNumber(v)
            var last = first
            for (i in section.indices) {
                val c = section[i]
                if (i >= first && (c == '#' || c == '0' || c == '?' || c == ',' || c == '.' || c == '%')) last = i
            }
            val prefix = section.substring(0, first)
            val core = section.substring(first, last + 1).replace('?', '#')
            val suffix = section.substring(last + 1)
            val out = java.text.DecimalFormat(core).format(v)
            return prefix + out + suffix
        } catch (e: Exception) {
            return generalNumber(v)
        }
    }

    // [작동원리] 시트 하나를 앱이 쓰는 형태로 읽는다(XLSX/XLS 공통).
    // - 행은 0행부터 마지막 행(lastRowNum)까지 '번호 그대로' 읽는다. 예전에는
    //   physicalNumberOfRows(비어 있지 않은 행의 개수)까지만 돌고 빈 행은 건너뛰어,
    //   빈 행이 섞인 시트는 아래쪽 행이 빠지고 행 번호가 엑셀과 어긋났다.
    // - 빈 행은 빈 목록으로 남겨 엑셀의 행 번호를 유지하고, 끝쪽의 빈 행은 잘라낸다.
    // - 열 폭(colWidths: 화면 기준 px, 숨김=0, 알 수 없음=-1)과 병합 셀(merges:
    //   [첫 행, 첫 열, 끝 행, 끝 열])을 함께 돌려줘 화면이 파일과 비슷하게 보이게 한다.
    private fun readSheet(
        sheet: Sheet,
        sheetIndex: Int,
        evaluator: FormulaEvaluator,
        rowLimit: Int,
        colLimit: Int
    ): Map<String, Any> {
        val rows = ArrayList<List<String>>()
        val lastRowIndex = if (sheet.physicalNumberOfRows == 0) {
            -1
        } else {
            minOf(sheet.lastRowNum, rowLimit - 1, maxSheetRows - 1)
        }
        for (rowIndex in 0..lastRowIndex) {
            val row = sheet.getRow(rowIndex)
            if (row == null) {
                rows.add(emptyList())
                continue
            }
            val cellCount = minOf(row.lastCellNum.toInt().coerceAtLeast(0), colLimit)
            val cells = ArrayList<String>(cellCount)
            for (cellIndex in 0 until cellCount) {
                val cell = row.getCell(cellIndex)
                cells.add(if (cell == null) "" else cellText(cell, evaluator))
            }
            rows.add(cells)
        }
        while (rows.isNotEmpty() && rows[rows.size - 1].all { it.isEmpty() }) {
            rows.removeAt(rows.size - 1)
        }

        val colCount = rows.maxOfOrNull { it.size } ?: 0
        val colWidths = ArrayList<Double>(colCount)
        for (c in 0 until colCount) {
            val w = try {
                if (sheet.isColumnHidden(c)) 0.0 else sheet.getColumnWidth(c) / 256.0 * 7.0 + 5.0
            } catch (e: Exception) {
                -1.0
            }
            colWidths.add(w)
        }

        val merges = ArrayList<List<Int>>()
        try {
            val regionCount = minOf(sheet.numMergedRegions, maxMergedRegions)
            for (i in 0 until regionCount) {
                val r = sheet.getMergedRegion(i)
                if (r.firstRow < rows.size && r.firstColumn < colCount) {
                    merges.add(listOf(r.firstRow, r.firstColumn, r.lastRow, r.lastColumn))
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "merged regions skipped for sheet $sheetIndex", e)
        }

        return mapOf(
            "name" to (sheet.sheetName ?: "Sheet $sheetIndex"),
            "rows" to rows,
            "rowCount" to rows.size,
            "colCount" to colCount,
            "colWidths" to colWidths,
            "merges" to merges
        )
    }

    private fun parseXLSX(filePath: String, maxRows: Int?, maxCols: Int?, maxSheets: Int?): Map<String, Any> {
        logStep("parseXLSX:start")
        probeClass("org.apache.poi.ss.usermodel.WorkbookFactory")
        probeClass("org.apache.poi.poifs.filesystem.FileMagic")
        probeClass("org.apache.poi.util.IOUtils")
        val file = File(filePath)
        logStep("parseXLSX:before WorkbookFactory.create")
        val password = nextPassword
        nextPassword = null
        val workbook = WorkbookFactory.create(file, password)
        logStep("parseXLSX:after WorkbookFactory.create")
        val sheets = mutableListOf<Map<String, Any>>()
        val evaluator = workbook.creationHelper.createFormulaEvaluator()
        val rowLimit = maxRows ?: Int.MAX_VALUE
        val colLimit = maxCols ?: Int.MAX_VALUE
        val sheetLimit = minOf(workbook.numberOfSheets, maxSheets ?: workbook.numberOfSheets)

        try {
            for (sheetIndex in 0 until sheetLimit) {
                sheets.add(readSheet(workbook.getSheetAt(sheetIndex), sheetIndex, evaluator, rowLimit, colLimit))
            }
        } finally {
            workbook.close()
        }

        return mapOf(
            "sheets" to sheets,
            "sheetCount" to sheets.size,
            "format" to "XLSX",
            "filePath" to filePath
        )
    }

    private fun parseXLS(filePath: String, maxRows: Int?, maxCols: Int?, maxSheets: Int?): Map<String, Any> {
        logStep("parseXLS:start")
        probeClass("org.apache.poi.hssf.usermodel.HSSFWorkbook")
        probeClass("org.apache.poi.util.IOUtils")
        val file = File(filePath)
        val fileInputStream = FileInputStream(file)
        logStep("parseXLS:before HSSFWorkbook")
        val password = nextPassword
        nextPassword = null
        // 구형(.xls) 암호는 POI가 현재 스레드의 암호 값을 읽는다.
        Biff8EncryptionKey.setCurrentUserPassword(password)
        val workbook = try {
            HSSFWorkbook(fileInputStream)
        } finally {
            Biff8EncryptionKey.setCurrentUserPassword(null)
        }
        logStep("parseXLS:after HSSFWorkbook")
        val sheets = mutableListOf<Map<String, Any>>()
        val evaluator = workbook.creationHelper.createFormulaEvaluator()
        val rowLimit = maxRows ?: Int.MAX_VALUE
        val colLimit = maxCols ?: Int.MAX_VALUE
        val sheetLimit = minOf(workbook.numberOfSheets, maxSheets ?: workbook.numberOfSheets)

        try {
            for (sheetIndex in 0 until sheetLimit) {
                sheets.add(readSheet(workbook.getSheetAt(sheetIndex), sheetIndex, evaluator, rowLimit, colLimit))
            }
        } finally {
            workbook.close()
            fileInputStream.close()
        }

        return mapOf(
            "sheets" to sheets,
            "sheetCount" to sheets.size,
            "format" to "XLS",
            "filePath" to filePath
        )
    }

    private fun parseCSV(filePath: String, maxRows: Int?, maxCols: Int?): Map<String, Any> {
        val file = File(filePath)
        val content = file.readText()
        val lines = content.split("\n")
        val rows = mutableListOf<List<String>>()
        val rowLimit = maxRows ?: Int.MAX_VALUE
        val colLimit = maxCols ?: Int.MAX_VALUE

        for (line in lines) {
            if (rows.size >= rowLimit) break
            if (line.trim().isEmpty()) continue

            val cells = mutableListOf<String>()
            var currentCell = StringBuilder()
            var inQuotes = false

            for (char in line) {
                when {
                    char == '"' -> inQuotes = !inQuotes
                    char == ',' && !inQuotes -> {
                        cells.add(currentCell.toString().trim())
                        currentCell = StringBuilder()
                    }
                    else -> currentCell.append(char)
                }
            }

            if (currentCell.isNotEmpty()) {
                cells.add(currentCell.toString().trim())
            }

            if (cells.isNotEmpty()) {
                rows.add(cells.take(colLimit))
            }
        }

        return mapOf(
            "sheets" to listOf(mapOf(
                "name" to "Sheet1",
                "rows" to rows,
                "rowCount" to rows.size,
                "colCount" to (rows.firstOrNull()?.size ?: 0)
            )),
            "sheetCount" to 1,
            "format" to "CSV",
            "filePath" to filePath
        )
    }

    private fun parseDOCX(filePath: String): Map<String, Any> {
        logStep("parseDOCX:start")
        probeClass("org.apache.poi.xwpf.usermodel.XWPFDocument")
        val file = File(filePath)
        val fileInputStream = FileInputStream(file)
        logStep("parseDOCX:before XWPFDocument")
        val document = XWPFDocument(fileInputStream)
        logStep("parseDOCX:after XWPFDocument")

        try {
            val blocks = mutableListOf<Map<String, Any>>()
            val warnings = linkedSetOf<String>()

            for (element in document.bodyElements) {
                when (element.elementType) {
                    BodyElementType.PARAGRAPH -> {
                        val paragraphBlock = parseDocxParagraph(element as XWPFParagraph, warnings)
                        if (paragraphBlock != null) {
                            blocks.add(paragraphBlock)
                        }
                    }
                    BodyElementType.TABLE -> {
                        blocks.add(parseDocxTable(element as XWPFTable, warnings))
                    }
                    else -> {
                        warnings.add("Unsupported DOCX body element skipped: ${element.elementType}")
                    }
                }
            }

            val plainText = blocks.joinToString("\n") { flattenBlockText(it) }.trim()
            val wordCount = plainText.split(Regex("\\s+")).count { it.isNotBlank() }
            val lineCount = plainText.split(Regex("\\r\\n|\\r|\\n")).count { it.isNotBlank() }

            return mapOf(
                "textContent" to plainText,
                "plainTextContent" to plainText,
                "documentBlocks" to blocks,
                "parseWarnings" to warnings.toList(),
                "fidelityLevel" to if (warnings.isEmpty()) "rich" else "partial",
                "wordCount" to wordCount,
                "lineCount" to lineCount.coerceAtLeast(1),
                "format" to "DOCX",
                "filePath" to filePath
            )
        } finally {
            document.close()
            fileInputStream.close()
        }
    }

    private fun parseDOC(filePath: String): Map<String, Any> {
        logStep("parseDOC:start")
        probeClass("org.apache.poi.hwpf.HWPFDocument")
        probeClass("org.apache.poi.util.IOUtils")
        val file = File(filePath)
        val fileInputStream = FileInputStream(file)
        logStep("parseDOC:before HWPFDocument")
        val document = HWPFDocument(fileInputStream)
        logStep("parseDOC:after HWPFDocument")
        val extractor = WordExtractor(document)

        try {
            val text = extractor.text
            val paragraphs = extractor.paragraphText
                ?.mapNotNull { it?.replace("\u0007", "")?.trimEnd() }
                ?.filter { it.isNotBlank() }
                ?: emptyList()
            val documentBlocks = paragraphs.map { paragraphText ->
                mapOf(
                    "type" to "paragraph",
                    "inlines" to listOf(
                        mapOf(
                            "type" to "text",
                            "text" to paragraphText,
                            "style" to emptyMap<String, Any>()
                        )
                    )
                )
            }
            val wordCount = text.split(Regex("\\s+")).count { it.isNotBlank() }
            val lineCount = paragraphs.size.coerceAtLeast(1)
            return mapOf(
                "textContent" to text,
                "plainTextContent" to text,
                "documentBlocks" to documentBlocks,
                "parseWarnings" to listOf(
                    "Legacy DOC parsing preserves paragraph structure but not full Word styling parity yet."
                ),
                "fidelityLevel" to "partial",
                "wordCount" to wordCount,
                "lineCount" to lineCount,
                "format" to "DOC",
                "filePath" to filePath
            )
        } finally {
            extractor.close()
            document.close()
            fileInputStream.close()
        }
    }

    private fun parseDocxParagraph(
        paragraph: XWPFParagraph,
        warnings: MutableSet<String>
    ): Map<String, Any>? {
        val inlines = mutableListOf<Map<String, Any>>()

        for (run in paragraph.runs) {
            inlines.addAll(parseDocxRun(run, warnings))
        }

        if (inlines.isEmpty()) {
            val text = paragraph.text?.trimEnd().orEmpty()
            if (text.isBlank()) {
                return null
            }
            inlines.add(
                mapOf(
                    "type" to "text",
                    "text" to text,
                    "style" to emptyMap<String, Any>()
                )
            )
        }

        val paragraphBlock = mutableMapOf<String, Any>(
            "type" to "paragraph",
            "inlines" to inlines
        )

        paragraph.alignment?.let { paragraphBlock["alignment"] = it.name.lowercase() }
        if (paragraph.spacingBefore > 0) {
            paragraphBlock["spacingBefore"] = paragraph.spacingBefore.toDouble() / 20.0
        }
        if (paragraph.spacingAfter > 0) {
            paragraphBlock["spacingAfter"] = paragraph.spacingAfter.toDouble() / 20.0
        }
        if (paragraph.firstLineIndent > 0) {
            paragraphBlock["firstLineIndent"] = paragraph.firstLineIndent.toDouble() / 20.0
        }
        if (paragraph.indentationLeft > 0) {
            paragraphBlock["leftIndent"] = paragraph.indentationLeft.toDouble() / 20.0
        }
        if (paragraph.indentationRight > 0) {
            paragraphBlock["rightIndent"] = paragraph.indentationRight.toDouble() / 20.0
        }
        paragraph.numIlvl?.toInt()?.let { paragraphBlock["listLevel"] = it }
        paragraph.numID?.toString()?.let { paragraphBlock["listKind"] = "num:$it" }

        return paragraphBlock
    }

    private fun parseDocxRun(
        run: XWPFRun,
        warnings: MutableSet<String>
    ): List<Map<String, Any>> {
        val inlines = mutableListOf<Map<String, Any>>()
        val style = mutableMapOf<String, Any>()

        if (run.isBold) style["bold"] = true
        if (run.isItalic) style["italic"] = true
        if (run.isStrikeThrough) style["strike"] = true
        if (run.underline != UnderlinePatterns.NONE) style["underline"] = true
        run.fontFamily?.takeIf { it.isNotBlank() }?.let { style["fontFamily"] = it }
        if (run.fontSize > 0) style["fontSize"] = run.fontSize.toDouble()
        run.color?.takeIf { it.isNotBlank() }?.let { style["colorHex"] = it }
        run.textHightlightColor?.toString()?.takeIf { it.isNotBlank() }?.let { style["backgroundHex"] = it }

        val runText = buildString {
            var textIndex = 0
            while (true) {
                val value = run.getText(textIndex) ?: break
                append(value)
                textIndex++
            }
        }

        if (runText.isNotEmpty()) {
            val type = if (run is XWPFHyperlinkRun) "hyperlink" else "text"
            val inline = mutableMapOf<String, Any>(
                "type" to type,
                "text" to runText,
                "style" to style
            )
            if (run is XWPFHyperlinkRun) {
                val hyperlinkUrl = run
                    .getHyperlink(run.document)
                    ?.url
                    ?.takeIf { it.isNotBlank() }
                if (hyperlinkUrl != null) {
                    inline["href"] = hyperlinkUrl
                }
            }
            inlines.add(inline)
        }

        if (run.embeddedPictures.isNotEmpty()) {
            warnings.add("Embedded DOCX images are not fully rendered yet.")
            inlines.add(
                mapOf(
                    "type" to "text",
                    "text" to "[Image]",
                    "style" to style
                )
            )
        }

        if (runText.isEmpty() && run.embeddedPictures.isEmpty()) {
            val fallbackText = run.toString()
            if (fallbackText.isNotBlank()) {
                inlines.add(
                    mapOf(
                        "type" to "text",
                        "text" to fallbackText,
                        "style" to style
                    )
                )
            }
        }

        return inlines
    }

    private fun parseDocxTable(
        table: XWPFTable,
        warnings: MutableSet<String>
    ): Map<String, Any> {
        val rows = mutableListOf<Map<String, Any>>()
        for (row in table.rows) {
            rows.add(parseDocxTableRow(row, warnings))
        }
        return mapOf(
            "type" to "table",
            "rows" to rows
        )
    }

    private fun parseDocxTableRow(
        row: XWPFTableRow,
        warnings: MutableSet<String>
    ): Map<String, Any> {
        val cells = row.tableCells.map { parseDocxTableCell(it, warnings) }
        return mapOf("cells" to cells)
    }

    private fun parseDocxTableCell(
        cell: XWPFTableCell,
        warnings: MutableSet<String>
    ): Map<String, Any> {
        val blocks = mutableListOf<Map<String, Any>>()
        for (element in cell.bodyElements) {
            when (element.elementType) {
                BodyElementType.PARAGRAPH -> {
                    val paragraphBlock = parseDocxParagraph(element as XWPFParagraph, warnings)
                    if (paragraphBlock != null) {
                        blocks.add(paragraphBlock)
                    }
                }
                BodyElementType.TABLE -> {
                    warnings.add("Nested DOCX tables are rendered as nested table blocks.")
                    blocks.add(parseDocxTable(element as XWPFTable, warnings))
                }
                else -> {
                    warnings.add("Unsupported DOCX table cell element skipped: ${element.elementType}")
                }
            }
        }
        return mapOf("blocks" to blocks)
    }

    private fun flattenBlockText(block: Map<String, Any>): String {
        return when (block["type"]) {
            "paragraph" -> {
                @Suppress("UNCHECKED_CAST")
                val inlines = block["inlines"] as? List<Map<String, Any>> ?: emptyList()
                inlines.joinToString(separator = "") { inline ->
                    when (inline["type"] as? String) {
                        "tab" -> "\t"
                        "lineBreak" -> "\n"
                        else -> inline["text"] as? String ?: ""
                    }
                }
            }
            "table" -> {
                @Suppress("UNCHECKED_CAST")
                val rows = block["rows"] as? List<Map<String, Any>> ?: emptyList()
                rows.joinToString(separator = "\n") { row ->
                    @Suppress("UNCHECKED_CAST")
                    val cells = row["cells"] as? List<Map<String, Any>> ?: emptyList()
                    cells.joinToString(separator = "\t") { cell ->
                        @Suppress("UNCHECKED_CAST")
                        val blocks = cell["blocks"] as? List<Map<String, Any>> ?: emptyList()
                        blocks.joinToString(separator = "\n") { flattenBlockText(it) }
                    }
                }
            }
            else -> ""
        }
    }
}
