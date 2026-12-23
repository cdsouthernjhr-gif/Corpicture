package app.restoreai.engine

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** What the user painted: x, y, x, y … in pixels of the photo. */
class Stroke(val points: FloatArray, val width: Float, val erase: Boolean)

/** Fills marked places with LaMa. The method is the one of the Windows engine; every other pixel stays as it was. */
object Repair {
    const val NOTE = "Marked areas were filled in by AI (LaMa) and are not original detail."
    const val MAX_PIXELS = 24_000_000L
    private const val NET = 512
    private const val CORE = 256 // the middle of each window is used, the rest is context
    private const val MAX_RADIUS = 64 // wider holes are filled at a lower resolution

    fun mask(w: Int, h: Int, strokes: List<Stroke>): ByteArray {
        val mask = ByteArray(w * h)
        for (s in strokes) {
            val r = max(0.5f, s.width / 2)
            val value: Byte = if (s.erase) 0 else 1
            val p = s.points
            for (i in 0 until max(1, p.size / 2 - 1)) {
                val ax = p[2 * i]
                val ay = p[2 * i + 1]
                val bx = if (p.size > 2) p[2 * i + 2] else ax
                val by = if (p.size > 2) p[2 * i + 3] else ay
                val dx = bx - ax
                val dy = by - ay
                val length = dx * dx + dy * dy
                for (y in max(0, floor(min(ay, by) - r).toInt())..min(h - 1, ceil(max(ay, by) + r).toInt())) {
                    for (x in max(0, floor(min(ax, bx) - r).toInt())..min(w - 1, ceil(max(ax, bx) + r).toInt())) {
                        val t = if (length == 0f) 0f else (((x - ax) * dx + (y - ay) * dy) / length).coerceIn(0f, 1f)
                        val ex = x - ax - t * dx
                        val ey = y - ay - t * dy
                        if (ex * ex + ey * ey <= r * r) mask[y * w + x] = value
                    }
                }
            }
        }
        return mask
    }

    private class Hole(var top: Int, var left: Int, var bottom: Int, var right: Int, var radius: Float)

    /** Numbers the connected places from 1 up and measures them. */
    private fun holes(mask: ByteArray, w: Int, h: Int): Pair<ShortArray, List<Hole>> {
        val near = distance(mask, w, h)
        val label = ShortArray(w * h)
        val holes = ArrayList<Hole>()
        var stack = IntArray(1024)
        for (start in mask.indices) {
            if (mask[start].toInt() == 0 || label[start].toInt() != 0) continue
            if (holes.size >= 65000) throw JobError("INVALID_INPUT", "Too many separate places are marked.")
            val hole = Hole(h, w, 0, 0, 0f)
            holes.add(hole)
            val id = holes.size.toShort()
            var n = 0
            stack[n++] = start
            label[start] = id
            while (n > 0) {
                val at = stack[--n]
                val x = at % w
                val y = at / w
                hole.top = min(hole.top, y)
                hole.left = min(hole.left, x)
                hole.bottom = max(hole.bottom, y)
                hole.right = max(hole.right, x)
                hole.radius = max(hole.radius, near[at] / 10f)
                if (n + 8 > stack.size) stack = stack.copyOf(stack.size * 2)
                for (ny in max(0, y - 1)..min(h - 1, y + 1)) for (nx in max(0, x - 1)..min(w - 1, x + 1)) {
                    val k = ny * w + nx
                    if (mask[k].toInt() != 0 && label[k].toInt() == 0) {
                        label[k] = id
                        stack[n++] = k
                    }
                }
            }
        }
        return label to holes
    }

    /** Distance to the edge of the marked place, in tenths of a pixel. */
    private fun distance(mask: ByteArray, w: Int, h: Int): ShortArray {
        val d = ShortArray(w * h)
        fun at(x: Int, y: Int) = if (x < 0 || y < 0 || x >= w || y >= h) 0 else d[y * w + x].toInt()
        for (y in 0 until h) for (x in 0 until w) {
            val k = y * w + x
            if (mask[k].toInt() == 0) continue
            d[k] = min(min(at(x - 1, y), at(x, y - 1)) + 10, min(at(x - 1, y - 1), at(x + 1, y - 1)) + 14).coerceAtMost(30000).toShort()
        }
        for (y in h - 1 downTo 0) for (x in w - 1 downTo 0) {
            val k = y * w + x
            if (mask[k].toInt() == 0) continue
            val back = min(min(at(x + 1, y), at(x, y + 1)) + 10, min(at(x + 1, y + 1), at(x - 1, y + 1)) + 14)
            d[k] = min(d[k].toInt(), back).toShort()
        }
        return d
    }

    private class Window(val f: Float, val hole: Int, val y: Int, val x: Int, val core: Int)

