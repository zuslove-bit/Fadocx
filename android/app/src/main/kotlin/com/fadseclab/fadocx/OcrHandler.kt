package com.fadseclab.fadocx

import android.graphics.Bitmap
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.korean.KoreanTextRecognizerOptions
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * 스캔 문서의 글자 인식(OCR).
 *
 * [작동원리] 앱에 내장된 ML Kit 한글 인식 모델로 기기 안에서만 처리한다(인터넷을 쓰지 않음).
 * Dart가 PDF 쪽을 그림(BGRA 픽셀)으로 만들어 보내면, 여기서 비트맵으로 바꿔 글자를 읽어 돌려준다.
 * 인식 결과는 저장하지 않고 화면에만 쓴다.
 */
object OcrHandler {
    private val recognizer by lazy {
        TextRecognition.getClient(KoreanTextRecognizerOptions.Builder().build())
    }

    /** 반드시 백그라운드 스레드에서 호출한다(결과를 기다리므로). */
    fun recognize(pixels: ByteArray, width: Int, height: Int): String {
        require(width > 0 && height > 0 && pixels.size >= width * height * 4) { "bad image" }
        // pdfrx 픽셀 순서는 B,G,R,A. 리틀엔디언 정수로 읽으면 안드로이드의 ARGB 값과 같다.
        val ints = IntArray(width * height)
        ByteBuffer.wrap(pixels).order(ByteOrder.LITTLE_ENDIAN).asIntBuffer().get(ints)
        val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        try {
            bmp.setPixels(ints, 0, width, 0, 0, width, height)
            val result = Tasks.await(recognizer.process(InputImage.fromBitmap(bmp, 0)))
            return result.text
        } finally {
            bmp.recycle()
        }
    }
}
