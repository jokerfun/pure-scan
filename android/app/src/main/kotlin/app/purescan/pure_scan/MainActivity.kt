package app.purescan.pure_scan

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import kotlin.math.max

class MainActivity : FlutterActivity() {
    companion object {
        private const val OCR_CHANNEL = "app.purescan.local_scan/ocr"
        private const val MAX_OCR_DIMENSION = 2200
    }

    private val ocrExecutor = Executors.newSingleThreadExecutor()
    private var chineseRecognizer: TextRecognizer? = null

    private fun getRecognizer(): TextRecognizer {
        val existing = chineseRecognizer
        if (existing != null) return existing
        val created = TextRecognition.getClient(
            ChineseTextRecognizerOptions.Builder().build()
        )
        chineseRecognizer = created
        return created
    }

    private fun decodeBoundedBitmap(bytes: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val maxSide = max(bounds.outWidth, bounds.outHeight)
        if (maxSide <= 0) return null

        var sampleSize = 1
        while (maxSide / (sampleSize * 2) >= MAX_OCR_DIMENSION) {
            sampleSize *= 2
        }
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, OCR_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> result.success(true)
                    "recognizeBytes" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null || bytes.isEmpty()) {
                            result.error("INVALID_ARGS", "Empty image bytes", null)
                            return@setMethodCallHandler
                        }
                        ocrExecutor.execute {
                            try {
                                val bitmap = decodeBoundedBitmap(bytes)
                                if (bitmap == null || bitmap.width <= 0 || bitmap.height <= 0) {
                                    runOnUiThread {
                                        result.error("DECODE_FAILED", "Could not decode image bytes", null)
                                    }
                                    return@execute
                                }
                                val imgW = bitmap.width.toDouble()
                                val imgH = bitmap.height.toDouble()
                                val inputImage = InputImage.fromBitmap(bitmap, 0)
                                getRecognizer().process(inputImage)
                                    .addOnSuccessListener { visionText ->
                                        try {
                                            val blocksList = ArrayList<Map<String, Any?>>()
                                            for (block in visionText.textBlocks) {
                                                val bRect = block.boundingBox
                                                val linesList = ArrayList<Map<String, Any?>>()
                                                for (line in block.lines) {
                                                    val lRect = line.boundingBox
                                                    val conf = line.confidence?.toDouble()
                                                        ?.takeIf { it.isFinite() } ?: 0.92
                                                    linesList.add(
                                                        mapOf(
                                                            "text" to line.text,
                                                            "left" to ((lRect?.left ?: 0) / imgW).coerceIn(0.0, 1.0),
                                                            "top" to ((lRect?.top ?: 0) / imgH).coerceIn(0.0, 1.0),
                                                            "right" to ((lRect?.right ?: 0) / imgW).coerceIn(0.0, 1.0),
                                                            "bottom" to ((lRect?.bottom ?: 0) / imgH).coerceIn(0.0, 1.0),
                                                            "confidence" to conf,
                                                        )
                                                    )
                                                }
                                                blocksList.add(
                                                    mapOf(
                                                        "text" to block.text,
                                                        "left" to ((bRect?.left ?: 0) / imgW).coerceIn(0.0, 1.0),
                                                        "top" to ((bRect?.top ?: 0) / imgH).coerceIn(0.0, 1.0),
                                                        "right" to ((bRect?.right ?: 0) / imgW).coerceIn(0.0, 1.0),
                                                        "bottom" to ((bRect?.bottom ?: 0) / imgH).coerceIn(0.0, 1.0),
                                                        "lines" to linesList,
                                                    )
                                                )
                                            }
                                            val payload = mapOf(
                                                "imageWidth" to bitmap.width,
                                                "imageHeight" to bitmap.height,
                                                "fullText" to visionText.text,
                                                "blocks" to blocksList,
                                            )
                                            if (!bitmap.isRecycled) bitmap.recycle()
                                            result.success(payload)
                                        } catch (e: Throwable) {
                                            if (!bitmap.isRecycled) bitmap.recycle()
                                            result.error("OCR_PARSE_FAILED", e.localizedMessage ?: e.toString(), null)
                                        }
                                    }
                                    .addOnFailureListener { e ->
                                        if (!bitmap.isRecycled) bitmap.recycle()
                                        result.error("OCR_FAILED", e.localizedMessage ?: "OCR failed", null)
                                    }
                            } catch (e: Throwable) {
                                runOnUiThread {
                                    result.error("OCR_EXCEPTION", e.localizedMessage ?: e.toString(), null)
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        try {
            chineseRecognizer?.close()
            chineseRecognizer = null
        } catch (_: Throwable) {
        }
        ocrExecutor.shutdown()
        super.onDestroy()
    }
}
