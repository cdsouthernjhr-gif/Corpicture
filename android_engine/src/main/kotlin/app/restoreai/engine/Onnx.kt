package app.restoreai.engine

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtException
import ai.onnxruntime.OrtSession
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/** A model in ONNX Runtime on the processor. */
class OnnxModel private constructor(private val session: OrtSession, private val options: OrtSession.SessionOptions) :
    Model, AutoCloseable {

    override fun run(inputs: Map<String, Tensor>): Map<String, Tensor> {
        val env = OrtEnvironment.getEnvironment()
        val given = LinkedHashMap<String, OnnxTensor>()
        try {
            for ((name, t) in inputs) {
                val buffer = ByteBuffer.allocateDirect(t.data.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
                buffer.put(t.data).rewind()
                given[name] = OnnxTensor.createTensor(env, buffer, t.shape)
            }
            session.run(given).use { result ->
                return result.associate { (name, value) ->
                    val out = value as OnnxTensor
                    val buffer: FloatBuffer = out.floatBuffer
                    name to Tensor(FloatArray(buffer.remaining()).also(buffer::get), *out.info.shape)
                }
            }
        } catch (e: OrtException) {
            throw JobError("INFERENCE_FAILED", "The AI model stopped with an error: ${e.message?.take(300)}")
        } finally {
            given.values.forEach(OnnxTensor::close)
        }
    }

    override fun close() {
        session.close()
        options.close()
    }

    companion object {
        /** [lean]: gives memory back after every run, which phones need for the large models. */
        fun open(path: String, threads: Int, lean: Boolean) = open(threads, lean) { env, o -> env.createSession(path, o) }

        fun open(bytes: ByteArray, threads: Int, lean: Boolean) = open(threads, lean) { env, o -> env.createSession(bytes, o) }

        private fun open(
            threads: Int,
            lean: Boolean,
            create: (OrtEnvironment, OrtSession.SessionOptions) -> OrtSession,
        ): OnnxModel {
            val options = OrtSession.SessionOptions()
            try {
                options.setIntraOpNumThreads(threads)
                if (lean) {
                    options.setCPUArenaAllocator(false)
                    options.setMemoryPatternOptimization(false)
                    options.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.EXTENDED_OPT)
                }
                return OnnxModel(create(OrtEnvironment.getEnvironment(), options), options)
            } catch (e: OrtException) {
                options.close()
                throw JobError("MODEL_LOAD_FAILED", "The AI model could not be opened: ${e.message?.take(300)}")
            }
        }
    }
}
