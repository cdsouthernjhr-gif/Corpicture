package app.restoreai.studio

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import app.restoreai.engine.JobError
import app.restoreai.engine.RATE
import app.restoreai.engine.Resampler
import app.restoreai.engine.SoundSink
import app.restoreai.engine.Work
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

class SoundFacts(val seconds: Double, val channels: Int)

/** Reading and writing sound and video with the codecs of Android, piece by piece. */
object Media {
    private const val WAIT = 10_000L

    private fun <T> open(file: File, kind: String, use: (MediaExtractor, MediaFormat) -> T): T {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.path)
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("$kind/") == true) {
                    extractor.selectTrack(i)
                    return use(extractor, f)
                }
            }
            throw JobError("UNSUPPORTED_FILE", if (kind == "audio") "This file has no sound that Android can read." else "This file has no video that Android can read.")
        } catch (_: IOException) {
            throw JobError("FILE_DAMAGED", "This file cannot be opened. It may be damaged, or Android does not know its format.")
        } finally {
            extractor.release()
        }
    }

    fun soundOf(file: File): SoundFacts = open(file, "audio") { _, f ->
        val seconds = if (f.containsKey(MediaFormat.KEY_DURATION)) f.getLong(MediaFormat.KEY_DURATION) / 1e6 else 0.0
        SoundFacts(if (seconds > 0) seconds else lengthOf(file), minOf(2, f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)))
    }

    private fun lengthOf(file: File): Double {
        val meta = MediaMetadataRetriever()
        try {
            meta.setDataSource(file.path)
            return (meta.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0) / 1000.0
        } finally {
            meta.release()
        }
    }

    /** Writes 16-bit samples at 48 kHz, mono or stereo, and returns how many there are per channel. */
    fun decode(file: File, to: File, start: Double, seconds: Double?, work: Work): Long = open(file, "audio") { extractor, format ->
        val out = minOf(2, format.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
        val length = format.let { if (it.containsKey(MediaFormat.KEY_DURATION)) it.getLong(MediaFormat.KEY_DURATION) else 0L }
        val first = (start * 1e6).toLong()
        if (first > 0) extractor.seekTo(first, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
        val codec = try {
            MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
        } catch (_: Exception) {
            throw JobError("UNSUPPORTED_FILE", "Android has no decoder for this sound format.")
        }
        val limit = seconds?.let { (it * RATE).toLong() } ?: Long.MAX_VALUE
        var written = 0L
        try {
            codec.configure(format, null, null, 0)
            codec.start()
            to.outputStream().buffered(1 shl 16).use { stream ->
                val info = MediaCodec.BufferInfo()
                var fed = false
                var done = false
                var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                var floats = false
                var resampler: Resampler? = null

                fun put(x: FloatArray) {
                    val n = minOf(x.size.toLong(), (limit - written) * out).toInt()
                    val b = ByteBuffer.allocate(n * 2).order(ByteOrder.LITTLE_ENDIAN)
                    for (i in 0 until n) b.putShort((x[i] * 32767).roundToInt().coerceIn(-32768, 32767).toShort())
                    stream.write(b.array())
                    written += n / out
                }

                while (!done && written < limit) {
                    work.check()
                    if (!fed) {
                        val i = codec.dequeueInputBuffer(WAIT)
                        if (i >= 0) {
                            val n = extractor.readSampleData(codec.getInputBuffer(i)!!, 0)
                            if (n < 0) {
                                codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                fed = true
                            } else {
                                codec.queueInputBuffer(i, 0, n, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }
                    val i = codec.dequeueOutputBuffer(info, WAIT)
                    if (i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val f = codec.outputFormat
                        rate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        floats = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                        resampler = null
                    } else if (i >= 0) {
                        if (info.size > 0) {
                            val b = codec.getOutputBuffer(i)!!.order(ByteOrder.nativeOrder())
                            b.position(info.offset).limit(info.offset + info.size)
                            val all = if (floats) {
                                FloatArray(info.size / 4).also(b.asFloatBuffer()::get)
                            } else {
                                val s = b.asShortBuffer()
                                FloatArray(info.size / 2) { s.get(it) / 32768f }
                            }
                            var n = all.size / channels
                            // After a jump the decoder starts a little too early.
                            val early = if (first > 0) ((first - info.presentationTimeUs) * rate / 1_000_000).coerceIn(0, n.toLong()).toInt() else 0
                            n -= early
                            val x = FloatArray(n * out)
                            for (k in 0 until n) {
                                val a = (k + early) * channels
                                val middle = if (channels > 2) all[a + 2] * 0.7f else 0f
                                for (c in 0 until out) x[k * out + c] = all[a + c] + middle
                            }
                            val r = resampler ?: Resampler(rate, out).also { resampler = it }
                            put(r.run(x, n))
                            if (length > 0) work.progress(minOf(info.presentationTimeUs - first, length).coerceAtLeast(0), length)
                        }
                        codec.releaseOutputBuffer(i, false)
                        done = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    }
                }
                if (written < limit) resampler?.let { put(it.run(FloatArray(0), 0, last = true)) }
            }
        } catch (_: MediaCodec.CodecException) {
            throw JobError("FILE_DAMAGED", "Android could not read this sound to the end. The file may be damaged.")
        } finally {
            codec.release()
        }
        if (written == 0L) throw JobError("FILE_DAMAGED", "No sound could be read from this file.")
        written
    }

    /** Hands on the untouched samples of a file that [decode] made. */
    fun read(pcm: File, channels: Int, to: SoundSink) {
        pcm.inputStream().buffered(1 shl 16).use { input ->
            val bytes = ByteArray(1 shl 14)
            while (true) {
                val n = input.read(bytes)
                if (n <= 0) break
                val s = ByteBuffer.wrap(bytes, 0, n).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                to.write(FloatArray(n / 2) { s.get(it) / 32768f }, n / 2 / channels)
            }
        }
    }

    /** Puts new sound to a video. The pictures are copied as they are, without any loss. */
    fun replaceSound(video: File, sound: File, to: File, work: Work) = open(video, "video") { pictures, pictureFormat ->
        open(sound, "audio") { heard, soundFormat ->
            val muxer = MediaMuxer(to.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            try {
                if (pictureFormat.containsKey(MediaFormat.KEY_ROTATION)) muxer.setOrientationHint(pictureFormat.getInteger(MediaFormat.KEY_ROTATION))
                val tracks = try {
                    listOf(pictures to muxer.addTrack(pictureFormat), heard to muxer.addTrack(soundFormat))
                } catch (_: Exception) {
                    throw JobError("UNSUPPORTED_FILE", "Android cannot save this kind of video. Use the Windows app for it.")
                }
                muxer.start()
                val size = maxOf(1 shl 20, listOf(pictureFormat, soundFormat).maxOf {
                    if (it.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) it.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE) else 0
                })
                val buffer = ByteBuffer.allocateDirect(size)
                val info = MediaCodec.BufferInfo()
                val length = if (pictureFormat.containsKey(MediaFormat.KEY_DURATION)) pictureFormat.getLong(MediaFormat.KEY_DURATION) else 1L
                while (true) {
                    // Both tracks side by side, so that players do not have to jump.
                    val (from, track) = tracks.filter { it.first.sampleTime >= 0 }.minByOrNull { it.first.sampleTime } ?: break
                    val n = from.readSampleData(buffer, 0)
                    if (n < 0) break
                    val key = from.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0
                    info.set(0, n, from.sampleTime, if (key) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                    muxer.writeSampleData(track, buffer, info)
                    work.check()
                    work.progress(minOf(from.sampleTime, length), length)
                    from.advance()
                }
                muxer.stop()
            } catch (_: IllegalStateException) {
                throw JobError("OUTPUT_INVALID", "Android could not write this video. Use the Windows app for it.")
            } finally {
                muxer.release()
            }
        }
    }
}

/** An M4A file. [finish] must be called when everything was written. */
class AacFile(file: File, private val channels: Int, bitrate: Int) : SoundSink, AutoCloseable {
    private val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
    private val muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    private val info = MediaCodec.BufferInfo()
    private var track = -1
    private var samples = 0L

    init {
        val f = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, RATE, channels)
        f.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
        f.setInteger(MediaFormat.KEY_BIT_RATE, bitrate / 2 * channels)
        codec.configure(f, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
    }

    override fun write(samples: FloatArray, count: Int) {
        var at = 0
        while (at < count) {
            val i = codec.dequeueInputBuffer(10_000)
            if (i >= 0) {
                val b = codec.getInputBuffer(i)!!.order(ByteOrder.nativeOrder())
                val n = minOf(count - at, b.capacity() / (2 * channels))
                for (k in at * channels until (at + n) * channels) {
                    b.putShort((samples[k] * 32767).roundToInt().coerceIn(-32768, 32767).toShort())
                }
                codec.queueInputBuffer(i, 0, n * channels * 2, this.samples * 1_000_000 / RATE, 0)
                this.samples += n
                at += n
            }
            drain(false)
        }
    }

    private fun drain(end: Boolean) {
        while (true) {
            val i = codec.dequeueOutputBuffer(info, if (end) 10_000 else 0)
            if (i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                track = muxer.addTrack(codec.outputFormat)
                muxer.start()
            } else if (i >= 0) {
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 && info.size > 0) {
                    muxer.writeSampleData(track, codec.getOutputBuffer(i)!!, info)
                }
                codec.releaseOutputBuffer(i, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
            } else if (!end) {
                return
            }
        }
    }

    fun finish() {
        while (true) {
            val i = codec.dequeueInputBuffer(10_000)
            if (i >= 0) {
                codec.queueInputBuffer(i, 0, 0, samples * 1_000_000 / RATE, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                break
            }
            drain(false)
        }
        drain(true)
        muxer.stop()
    }

    override fun close() {
        codec.release()
        muxer.release()
    }
}
