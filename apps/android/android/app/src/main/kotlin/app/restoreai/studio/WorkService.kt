package app.restoreai.studio

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/** Does the queued work, also while the app is not on the screen. Android shows a notification meanwhile. */
class WorkService : Service() {
    private val workers = arrayOfNulls<Thread>(2) // for work on the phone, and for work on a PC
    private var latest = 0
    private var shown = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Jobs.open(this)
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(CHANNEL, "Work in progress", NotificationManager.IMPORTANCE_LOW))
        val type = if (Build.VERSION.SDK_INT >= 35) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING
        } else {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        }
        synchronized(this) {
            latest = startId
            startForeground(NOTE, notification(null), type)
            for (i in workers.indices) if (workers[i] == null) {
                workers[i] = Thread({ work(i) }, "restoreai-work-$i").apply { priority = Thread.MIN_PRIORITY; start() }
            }
        }
        return START_NOT_STICKY // an interrupted job is continued by the user, never on its own
    }

    private fun work(lane: Int) {
        val lock = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "restoreai:work")
        try {
            while (true) {
                val job = Jobs.next(lane == 1)
                if (job == null) {
                    synchronized(this) {
                        if (Jobs.waiting(lane == 1)) return@synchronized
                        workers[lane] = null
                        if (workers.any { it != null }) return // the other one still works
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf(latest) // a newer request keeps the service
                        return
                    }
                    continue
                }
                lock.acquire(6 * 3600 * 1000L)
                try {
                    Runner(this, job, ::show).run()
                } finally {
                    if (lock.isHeld) lock.release()
                }
            }
        } finally {
            if (lock.isHeld) lock.release()
        }
    }

    /** Android 15 and later limit this kind of work to six hours a day. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        Jobs.pauseAll("Android stopped the work after its daily time limit. Continue it later.")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun show(job: Job) {
        val now = System.nanoTime() / 1_000_000
        if (now - shown < 1000 || job.onPc && workers[0] != null) return
        shown = now
        getSystemService(NotificationManager::class.java).notify(NOTE, notification(job))
    }

    private fun notification(job: Job?): Notification {
        val open = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        // No file names here: notifications can be read on a locked screen.
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_work)
            .setContentTitle(
                when {
                    job?.type == "model_download" -> "Downloading an AI model"
                    job?.onPc == true -> if (Pcs.isCloud(this, job.spec.getString("pc"))) "Restoring in the cloud" else "Restoring on the PC"
                    else -> "Restoring"
                },
            )
            .setContentText(job?.note ?: job?.let { "${(it.progress * 100).toInt()}%" })
            .setProgress(100, ((job?.progress ?: 0.0) * 100).toInt(), job == null)
            .setContentIntent(PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .build()
    }

    companion object {
        private const val CHANNEL = "work"
        private const val NOTE = 1

        fun start(context: Context) {
            context.startForegroundService(Intent(context, WorkService::class.java))
        }
    }
}
