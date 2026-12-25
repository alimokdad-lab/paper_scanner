
package dev.paperscanner.paper_scanner_android

import android.graphics.Bitmap
import org.opencv.android.Utils
import org.opencv.core.Core
import org.opencv.core.CvType
import org.opencv.core.Mat
import org.opencv.core.MatOfPoint
import org.opencv.core.MatOfPoint2f
import org.opencv.core.Point
import org.opencv.core.Size
import org.opencv.imgproc.Imgproc
import kotlin.math.max

/** A detected quad expressed in normalized (0..1, top-left origin) coordinates. */
data class DetectionResult(
    val corners: List<Double>,
    val confidence: Double,
) {
    fun toReply(): Map<String, Any> =
        mapOf("corners" to corners, "confidence" to confidence)
}

object DocumentDetector {

    private const val WORK_DIM = 900.0
    private const val MIN_AREA_RATIO = 0.045

    private val CANNY_LEVELS = arrayOf(
        25.0 to 75.0,
        40.0 to 120.0,
        60.0 to 180.0,
        80.0 to 220.0,
    )

    private val EPSILON_FACTORS =
        doubleArrayOf(0.015, 0.02, 0.03, 0.045)

    fun detectInBitmap(bitmap: Bitmap): DetectionResult? {
        val rgba = Mat()
        val gray = Mat()

        try {
            Utils.bitmapToMat(bitmap, rgba)
            Imgproc.cvtColor(rgba, gray, Imgproc.COLOR_RGBA2GRAY)
            return detect(gray)
        } finally {
            rgba.release()
            gray.release()
        }
    }

    fun detectInFrame(
        bytes: ByteArray,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        rotation: Int,
        format: String,
    ): DetectionResult? {
        var gray = Mat()

        try {
            if (format == "bgra8888") {
                val pixelStride =
                    if (bytesPerRow > 0) bytesPerRow / 4 else width

                val bgra = Mat(height, pixelStride, CvType.CV_8UC4)
                try {
                    bgra.put(0, 0, bytes)
                    val cropped = bgra.submat(0, height, 0, width)
                    try {
                        Imgproc.cvtColor(
                            cropped,
                            gray,
                            Imgproc.COLOR_BGRA2GRAY,
                        )
                    } finally {
                        cropped.release()
                    }
                } finally {
                    bgra.release()
                }
            } else {
                val stride =
                    if (bytesPerRow > 0) bytesPerRow else width

                val full = Mat(height, stride, CvType.CV_8UC1)
                try {
                    full.put(0, 0, bytes)
                    val cropped = full.submat(0, height, 0, width)
                    try {
                        gray = cropped.clone()
                    } finally {
                        cropped.release()
                    }
                } finally {
                    full.release()
                }
            }

            val upright = rotate(gray, rotation)
            if (upright !== gray) {
                gray.release()
                gray = upright
            }

            return detect(gray)
        } finally {
            gray.release()
        }
    }

    // --- Detection ---------------------------------------------------------