    /** Changes [photo], which must be a working copy. */
    fun run(model: Model, photo: Rgb, mask: ByteArray, work: Work) {
        val w = photo.width
        val h = photo.height
        val marked = mask.count { it.toInt() != 0 }
        if (marked == 0) throw JobError("NOTHING_TO_DO", "No damage is marked. Paint over the damaged places first.")
        if (marked > 0.6 * mask.size) {
            throw JobError("INVALID_INPUT", "More than 60% of the photo is marked. The AI needs enough intact photo to work from.")
        }
        val (label, holes) = holes(mask, w, h)
        val scales = holes.map { max(1f, it.radius / MAX_RADIUS) }
        // Each large hole has its own scale, the largest first. All thin damage is done together: hole 0.
        val windows = ArrayList<Window>()
        for (i in holes.indices.filter { scales[it] > 1 }.sortedByDescending { scales[it] }) {
            windows += windows(holes[i], scales[i], i + 1, w, h) { label[it].toInt() and 0xffff == i + 1 }
        }
        val thin = BooleanArray(holes.size + 1) { it > 0 && scales[it - 1] == 1f }
        val all = Hole(h, w, 0, 0, 0f)
        for (i in holes.indices) if (thin[i + 1]) {
            all.top = min(all.top, holes[i].top)
            all.left = min(all.left, holes[i].left)
            all.bottom = max(all.bottom, holes[i].bottom)
            all.right = max(all.right, holes[i].right)
        }
        if (thin.any { it }) windows += windows(all, 1f, 0, w, h) { thin[label[it].toInt() and 0xffff] }

        work.progress(0, windows.size.toLong())
        for ((i, win) in windows.withIndex()) {
            work.check()
            fill(model, photo, mask, win) { k ->
                val id = label[k].toInt() and 0xffff
                if (win.hole == 0) thin[id] else id == win.hole
            }
            work.progress(i + 1L, windows.size.toLong())
        }
    }

    private fun windows(a: Hole, f: Float, id: Int, w: Int, h: Int, inside: (Int) -> Boolean): List<Window> {
        val core = (CORE * f).roundToInt()
        val out = ArrayList<Window>()
        for (y in a.top..a.bottom step core) for (x in a.left..a.right step core) {
            val any = (y until min(h, y + core)).any { py -> (x until min(w, x + core)).any { inside(py * w + it) } }
            if (any) out += Window(f, id, y, x, core)
        }
        return out
    }

    private fun start(size: Int, at: Int, core: Int, full: Int) = (at - (full - core) / 2).coerceIn(0, max(0, size - full))

    private fun fill(model: Model, photo: Rgb, mask: ByteArray, win: Window, inside: (Int) -> Boolean) {
        val w = photo.width
        val h = photo.height
        val full = (NET * win.f).roundToInt()
        val wy = start(h, win.y, win.core, full)
        val wx = start(w, win.x, win.core, full)
        val image = photo.shrink(wx, wy, full, full, NET)
        for (i in image.indices) image[i] /= 255f
        var hole = FloatArray(NET * NET)
        val r = full.toFloat() / NET
        for (y in 0 until NET) for (x in 0 until NET) {
            val sy = Rgb.mirror(wy + min(full - 1, (y * r).toInt()), h)
            val sx = Rgb.mirror(wx + min(full - 1, (x * r).toInt()), w)
            hole[y * NET + x] = mask[sy * w + sx].toFloat()
        }
        if (full != NET) hole = grow(hole)
        val n = NET.toLong()
        val result = model.run(mapOf("image" to Tensor(image, 1, 3, n, n), "mask" to Tensor(hole, 1, 1, n, n))).values.first().data
        if (result.size != 3 * NET * NET) throw JobError("INFERENCE_FAILED", "The AI model gave an unexpected answer.")
        val row = ByteArray(win.core * 3)
        for (y in win.y until min(h, win.y + win.core)) {
            val count = min(w, win.x + win.core) - win.x
            photo.row(y, win.x, count, row)
            for (x in 0 until count) {
                val k = y * w + win.x + x
                if (mask[k].toInt() == 0 || !inside(k)) continue
                for (c in 0 until 3) {
                    val v = if (full == NET) result[(c * NET + y - wy) * NET + win.x + x - wx]
                    else cubic(result, c * NET * NET, (y - wy + 0.5f) / r - 0.5f, (win.x + x - wx + 0.5f) / r - 0.5f)
                    row[x * 3 + c] = v.coerceIn(0f, 255f).roundToInt().toByte()
                }
                mask[k] = 0 // later windows can build on this repair
            }
            photo.putRow(y, win.x, count, row)
        }
    }

    private fun grow(m: FloatArray) = FloatArray(m.size) { i ->
        val x = i % NET
        val y = i / NET
        var v = 0f
        for (ny in max(0, y - 1)..min(NET - 1, y + 1)) for (nx in max(0, x - 1)..min(NET - 1, x + 1)) v = max(v, m[ny * NET + nx])
        v
    }

    private fun weight(t: Float): Float {
        val a = -0.75f
        val x = abs(t)
        return if (x <= 1) ((a + 2) * x - (a + 3)) * x * x + 1 else if (x < 2) ((a * x - 5 * a) * x + 8 * a) * x - 4 * a else 0f
    }

    private fun cubic(p: FloatArray, at: Int, y: Float, x: Float): Float {
        val y0 = floor(y).toInt()
        val x0 = floor(x).toInt()
        var v = 0f
        for (j in -1..2) {
            val wy = weight(y - y0 - j)
            val row = at + (y0 + j).coerceIn(0, NET - 1) * NET
            for (i in -1..2) v += wy * weight(x - x0 - i) * p[row + (x0 + i).coerceIn(0, NET - 1)]
        }
        return v
    }
}
