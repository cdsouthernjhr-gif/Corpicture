package app.restoreai.engine

/** What the device says about itself right now. */
class Condition(val batteryPercent: Int?, val charging: Boolean, val heat: Int, val freeBytes: Long)

enum class Advice { GO_ON, COOL_DOWN, PAUSE_BATTERY, PAUSE_STORAGE }

/** When work must wait or stop, so that a phone does not get too hot, empty or full. */
object Rules {
    const val LOW_BATTERY = 15
    const val SPARE_BYTES = 200L * 1024 * 1024
    private const val HOT = 3 // Android: THERMAL_STATUS_SEVERE

    fun advice(c: Condition) = when {
        c.freeBytes < SPARE_BYTES / 2 -> Advice.PAUSE_STORAGE
        !c.charging && c.batteryPercent != null && c.batteryPercent < LOW_BATTERY -> Advice.PAUSE_BATTERY
        c.heat >= HOT -> Advice.COOL_DOWN
        else -> Advice.GO_ON
    }

    /** Two cores stay free, so that the phone can still be used. */
    fun threads(cores: Int) = (cores / 2).coerceIn(1, 4)
}
