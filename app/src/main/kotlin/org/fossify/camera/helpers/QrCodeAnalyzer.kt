package org.fossify.camera.helpers

import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import org.fossify.camera.models.QrScanResult
import java.nio.ByteBuffer

/**
 * Decodes QR codes (and the other 2D formats listed in [SUPPORTED_FORMATS]) from CameraX
 * [ImageProxy] frames using ZXing.
 *
 * Runs on a single analysis thread: [MultiFormatReader] is not thread-safe, so exactly one
 * instance is used here and [ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST] drops frames while a
 * decode is in flight.
 */
class QrCodeAnalyzer(
    private val onResult: (QrScanResult) -> Unit,
) : ImageAnalysis.Analyzer {

    companion object {
        private val SUPPORTED_FORMATS = listOf(
            BarcodeFormat.QR_CODE,
            BarcodeFormat.DATA_MATRIX,
            BarcodeFormat.AZTEC,
            BarcodeFormat.PDF_417,
        )
    }

    private val reader = MultiFormatReader().apply {
        setHints(
            mapOf(
                DecodeHintType.POSSIBLE_FORMATS to SUPPORTED_FORMATS,
                DecodeHintType.TRY_HARDER to true,
            )
        )
    }

    // After the first successful decode we stop reporting results until reset(), so the same
    // code held in front of the camera does not fire the result handling over and over.
    @Volatile
    private var isLatched = false

    fun reset() {
        isLatched = false
    }

    override fun analyze(image: ImageProxy) {
        try {
            if (isLatched) {
                return
            }
            val result = decode(image) ?: return
            isLatched = true
            onResult(QrScanResult(result.text, result.barcodeFormat.name))
        } finally {
            image.close()
        }
    }

    // ReaderException is the normal outcome for frames without a code in view, not an error:
    // logging it would spam logcat once per analyzed frame.
    @Suppress("SwallowedException")
    private fun decode(image: ImageProxy): com.google.zxing.Result? {
        val plane = image.planes.firstOrNull() ?: return null
        val luminance = extractLuminance(
            buffer = plane.buffer,
            width = image.width,
            height = image.height,
            rowStride = plane.rowStride,
            pixelStride = plane.pixelStride,
        )
        val rotated = rotateLuminanceClockwise(
            data = luminance,
            width = image.width,
            height = image.height,
            clockwiseDegrees = image.imageInfo.rotationDegrees,
        )
        val source = PlanarYUVLuminanceSource(
            rotated.data,
            rotated.width,
            rotated.height,
            0,
            0,
            rotated.width,
            rotated.height,
            false,
        )
        return try {
            reader.decode(BinaryBitmap(HybridBinarizer(source)))
        } catch (e: ReaderException) {
            null
        }
    }
}

internal class RotatedLuminance(
    val data: ByteArray,
    val width: Int,
    val height: Int,
)

private const val FULL_ROTATION_DEGREES = 360
private const val QUARTER_ROTATION_DEGREES = 90
private const val HALF_ROTATION_DEGREES = 180
private const val THREE_QUARTER_ROTATION_DEGREES = 270

/**
 * Copies the Y (luminance) plane of a YUV_420_888 frame into a tightly packed
 * [width] x [height] array, honouring the plane's row/pixel strides (rows may be padded
 * beyond [width], which raw ZXing sources cannot represent).
 */
internal fun extractLuminance(
    buffer: ByteBuffer,
    width: Int,
    height: Int,
    rowStride: Int,
    pixelStride: Int,
): ByteArray {
    val source = buffer.duplicate()
    val luminance = ByteArray(width * height)
    if (pixelStride == 1 && rowStride == width) {
        source.get(luminance)
        return luminance
    }
    for (y in 0 until height) {
        val rowStart = y * rowStride
        if (pixelStride == 1) {
            source.position(rowStart)
            source.get(luminance, y * width, width)
        } else {
            for (x in 0 until width) {
                luminance[y * width + x] = source.get(rowStart + x * pixelStride)
            }
        }
    }
    return luminance
}

/**
 * Rotates a tightly packed luminance matrix clockwise by [clockwiseDegrees] (a multiple of
 * 90, as reported by CameraX `ImageInfo.rotationDegrees`, which is the clockwise rotation
 * needed to display the frame upright).
 *
 * [PlanarYUVLuminanceSource] does not support rotation itself, so the matrix is rotated here
 * to keep decoding correct in every device orientation. QR codes are rotation-invariant, but
 * this also keeps the result point/coordinate space upright.
 */
internal fun rotateLuminanceClockwise(
    data: ByteArray,
    width: Int,
    height: Int,
    clockwiseDegrees: Int,
): RotatedLuminance {
    val normalized = ((clockwiseDegrees % FULL_ROTATION_DEGREES) + FULL_ROTATION_DEGREES) %
            FULL_ROTATION_DEGREES
    return when (normalized) {
        QUARTER_ROTATION_DEGREES -> rotate90Clockwise(data, width, height)
        HALF_ROTATION_DEGREES -> rotate180(data, width, height)
        THREE_QUARTER_ROTATION_DEGREES -> rotate270Clockwise(data, width, height)
        else -> RotatedLuminance(data, width, height)
    }
}

private fun rotate90Clockwise(data: ByteArray, width: Int, height: Int): RotatedLuminance {
    val rotated = ByteArray(data.size)
    for (y in 0 until height) {
        for (x in 0 until width) {
            val destX = height - 1 - y
            val destY = x
            rotated[destY * height + destX] = data[y * width + x]
        }
    }
    return RotatedLuminance(rotated, height, width)
}

private fun rotate180(data: ByteArray, width: Int, height: Int): RotatedLuminance {
    val rotated = ByteArray(data.size)
    for (y in 0 until height) {
        for (x in 0 until width) {
            val destX = width - 1 - x
            val destY = height - 1 - y
            rotated[destY * width + destX] = data[y * width + x]
        }
    }
    return RotatedLuminance(rotated, width, height)
}

private fun rotate270Clockwise(data: ByteArray, width: Int, height: Int): RotatedLuminance {
    val rotated = ByteArray(data.size)
    for (y in 0 until height) {
        for (x in 0 until width) {
            val destX = y
            val destY = width - 1 - x
            rotated[destY * height + destX] = data[y * width + x]
        }
    }
    return RotatedLuminance(rotated, height, width)
}
