package io.github.wzuri07.portal

import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.view.KeyEvent
import android.view.WindowManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale

/**
 * Actividad principal con un canal "biblioteca/update" para actualizar la app
 * desde el servidor: versión instalada, carpeta temporal e instalación del APK
 * con PackageInstaller (Android pide confirmación al usuario). También da la
 * carpeta donde se guardan las novelas para leer sin conexión.
 */
class MainActivity : AudioServiceActivity() {
    private val channelName = "biblioteca/update"
    private val statusAction = "io.github.wzuri07.portal.INSTALL_STATUS"
    private var channel: MethodChannel? = null

    // Lector: pantalla encendida y teclas de volumen para pasar página.
    private var readerChannel: MethodChannel? = null
    private var volumeKeysEnabled = false

    // Lectura en voz alta con la voz del teléfono.
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsPending: (() -> Unit)? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).also {
            it.setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "appInfo" -> {
                            val info = packageManager.getPackageInfo(packageName, 0)
                            val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode
                            else @Suppress("DEPRECATION") info.versionCode.toLong()
                            result.success(mapOf("versionName" to (info.versionName ?: ""), "versionCode" to code))
                        }
                        "updateDir" -> {
                            val dir = File(cacheDir, "updates").apply { mkdirs() }
                            result.success(dir.absolutePath)
                        }
                        "offlineDir" -> {
                            // Carpeta privada de la app, excluida de la copia de seguridad de Android.
                            val dir = File(noBackupFilesDir, "offline").apply { mkdirs() }
                            result.success(dir.absolutePath)
                        }
                        "canInstall" -> result.success(
                            Build.VERSION.SDK_INT < 26 || packageManager.canRequestPackageInstalls()
                        )
                        "openInstallSettings" -> {
                            if (Build.VERSION.SDK_INT >= 26) {
                                startActivity(
                                    Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                                        .setData(Uri.parse("package:$packageName"))
                                )
                            }
                            result.success(null)
                        }
                        "openUrl" -> {
                            val url = call.argument<String>("url") ?: ""
                            if (url.startsWith("https://") || url.startsWith("http://")) {
                                startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            }
                            result.success(null)
                        }
                        "install" -> {
                            val path = call.argument<String>("path")
                            if (path == null || !File(path).isFile) {
                                result.error("NO_FILE", "No se encontró el APK descargado", null)
                            } else {
                                install(File(path))
                                result.success(null)
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("UPDATE_ERROR", e.message ?: e.toString(), null)
                }
            }
        }
        readerChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "biblioteca/reader").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "keepScreenOn" -> {
                        if (call.argument<Boolean>("on") == true) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(null)
                    }
                    "volumeKeys" -> {
                        volumeKeysEnabled = call.argument<Boolean>("enabled") == true
                        result.success(null)
                    }
                    "brightness" -> {
                        val value = call.argument<Double>("value")
                        val lp = window.attributes
                        lp.screenBrightness = value?.toFloat()?.coerceIn(0.01f, 1f)
                            ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        window.attributes = lp
                        result.success(null)
                    }
                    "ttsSpeak" -> {
                        val id = call.argument<String>("id") ?: ""
                        val text = call.argument<String>("text") ?: ""
                        val lang = call.argument<String>("lang") ?: "en"
                        val rate = (call.argument<Double>("rate") ?: 1.0).toFloat()
                        speak(id, text, lang, rate)
                        result.success(null)
                    }
                    "ttsStop" -> {
                        ttsPending = null
                        tts?.stop()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** Con el lector abierto, las teclas de volumen pasan página en vez de cambiar el volumen. */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val code = event.keyCode
        if (volumeKeysEnabled && (code == KeyEvent.KEYCODE_VOLUME_DOWN || code == KeyEvent.KEYCODE_VOLUME_UP)) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                readerChannel?.invokeMethod("volumeKey", if (code == KeyEvent.KEYCODE_VOLUME_DOWN) "down" else "up")
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun ttsEvent(id: String, type: String, message: String? = null) {
        runOnUiThread {
            readerChannel?.invokeMethod("ttsEvent", mapOf("id" to id, "type" to type, "message" to message))
        }
    }

    /** Lee un texto; la primera vez prepara la voz del teléfono y luego lo lee. */
    private fun speak(id: String, text: String, lang: String, rate: Float) {
        val say = {
            val engine = tts
            if (engine != null) {
                val available = engine.setLanguage(Locale.forLanguageTag(lang))
                if (available == TextToSpeech.LANG_MISSING_DATA || available == TextToSpeech.LANG_NOT_SUPPORTED) {
                    ttsEvent(id, "error", "El teléfono no tiene una voz instalada para este idioma")
                } else {
                    engine.setSpeechRate(rate.coerceIn(0.5f, 2.5f))
                    val queued = engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, id)
                    if (queued != TextToSpeech.SUCCESS) ttsEvent(id, "error", "No se pudo iniciar la lectura en voz alta")
                }
            }
        }
        if (ttsReady) {
            say()
            return
        }
        ttsPending = say
        if (tts != null) return // todavía se está preparando
        tts = TextToSpeech(applicationContext) { status ->
            runOnUiThread {
                if (status == TextToSpeech.SUCCESS) {
                    ttsReady = true
                    tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {}
                        override fun onDone(utteranceId: String?) = ttsEvent(utteranceId ?: "", "done")

                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) =
                            ttsEvent(utteranceId ?: "", "error", "La voz del teléfono dio un error")
                    })
                    val pending = ttsPending
                    ttsPending = null
                    pending?.invoke()
                } else {
                    tts = null
                    ttsPending = null
                    ttsEvent(id, "error", "Este teléfono no tiene un motor de voz disponible")
                }
            }
        }
    }

    override fun onDestroy() {
        tts?.shutdown()
        tts = null
        super.onDestroy()
    }

    private fun install(apk: File) {
        val installer = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(packageName)
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            apk.inputStream().use { input ->
                session.openWrite("biblioteca.apk", 0, apk.length()).use { output ->
                    input.copyTo(output)
                    session.fsync(output)
                }
            }
            val intent = Intent(this, MainActivity::class.java).setAction(statusAction)
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            if (Build.VERSION.SDK_INT >= 31) flags = flags or PendingIntent.FLAG_MUTABLE
            val pending = PendingIntent.getActivity(this, sessionId, intent, flags)
            session.commit(pending.intentSender)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action != statusAction) return
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                if (confirm != null) startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            PackageInstaller.STATUS_SUCCESS -> Unit // la app se reinicia sola con la versión nueva
            else -> channel?.invokeMethod(
                "installFailed",
                intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "La instalación falló"
            )
        }
    }
}
