package com.fadseclab.fadocx

import android.content.Intent
import android.content.ActivityNotFoundException
import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.ByteArrayOutputStream
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.PrintWriter
import java.io.StringWriter

class MainActivity : FlutterActivity() {
    private fun logCauseChain(prefix: String, throwable: Throwable?) {
        var current = throwable
        var depth = 0
        while (current != null && depth < 12) {
            Log.e(TAG, "$prefix cause[$depth]: ${current::class.java.name}: ${current.message}")
            current = current.cause
            depth += 1
        }
    }

    private fun logClassProbe(className: String) {
        try {
            val clazz = Class.forName(className)
            Log.i(TAG, "Class probe OK: $className from ${clazz.protectionDomain?.codeSource?.location}")
        } catch (t: Throwable) {
            Log.e(TAG, "Class probe FAILED: $className", t)
            logCauseChain("Class probe FAILED: $className", t)
        }
    }

    override fun provideFlutterEngine(context: android.content.Context): FlutterEngine? {
        return FlutterEngineCache.getInstance().get("fadocx_engine")
    }

    private val CHANNEL = "com.fadseclab.fadocx/document_parser"
    private val FILE_CHANNEL = "com.fadseclab.fadocx/file_intent"
    private val PDF_CHANNEL = "com.fadseclab.fadocx/pdf"
    private val LOKIT_CHANNEL = "com.fadseclab.fadocx/lokit"
    private val OCR_CHANNEL = "com.fadseclab.fadocx/ocr"
    private val TAG = "Fadocx.DocumentParser"
    private var pendingFileIntent: String? = null
    private var intentFlutterEngine: FlutterEngine? = null

    private val pdfRenderers = mutableMapOf<String, PdfRenderer>()
    private val pdfDescriptors = mutableMapOf<String, ParcelFileDescriptor>()

