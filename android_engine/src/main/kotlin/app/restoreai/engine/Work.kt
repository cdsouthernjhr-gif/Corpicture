package app.restoreai.engine

/** A problem with a message for the user. The codes are the same as on Windows. */
class JobError(val code: String, message: String) : Exception(message)

/** The user stopped the job, or the phone needs a break. */
class Stopped(val why: Why) : Exception(why.name) {
    enum class Why { CANCELLED, PAUSED }
}

/** What a job tells and asks while it runs. [check] is called often and throws [Stopped]. */
interface Work {
    fun progress(done: Long, total: Long)
    fun check()
}

/** Runs one model. Kept apart from ONNX Runtime so that tests can use a simple function. */
fun interface Model {
    fun run(inputs: Map<String, Tensor>): Map<String, Tensor>
}

class Tensor(val data: FloatArray, vararg shape: Long) {
    val shape: LongArray = shape
}