    private fun detect(gray: Mat): DetectionResult? {
        val fullW = gray.cols().toDouble()
        val fullH = gray.rows().toDouble()

        if (fullW < 2 || fullH < 2) return null

        val scale = WORK_DIM / max(fullW, fullH)
        val small = Mat()

        try {
            if (scale < 1.0) {
                Imgproc.resize(
                    gray,
                    small,
                    Size(),
                    scale,
                    scale,
                    Imgproc.INTER_AREA,
                )
            } else {
                gray.copyTo(small)
            }

            Imgproc.GaussianBlur(
                small,
                small,
                Size(5.0, 5.0),
                0.0,
            )

            // Use the real dimensions, not a fixed 600 x 600 area.
            val workArea =
                small.cols().toDouble() * small.rows().toDouble()

            val effectiveScale = if (scale < 1.0) scale else 1.0

            // Try several edge thresholds because lighting and paper
            // backgrounds can vary significantly between photos.
            for ((lower, upper) in CANNY_LEVELS) {
                val edges = Mat()
                val hierarchy = Mat()

                try {
                    Imgproc.Canny(small, edges, lower, upper)

                    // Close small gaps in document borders.
                    Imgproc.dilate(
                        edges,
                        edges,
                        Mat(),
                        Point(-1.0, -1.0),
                        1,
                    )

                    val contours = ArrayList<MatOfPoint>()

                    try {
                        Imgproc.findContours(
                            edges,
                            contours,
                            hierarchy,
                            Imgproc.RETR_LIST,
                            Imgproc.CHAIN_APPROX_SIMPLE,
                        )

                        contours.sortByDescending {
                            Imgproc.contourArea(it)
                        }

                        for (contour in contours.take(20)) {
                            val result = quadFrom(
                                contour = contour,
                                workArea = workArea,
                                effScale = effectiveScale,
                                fullW = fullW,
                                fullH = fullH,
                            )

                            if (result != null) return result
                        }
                    } finally {
                        contours.forEach { it.release() }
                    }
                } finally {
                    hierarchy.release()
                    edges.release()
                }
            }

            return null
        } finally {
            small.release()
        }
    }

    private fun quadFrom(
        contour: MatOfPoint,
        workArea: Double,
        effScale: Double,
        fullW: Double,
        fullH: Double,
    ): DetectionResult? {
        val c2f = MatOfPoint2f(*contour.toArray())

        try {
            val perimeter = Imgproc.arcLength(c2f, true)

            for (factor in EPSILON_FACTORS) {
                val approx = MatOfPoint2f()

                try {
                    Imgproc.approxPolyDP(
                        c2f,
                        approx,
                        factor * perimeter,
                        true,
                    )

                    if (approx.total() != 4L) continue

                    val points = approx.toArray()
                    val approxPoints = MatOfPoint(*points)

                    val area: Double
                    val convex: Boolean

                    try {
                        area = Imgproc.contourArea(approx)
                        convex = Imgproc.isContourConvex(approxPoints)
                    } finally {
                        approxPoints.release()
                    }

                    if (!convex ||
                        area < MIN_AREA_RATIO * workArea
                    ) {
                        continue
                    }

                    val mappedPoints = points.map {
                        Point(
                            it.x / effScale,
                            it.y / effScale,
                        )
                    }

                    val ordered = orderCorners(mappedPoints)

                    val coverage =
                        (area / workArea).coerceIn(0.0, 1.0)

                    val confidence =
                        (0.55 + 0.45 * (coverage / 0.6))
                            .coerceIn(0.0, 1.0)

                    return DetectionResult(
                        corners = listOf(
                            ordered[0].x / fullW,
                            ordered[0].y / fullH,
                            ordered[1].x / fullW,
                            ordered[1].y / fullH,
                            ordered[2].x / fullW,
                            ordered[2].y / fullH,
                            ordered[3].x / fullW,
                            ordered[3].y / fullH,
                        ),
                        confidence = confidence,
                    )
                } finally {
                    approx.release()
                }
            }

            return null
        } finally {
            c2f.release()
        }
    }

    /** Orders four points as TL, TR, BR, BL. */
    private fun orderCorners(pts: List<Point>): List<Point> {
        val tl = pts.minByOrNull { it.x + it.y }!!
        val br = pts.maxByOrNull { it.x + it.y }!!
        val tr = pts.minByOrNull { it.y - it.x }!!
        val bl = pts.maxByOrNull { it.y - it.x }!!

        return listOf(tl, tr, br, bl)
    }

    private fun rotate(src: Mat, rotation: Int): Mat {
        val code = when (((rotation % 360) + 360) % 360) {
            90 -> Core.ROTATE_90_CLOCKWISE
            180 -> Core.ROTATE_180
            270 -> Core.ROTATE_90_COUNTERCLOCKWISE
            else -> return src
        }

        val out = Mat()
        Core.rotate(src, out, code)
        return out
    }
}