    private val lokitWrapper by lazy { LOKitWrapper.getInstance() }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        intentFlutterEngine = flutterEngine
        setupMethodChannels(flutterEngine)
        handleFileIntent(intent)
    }

    private fun setupMethodChannels(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                Thread {
                    try {
                        when (call.method) {
                            "parseDocument" -> {
                                val filePath = call.argument<String>("filePath")
                                val format = call.argument<String>("format")
                                val maxRows = call.argument<Int>("maxRows")
                                val maxCols = call.argument<Int>("maxCols")
                                val maxSheets = call.argument<Int>("maxSheets")
                                // 암호 걸린 엑셀용(없으면 null). 파서가 한 번 쓰고 비운다.
                                NativeDocumentParser.nextPassword = call.argument<String>("password")

                                Log.i(TAG, "parseDocument invoked format=$format path=$filePath")
                                logClassProbe("com.fadseclab.fadocx.NativeDocumentParser")
                                logClassProbe("org.apache.logging.log4j.LogManager")
                                logClassProbe("org.apache.poi.util.IOUtils")
                                logClassProbe("org.apache.poi.poifs.filesystem.FileMagic")
                                logClassProbe("org.apache.poi.hssf.usermodel.HSSFWorkbook")
                                logClassProbe("org.apache.poi.hwpf.HWPFDocument")
                                logClassProbe("org.apache.poi.xwpf.usermodel.XWPFDocument")

                                val parserClass = Class.forName("com.fadseclab.fadocx.NativeDocumentParser")
                                val parserInstance = parserClass.getConstructor(String::class.java).newInstance(TAG)
                                val method = parserClass.getDeclaredMethod("handleParseDocument",
                                    String::class.java,
                                    String::class.java,
                                    Int::class.javaObjectType,
                                    Int::class.javaObjectType,
                                    Int::class.javaObjectType,
                                    MethodChannel.Result::class.java,
                                    android.app.Activity::class.java)
                                method.invoke(parserInstance, filePath, format, maxRows, maxCols, maxSheets, result, this@MainActivity)
                            }
                            "isAvailable" -> runOnUiThread { result.success(true) }
                            else -> runOnUiThread { result.notImplemented() }
                        }
                    } catch (e: Exception) {
                        Log.e(TAG, "Reflection load failed", e)
                        logCauseChain("Reflection load failed", e)
                        // InvocationTargetException은 message가 비어 있으므로 실제 원인(cause)을 보여 준다.
                        val root = e.cause ?: e
                        runOnUiThread { result.error("REFLECTION_ERROR", "${root.javaClass.simpleName}: ${root.message}", null) }
                    }
                }.start()
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "getOpenFileIntent") {
                    result.success(pendingFileIntent?.let { mapOf("filePath" to it) })
                    pendingFileIntent = null
                } else if (call.method == "closeToPrevious") {
                    // [작동원리] 문서를 열어 준 앱(카카오톡 등)을 앞으로 불러온 뒤 이 화면을 닫는다.
                    // 열어 준 앱을 알 수 없으면 안드로이드 기본 '뒤로' 동작(작업의 맨 아래면 뒤로 보내기,
                    // 아니면 닫기)으로 대신한다.
                    result.success(true)
                    var launched = false
                    val pkg = externalReferrerPkg
                    if (pkg != null && pkg != packageName && !pkg.startsWith("android") &&
                        pkg != "com.android.intentresolver") {
                        try {
                            val li = packageManager.getLaunchIntentForPackage(pkg)
                            if (li != null) {
                                li.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(li)
                                launched = true
                            }
                        } catch (e: Throwable) {
                            Log.w(TAG, "launch referrer failed: $pkg", e)
                        }
                    }
                    externalReferrerPkg = null
                    if (!launched && isTaskRoot) {
                        moveTaskToBack(true)
                    } else {
                        finish()
                    }
                } else {
                    result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PDF_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "renderPage" -> renderPdfPage(
                        call.argument("filePath"),
                        call.argument("pageNumber") ?: 0,
                        call.argument("width") ?: 800,
                        call.argument("height"),
                        result,
                    )
                    "openPdf" -> openPdf(call.argument("filePath"), result)
                    "closePdf" -> closePdf(call.argument("filePath"), result)
                    "getPageCount" -> getPdfPageCount(call.argument("filePath"), result)
                    "extractPageText" -> Thread {
                        try {
                            val extractorClass = Class.forName("com.fadseclab.fadocx.PdfTextExtractor")
                            val extractorInstance = extractorClass.getConstructor(String::class.java).newInstance(TAG)
                            val method = extractorClass.getDeclaredMethod("extractPdfPageText",
                                String::class.java, Int::class.java, MethodChannel.Result::class.java, android.app.Activity::class.java)
                            method.invoke(extractorInstance, call.argument<String>("filePath"), call.argument<Int>("pageNumber") ?: 1, result, this@MainActivity)
                        } catch (e: Exception) {
                            runOnUiThread { result.error("REFLECTION_ERROR", e.message, null) }
                        }
                    }.start()
                    "extractTextWithPositions" -> Thread {
                        try {
                            val extractorClass = Class.forName("com.fadseclab.fadocx.PdfTextExtractor")
                            val extractorInstance = extractorClass.getConstructor(String::class.java).newInstance(TAG)
                            val method = extractorClass.getDeclaredMethod("extractTextWithPositions",
                                String::class.java, Int::class.java, MethodChannel.Result::class.java, android.app.Activity::class.java)
                            method.invoke(extractorInstance, call.argument<String>("filePath"), call.argument<Int>("pageNumber") ?: 1, result, this@MainActivity)
                        } catch (e: Exception) {
                            runOnUiThread { result.error("REFLECTION_ERROR", e.message, null) }
                        }
                    }.start()
                    "getPageSize" -> getPageSize(call.argument("filePath"), call.argument("pageNumber") ?: 0, result)
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, OCR_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "recognize") {
                    val pixels = call.argument<ByteArray>("pixels")
                    val width = call.argument<Int>("width")
                    val height = call.argument<Int>("height")
                    Thread {
                        try {
                            if (pixels == null || width == null || height == null) {
                                runOnUiThread { result.error("OCR_ARGS", "missing args", null) }
                            } else {
                                val text = OcrHandler.recognize(pixels, width, height)
                                runOnUiThread { result.success(text) }
                            }
                        } catch (e: Throwable) {
                            Log.e(TAG, "OCR failed", e)
                            runOnUiThread { result.error("OCR_ERROR", "${e.javaClass.simpleName}: ${e.message}", null) }
                        }
                    }.start()
                } else {
                    result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LOKIT_CHANNEL)
            .setMethodCallHandler { call, result ->
                Thread {
                    try {
                        when (call.method) {
                            "init" -> {
                                val ok = lokitWrapper.init(this@MainActivity)
                                runOnUiThread { result.success(ok) }
                            }
                            "loadDocument" -> {
                                val path = call.argument<String>("filePath")
                                if (path == null) {
                                    runOnUiThread { result.error("INVALID_ARGS", "Missing filePath", null) }
                                    return@Thread
                                }
                                val info = lokitWrapper.loadDocument(path)
                                if (info != null) {
                                    runOnUiThread { result.success(info) }
                                } else {
                                    runOnUiThread { result.error("LOAD_FAILED", "Failed to load document", null) }
                                }
                            }
                            "renderPage" -> {
                                val part = call.argument<Int>("part") ?: 0
                                val width = call.argument<Int>("width") ?: 800
                                val height = call.argument<Int>("height") ?: 1200
                                val bytes = lokitWrapper.renderPage(part, width, height)
                                if (bytes != null) {
                                    runOnUiThread { result.success(mapOf("bytes" to bytes, "part" to part, "width" to width, "height" to height)) }
                                } else {
                                    runOnUiThread { result.error("RENDER_FAILED", "Failed to render page", null) }
                                }
                            }
                            "renderPageFit" -> {
                                val part = call.argument<Int>("part") ?: 0
                                val maxWidth = call.argument<Int>("maxWidth") ?: 1080
                                val maxHeight = call.argument<Int>("maxHeight") ?: 1920
                                val bytes = lokitWrapper.renderPageFit(part, maxWidth, maxHeight)
                                if (bytes != null) {
                                    runOnUiThread { result.success(mapOf("bytes" to bytes, "part" to part)) }
                                } else {
                                    runOnUiThread { result.error("RENDER_FAILED", "Failed to render page", null) }
                                }
                            }
                            "renderPageHighQuality" -> {
                                val part = call.argument<Int>("part") ?: 0
                                val maxWidth = call.argument<Int>("maxWidth") ?: 1080
                                val maxHeight = call.argument<Int>("maxHeight") ?: 1920
                                val scale = (call.argument<Double>("scale") ?: 2.0).toFloat()
                                val bytes = lokitWrapper.renderPageHighQuality(part, maxWidth, maxHeight, scale)
                                if (bytes != null) {
                                    runOnUiThread { result.success(mapOf("bytes" to bytes, "part" to part)) }
                                } else {
                                    runOnUiThread { result.error("RENDER_FAILED", "Failed to render page", null) }
                                }
                            }
                            "getDocumentInfo" -> {
                                val info = lokitWrapper.getDocumentInfo()
                                if (info != null) {
                                    runOnUiThread { result.success(info) }
                                } else {
                                    runOnUiThread { result.success(null) }
                                }
                            }
                            "getPageCount" -> {
                                val count = lokitWrapper.getPageCount()
                                runOnUiThread { result.success(count) }
                            }
                            "renderTextPage" -> {
                                val page = call.argument<Int>("page") ?: 0
                                val maxWidth = call.argument<Int>("maxWidth") ?: 1080
                                val maxHeight = call.argument<Int>("maxHeight") ?: 1920
                                val scale = (call.argument<Double>("scale") ?: 2.0).toFloat()
                                val bytes = lokitWrapper.renderTextPage(page, maxWidth, maxHeight, scale)
                                if (bytes != null) {
                                    runOnUiThread { result.success(mapOf("bytes" to bytes, "page" to page)) }
                                } else {
                                    runOnUiThread { result.error("RENDER_FAILED", "Failed to render text page", null) }
                                }
                            }
                            "convertToPdf" -> {
                                val out = call.argument<String>("outPath")
                                // Word/PPT는 그림 기반 PDF(한글 깨짐 방지), 그 외(엑셀 등)는 일반 PDF 내보내기
                                val ok = out != null &&
                                    (lokitWrapper.saveAsImagePdf(out) > 0 || lokitWrapper.saveAsPdf(out))
                                runOnUiThread { result.success(ok) }
                            }
                            "extractText" -> {
                                val text = lokitWrapper.extractText()
                                runOnUiThread { result.success(text ?: "") }
                            }
                            "extractPartText" -> {
                                val part = call.argument<Int>("part") ?: 0
                                val text = lokitWrapper.extractPartText(part)
                                runOnUiThread { result.success(text ?: "") }
                            }
                            "closeDocument" -> {
                                lokitWrapper.closeDocument()
                                runOnUiThread { result.success(true) }
                            }
                            "destroy" -> {
                                lokitWrapper.destroy()
                                runOnUiThread { result.success(true) }
                            }
                            else -> runOnUiThread { result.notImplemented() }
                        }
                    } catch (e: Exception) {
                        Log.e(TAG, "LOKit error", e)
                        runOnUiThread { result.error("LOKIT_ERROR", e.message, null) }
                    }
                }.start()
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.fadseclab.fadocx/app_settings")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openManageAllFilesSettings" -> {
                        openManageAllFilesSettings()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.fadseclab.fadocx/video")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "extractVideoFrame" -> Thread {
                        try {
                            val filePath = call.argument<String>("filePath")
                            // Handle both Int and Long from Flutter (small ints come as Int)
                            val timeUs = (call.argument<Any>("timeUs") as? Number)?.toLong() ?: 0L
                            
                            if (filePath == null) {
                                runOnUiThread { result.error("INVALID_PATH", "File path is required", null) }
                                return@Thread
                            }

                            val bitmap = extractFirstVideoFrame(filePath, timeUs)
                            if (bitmap != null) {
                                val stream = ByteArrayOutputStream()
                                bitmap.compress(Bitmap.CompressFormat.PNG, 90, stream)
                                val frameBytes = stream.toByteArray()
                                stream.close()
                                bitmap.recycle()
                                runOnUiThread { result.success(frameBytes) }
                            } else {
                                runOnUiThread { result.error("EXTRACTION_FAILED", "Failed to extract video frame", null) }
                            }
                        } catch (e: Exception) {
                            Log.e(TAG, "Video frame extraction failed", e)
                            runOnUiThread { result.error("EXTRACTION_ERROR", e.message, null) }
                        }
                    }.start()
                    else -> result.notImplemented()
                }
            }
    }

    private fun extractFirstVideoFrame(filePath: String, timeUs: Long = 0L): Bitmap? {
        return try {
            val retriever = android.media.MediaMetadataRetriever()
            retriever.setDataSource(filePath)
            val bitmap = retriever.getFrameAtTime(timeUs, android.media.MediaMetadataRetriever.OPTION_CLOSEST)
            retriever.release()
            bitmap
        } catch (e: Exception) {
            Log.e(TAG, "Failed to extract video frame from $filePath", e)
            null
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        pdfRenderers.values.forEach { it.close() }
        pdfDescriptors.values.forEach { it.close() }
        pdfRenderers.clear()
        pdfDescriptors.clear()
        // LOKit office stays alive for process lifetime — destroyed only in cleanupEngine
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleFileIntent(intent)
    }

    private fun openManageAllFilesSettings() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            openApplicationDetailsSettings()
            Log.i(TAG, "Opened app settings (Android < 11)")
            return
        }

        if (Environment.isExternalStorageManager()) {
            Log.i(TAG, "MANAGE_EXTERNAL_STORAGE already granted for $packageName")
            openApplicationDetailsSettings()
            return
        }

        val uri = Uri.fromParts("package", packageName, null)
        val appSpecificIntent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, uri)
        val genericAllFilesIntent = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)

        try {
            startActivity(appSpecificIntent)
            Log.i(TAG, "Opened MANAGE_APP_ALL_FILES_ACCESS_PERMISSION for $packageName")
        } catch (e: ActivityNotFoundException) {
            Log.w(TAG, "App-specific all files settings unavailable, opening generic page", e)
            try {
                startActivity(genericAllFilesIntent)
                Log.i(TAG, "Opened MANAGE_ALL_FILES_ACCESS_PERMISSION page")
            } catch (e2: Exception) {
                Log.e(TAG, "Failed to open all files access screens, using app details", e2)
                openApplicationDetailsSettings()
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to open app-specific all files settings, using fallback", e)
            try {
                startActivity(genericAllFilesIntent)
                Log.i(TAG, "Opened MANAGE_ALL_FILES_ACCESS_PERMISSION page")
            } catch (e2: Exception) {
                Log.e(TAG, "Failed to open all files access screens, using app details", e2)
                openApplicationDetailsSettings()
            }
        }
    }

    private fun openApplicationDetailsSettings() {
        try {
            val appDetailsIntent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
            }
            startActivity(appDetailsIntent)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to open app details settings", e)
        }
    }

    // [작동원리] 이 문서를 열어 준 앱(카카오톡·내 파일 등)의 패키지명. 닫을 때 그 앱으로 되돌아가는 데 쓴다.
    private var externalReferrerPkg: String? = null

    private fun rememberReferrer() {
        try {
            if (Build.VERSION.SDK_INT >= 22) {
                val r = referrer
                val pkg = if (r != null && r.scheme == "android-app") r.host else null
                if (pkg != null && pkg != packageName) {
                    externalReferrerPkg = pkg
                    Log.i(TAG, "External referrer: $pkg")
                }
            }
        } catch (e: Throwable) {
            Log.w(TAG, "referrer unavailable", e)
        }
    }

    private fun handleFileIntent(intent: Intent?) {
        if (intent == null) return
        rememberReferrer()
        Thread {
            try {
                when (intent.action) {
                    Intent.ACTION_VIEW -> {
                        val uri = intent.data
                        if (uri != null) {
                            val filePath = getFilePathFromUri(uri)
                            if (filePath != null) {
                                Log.i(TAG, "File intent detected: $filePath")
                                pendingFileIntent = filePath
                                pushFileIntentToFlutter(filePath)
                            } else {
                                Log.w(TAG, "Could not resolve URI: $uri")
                            }
                        }
                    }
                    Intent.ACTION_SEND -> {
                        val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                        if (uri != null) {
                            val filePath = getFilePathFromUri(uri)
                            if (filePath != null) {
                                Log.i(TAG, "Share intent detected: $filePath")
                                pendingFileIntent = filePath
                                pushFileIntentToFlutter(filePath)
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Error handling file intent", e)
            }
        }.start()
    }

    private fun pushFileIntentToFlutter(filePath: String) {
        runOnUiThread {
            try {
                val engine = intentFlutterEngine ?: FlutterEngineCache.getInstance().get("fadocx_engine")
                if (engine != null) {
                    MethodChannel(engine.dartExecutor.binaryMessenger, FILE_CHANNEL)
                        .invokeMethod("onFileIntent", filePath)
                    Log.i(TAG, "Pushed file intent to Flutter: $filePath")
                } else {
                    Log.d(TAG, "Flutter engine not ready, intent stored for polling")
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to push file intent to Flutter", e)
            }
        }
    }

    /// Resolve a content:// or file:// URI to a local file path.
    /// For content:// URIs, imports the file into the app's managed storage.
    /// For file:// URIs, returns the direct path.
    private fun getFilePathFromUri(uri: Uri): String? {
        return when {
            uri.scheme == "file" -> safeFilePath(uri.path)
            uri.scheme == "content" -> importContentUri(uri)
            else -> {
                Log.w(TAG, "Unsupported URI scheme: ${uri.scheme}")
                null
            }
        }
    }

    /// Maps file extension to the app's managed storage category folder name.
    /// Must match StorageService._getCategoryFromExtension() in Dart.
    private fun getCategoryFromExtension(ext: String): String {
        return when (ext.lowercase()) {
            "pdf" -> "PDFs"
            "epub", "ott" -> "Documents"
            "xlsx", "xls", "ods", "csv" -> "Spreadsheets"
            "ppt", "pptx", "odp" -> "Presentations"
            "jpg", "jpeg", "png", "gif", "webp", "ico", "psd" -> "Images"
            // Audio formats
            "aac", "mp3", "wav", "ogg", "flac", "m4a", "wma", "opus", "aiff" -> "Audio"
            // Video formats
            "mp4", "avi", "mkv", "mov", "wmv", "flv", "webm", "3gp", "m4v", "mpg", "mpeg", "fmp4" -> "Video"
            // Code folder covers: docx, doc, odt, rtf, txt, java, py, sh,
            // html, md, log, json, xml, fadrec, and any unknown
            else -> "Code"
        }
    }

    /// Import a content:// URI into the app's managed storage.
    /// This copies the file from the source (Downloads, Drive, etc.) directly
    /// into the app's scoped external storage at:
    ///   /storage/emulated/0/Android/data/{package}/files/{category}/{filename}
    ///
    /// The filePath returned matches what Flutter's StorageService expects for
    /// managed files, so cacheDocument() will see it as already-managed and skip.
    // [보안] file:// 로 들어온 경로는 이 앱의 비공개 데이터(설정·캐시 등)를 가리키면 거부한다.
    private fun safeFilePath(path: String?): String? {
        if (path == null) return null
        return try {
            val real = File(path).canonicalFile
            val privateRoots = listOfNotNull(filesDir.parentFile?.canonicalFile, cacheDir.canonicalFile)
            if (!real.isFile || privateRoots.any { real.path.startsWith(it.path + File.separator) }) {
                Log.w(TAG, "Rejected file path")
                null
            } else {
                real.path
            }
        } catch (e: Exception) {
            null
        }
    }

    // [보안] 파일 이름에서 경로 문자(../ 등)·제어문자를 없애 '앱 폴더 밖'에 쓰이지 않게 한다.
    private fun sanitizeFileName(raw: String): String {
        var n = raw.substringAfterLast('/').substringAfterLast('\\')
        n = n.filter { it.code >= 32 && it != ':' && it != '*' && it != '?' && it != '"' && it != '<' && it != '>' && it != '|' }
        n = n.trim().trimStart('.')
        if (n.length > 150) {
            val ext = n.substringAfterLast('.', "")
            n = n.take(120) + if (ext.isNotEmpty() && ext.length <= 8) ".$ext" else ""
        }
        return n
    }

    private fun importContentUri(uri: Uri): String? {
        return try {
            val inputStream = contentResolver.openInputStream(uri) ?: return null

            val rawName = getFileNameFromUri(uri)
            val safeName = if (rawName != null) sanitizeFileName(rawName) else ""
            val fileName = if (safeName.isNotEmpty()) safeName
                else "import_${System.currentTimeMillis()}.${getExtensionFromMimeType(uri)}"
            val ext = fileName.substringAfterLast('.', "").lowercase()
            val category = getCategoryFromExtension(ext)

            // Write directly to managed storage
            val baseDir = getExternalFilesDir(null)
                ?: return null
            val categoryDir = File(baseDir, category)
            categoryDir.mkdirs()
            val destFile = File(categoryDir, fileName)

            // Avoid overwriting existing files (append counter)
            val finalFile = resolveFileName(destFile)
            // [보안] 최종 위치가 분류 폴더 안인지 한 번 더 확인한다.
            if (!finalFile.canonicalPath.startsWith(categoryDir.canonicalPath + File.separator)) {
                inputStream.close()
                Log.w(TAG, "Rejected import outside category dir")
                return null
            }
            // [보안] 너무 큰 파일(저장공간 고갈 공격)은 중단한다(최대 1GB).
            val maxBytes = 1024L * 1024L * 1024L
            var total = 0L
            var tooBig = false
            FileOutputStream(finalFile).use { output ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = inputStream.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > maxBytes) { tooBig = true; break }
                    output.write(buf, 0, n)
                }
            }
            inputStream.close()
            if (tooBig) {
                finalFile.delete()
                Log.w(TAG, "Rejected oversized import")
                return null
            }

            Log.i(TAG, "Imported content URI to managed storage: ${finalFile.absolutePath}")
            finalFile.absolutePath
        } catch (e: Exception) {
            Log.e(TAG, "Failed to import content URI to managed storage", e)
            null
        }
    }

    /// If a file with the same name exists, appends a counter before the extension.
    /// e.g. "doc.pdf" → "doc (1).pdf" → "doc (2).pdf"
    private fun resolveFileName(file: File): File {
        if (!file.exists()) return file
        val name = file.nameWithoutExtension
        val ext = file.extension
        var counter = 1
        while (true) {
            val candidate = File(file.parent, "$name ($counter).$ext")
            if (!candidate.exists()) return candidate
            counter++
        }
    }

    /// Extract display name from a content:// URI using OpenableColumns
    private fun getFileNameFromUri(uri: Uri): String? {
        var name: String? = null
        try {
            val cursor = contentResolver.query(uri, null, null, null, null)
            cursor?.use {
                if (it.moveToFirst()) {
                    val nameIndex = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex >= 0) {
                        name = it.getString(nameIndex)
                    }
                }
            }
        } catch (_: Exception) { }
        if (name == null) {
            name = uri.lastPathSegment
        }
        return name
    }

    /// Guess a file extension from content:// URI mime type
    private fun getExtensionFromMimeType(uri: Uri): String {
        return try {
            val mimeType = contentResolver.getType(uri) ?: return "bin"
            when {
                mimeType.contains("pdf") -> "pdf"
                mimeType.contains("hwpx") -> "hwpx"
                mimeType.contains("hwp") || mimeType.contains("hancom") || mimeType.contains("haansoft") -> "hwp"
                mimeType.contains("spreadsheet") -> "xlsx"
                mimeType.contains("excel") -> "xls"
                mimeType.contains("csv") -> "csv"
                mimeType.contains("wordprocessing") -> "docx"
                mimeType.contains("msword") -> "doc"
                mimeType.contains("presentation") -> "pptx"
                mimeType.contains("powerpoint") -> "ppt"
                mimeType.contains("text/plain") -> "txt"
                mimeType.contains("html") -> "html"
                mimeType.contains("json") -> "json"
                mimeType.contains("xml") -> "xml"
                mimeType.contains("rtf") -> "rtf"
                mimeType.contains("image") -> "jpg"
                mimeType.contains("epub") -> "epub"
                mimeType.contains("atom") || mimeType.contains("rss") -> "atom"
                mimeType.contains("audio") || mimeType.contains("aac") -> "aac"
                mimeType.contains("mpeg") -> "mp3"
                mimeType.contains("mp4") || mimeType.contains("video") -> "mp4"
                mimeType.contains("ogg") || mimeType.contains("opus") -> "ogg"
                mimeType.contains("flac") -> "flac"
                mimeType.contains("wav") || mimeType.contains("wave") -> "wav"
                mimeType.contains("webm") -> "webm"
                mimeType.contains("matroska") -> "mkv"
                mimeType.contains("x-msvideo") || mimeType.contains("avi") -> "avi"
                mimeType.contains("quicktime") || mimeType.contains("mov") -> "mov"
                mimeType.contains("x-ms-wmv") || mimeType.contains("wmv") -> "wmv"
                mimeType.contains("x-flv") || mimeType.contains("flv") -> "flv"
                mimeType.contains("3gpp") || mimeType.contains("3gp") -> "3gp"
                else -> "bin"
            }
        } catch (_: Exception) { "bin" }
    }

    private fun openPdf(filePath: String?, result: MethodChannel.Result) {
        try {
            if (filePath == null) return result.error("INVALID_ARGS", "Missing filePath", null)
            pdfRenderers[filePath]?.close()
            pdfDescriptors[filePath]?.close()
            val file = File(filePath)
            if (!file.exists()) return result.error("FILE_NOT_FOUND", "File not found: $filePath", null)
            val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            val renderer = PdfRenderer(descriptor)
            pdfDescriptors[filePath] = descriptor
            pdfRenderers[filePath] = renderer
            result.success(mapOf("pageCount" to renderer.pageCount, "filePath" to filePath))
        } catch (e: Exception) {
            Log.e(TAG, "Error opening PDF", e)
            result.error("PDF_ERROR", e.message, null)
        }
    }

    private fun closePdf(filePath: String?, result: MethodChannel.Result) {
        try {
            if (filePath == null) return result.error("INVALID_ARGS", "Missing filePath", null)
            pdfRenderers[filePath]?.close()
            pdfDescriptors[filePath]?.close()
            pdfRenderers.remove(filePath)
            pdfDescriptors.remove(filePath)
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "Error closing PDF", e)
            result.error("PDF_ERROR", e.message, null)
        }
    }

    private fun renderPdfPage(filePath: String?, pageNumber: Int, width: Int, height: Int?, result: MethodChannel.Result) {
        try {
            if (filePath == null) return result.error("INVALID_ARGS", "Missing filePath", null)
            var renderer = pdfRenderers[filePath]
            if (renderer == null) {
                val file = File(filePath)
                if (!file.exists()) return result.error("FILE_NOT_FOUND", "File not found: $filePath", null)
                val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                renderer = PdfRenderer(descriptor)
                pdfDescriptors[filePath] = descriptor
                pdfRenderers[filePath] = renderer
            }
            if (pageNumber < 0 || pageNumber >= renderer.pageCount) return result.error("INVALID_PAGE", "Invalid page number: $pageNumber", null)
            val page = renderer.openPage(pageNumber)
            val dpiScale = 2.0f
            val renderWidth = (width * dpiScale).toInt()
            val requestedHeight = height?.let { (it * dpiScale).toInt() }
            val scale = renderWidth.toFloat() / page.width
            val scaledHeight = (page.height * scale).toInt()
            val renderHeight = requestedHeight ?: scaledHeight
            val bitmap = Bitmap.createBitmap(renderWidth, renderHeight, Bitmap.Config.ARGB_8888)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
            page.close()
            val stream = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
            val bytes = stream.toByteArray()
            bitmap.recycle()
            result.success(mapOf("bytes" to bytes, "width" to renderWidth, "height" to renderHeight, "pageNumber" to pageNumber))
        } catch (e: Exception) {
            Log.e(TAG, "Error rendering PDF page", e)
            result.error("PDF_RENDER_ERROR", e.message, null)
        }
    }

    private fun getPageSize(filePath: String?, pageNumber: Int, result: MethodChannel.Result) {
        try {
            if (filePath == null) return result.error("INVALID_ARGS", "Missing filePath", null)
            var renderer = pdfRenderers[filePath]
            if (renderer == null) {
                val file = File(filePath)
                if (!file.exists()) return result.error("FILE_NOT_FOUND", "File not found: $filePath", null)
                val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                renderer = PdfRenderer(descriptor)
                pdfDescriptors[filePath] = descriptor
                pdfRenderers[filePath] = renderer
            }
            if (pageNumber < 0 || pageNumber >= renderer.pageCount) return result.error("INVALID_PAGE", "Invalid page number: $pageNumber", null)
            val page = renderer.openPage(pageNumber)
            val width = page.width
            val height = page.height
            page.close()
            result.success(mapOf("width" to width, "height" to height))
        } catch (e: Exception) {
            Log.e(TAG, "Error getting page size", e)
            result.error("PDF_ERROR", e.message, null)
        }
    }

    private fun getPdfPageCount(filePath: String?, result: MethodChannel.Result) {
        try {
            if (filePath == null) return result.error("INVALID_ARGS", "Missing filePath", null)
            val file = File(filePath)
            if (!file.exists()) return result.error("FILE_NOT_FOUND", "File not found: $filePath", null)
            val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            val renderer = PdfRenderer(descriptor)
            val count = renderer.pageCount
            renderer.close()
            descriptor.close()
            result.success(count)
        } catch (e: Exception) {
            Log.e(TAG, "PDF page count error", e)
            result.error("PDF_ERROR", e.message, null)
        }
    }
}
