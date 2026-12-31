package com.example.yuri300

import android.Manifest
import android.content.ContentValues
import android.app.ActivityManager
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Debug
import android.util.Log
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private companion object {
        const val EXPORT_CHANNEL = "com.adws.yuri300/reader_image_export"
        const val DEVICE_MEMORY_CHANNEL = "com.adws.yuri300/device_memory"
        const val STORAGE_PERMISSION_REQUEST = 7301
    }

    private var pendingPermissionExport: PendingExport? = null

override fun onCreate(savedInstanceState: Bundle?) {
        installNativeCrashLogger()
        startMemorySampler()
        startAnrWatchdog()
        super.onCreate(savedInstanceState)
    }

    private fun crashDir(): File =
        File(getExternalFilesDir(null) ?: filesDir, "crash").apply { mkdirs() }

    private fun memSnapshot(): String {
        return try {
            val runtime = Runtime.getRuntime()
            val info = Debug.MemoryInfo()
            Debug.getMemoryInfo(info)
            "heap=${(runtime.totalMemory() - runtime.freeMemory()) / 1048576}M " +
                "javaMax=${runtime.maxMemory() / 1048576}M pss=${info.totalPss / 1024}M " +
                "nativePss=${info.nativePss / 1024}M graphicsPss=${info.totalPss / 1024}M"
        } catch (_: Throwable) {
            "mem=?"
        }
    }

    private fun tailOf(file: File, maxChars: Int): String {
        return try {
            if (!file.exists()) "(none)" else {
                val text = file.readText()
                if (text.length <= maxChars) text else text.substring(text.length - maxChars)
            }
        } catch (_: Throwable) {
            "(unreadable)"
        }
    }

    /// Java / OOM 级未捕获异常落盘到 crash/last_crash.log（与 Dart 层同一文件），
    /// 附带内存、线程名、以及 session.log 最后一段运行轨迹。
    private fun installNativeCrashLogger() {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val dir = crashDir()
                File(dir, "last_crash.log").appendText(
                    "=== [${java.util.Date()}][java:${thread.name}] ===\n" +
                        "mem: ${memSnapshot()}\n" +
                        "--- java stack ---\n" +
                        Log.getStackTraceString(error) + "\n" +
                        "--- session.log tail ---\n" +
                        tailOf(File(dir, "session.log"), 3000) + "\n\n",
                )
            } catch (_: Throwable) {
            }
            previous?.uncaughtException(thread, error) ?: Runtime.getRuntime().halt(1)
        }
    }

    /// 每 10 秒采样一次 Java 堆 / PSS，供 Dart 层抓不到的 native 崩溃与
    /// 系统 LMK 杀进程事后对照（写到 crash/mem.log，最多留 32KB）。
    private fun startMemorySampler() {
        val thread = Thread {
            while (true) {
                try {
                    Thread.sleep(10_000)
                    val file = File(crashDir(), "mem.log")
                    file.appendText("${java.util.Date()} ${memSnapshot()}\n")
                    if (file.length() > 32 * 1024) {
                        val bytes = file.readBytes()
                        file.writeBytes(bytes.copyOfRange(bytes.size - 16 * 1024, bytes.size))
                    }
                } catch (_: Throwable) {
                }
            }
        }
        thread.isDaemon = true
        thread.start()
    }

    /// 主线程卡死看门狗：主 looper 每 1s 打一次心跳，后台每 2s 检查；
    /// 超过 6s 没有心跳即认为主线程被长任务卡住，把主线程堆栈、内存和最近
    /// session.log 轨迹写入 crash/anr.log（通常这就是「卡住然后闪退」的前兆）。
    private fun startAnrWatchdog() {
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        val lastBeat = java.util.concurrent.atomic.AtomicLong(0L)
        val reported = java.util.concurrent.atomic.AtomicBoolean(false)
        val beat = object : Runnable {
            override fun run() {
                lastBeat.set(android.os.SystemClock.elapsedRealtime())
                reported.set(false)
                handler.postDelayed(this, 1000)
            }
        }
        handler.post(beat)
        val thread = Thread {
            while (true) {
                try {
                    Thread.sleep(2000)
                    val last = lastBeat.get()
                    if (last == 0L) continue
                    val stalled = android.os.SystemClock.elapsedRealtime() - last
                    if (stalled > 6000 && reported.compareAndSet(false, true)) {
                        val dir = crashDir()
                        val mainStack = android.os.Looper.getMainLooper().thread.stackTrace
                            .joinToString("\n") { "    at $it" }
                        File(dir, "anr.log").appendText(
                            "=== [${java.util.Date()}] main thread stalled ${stalled}ms ===\n" +
                                "mem: ${memSnapshot()}\n" +
                                "--- main thread ---\n$mainStack\n" +
                                "--- session.log tail ---\n" +
                                tailOf(File(dir, "session.log"), 3000) + "\n\n",
                        )
                    }
                } catch (_: Throwable) {
                }
            }
        }
        thread.isDaemon = true
        thread.start()
    }
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, EXPORT_CHANNEL)
            .setMethodCallHandler(::handleExportCall)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_MEMORY_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "getProfile") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val manager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                result.success(
                    mapOf(
                        "memoryClassMb" to manager.memoryClass,
                        "isLowRamDevice" to manager.isLowRamDevice,
                    ),
                )
            }
    }

    private fun handleExportCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "saveImage") {
            result.notImplemented()
            return
        }
        val sourcePath = call.argument<String>("sourcePath")?.trim().orEmpty()
        val displayName = call.argument<String>("displayName")?.trim().orEmpty()
        val mimeType = call.argument<String>("mimeType")?.trim().orEmpty()
        val albumName = call.argument<String>("albumName")?.trim().orEmpty().ifEmpty { "Yuri300" }
        if (sourcePath.isEmpty() || displayName.isEmpty() || mimeType.isEmpty()) {
            result.error("mediaWriteFailed", "Invalid image export request", null)
            return
        }
        val request = PendingExport(sourcePath, displayName, mimeType, albumName, result)
        if (Build.VERSION.SDK_INT in Build.VERSION_CODES.M..Build.VERSION_CODES.P &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                PackageManager.PERMISSION_GRANTED
        ) {
            if (pendingPermissionExport != null) {
                result.error("mediaWriteFailed", "Another permission request is active", null)
                return
            }
            pendingPermissionExport = request
            requestPermissions(
                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                STORAGE_PERMISSION_REQUEST,
            )
            return
        }
        saveImage(request)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != STORAGE_PERMISSION_REQUEST) return
        val request = pendingPermissionExport ?: return
        pendingPermissionExport = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            saveImage(request)
        } else {
            request.result.error("permissionDenied", "Storage permission was denied", null)
        }
    }

    private fun saveImage(request: PendingExport) {
        val source = File(request.sourcePath)
        if (!source.isFile) {
            request.result.error("mediaWriteFailed", "Cached image file is missing", null)
            return
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                saveToMediaStore(request, source)
            } else {
                saveToLegacyPictures(request, source)
            }
        } catch (error: Exception) {
            request.result.error("mediaWriteFailed", error.message, null)
        }
    }

    private fun saveToMediaStore(request: PendingExport, source: File) {
        val resolver = contentResolver
        val relativePath = "${Environment.DIRECTORY_PICTURES}/${request.albumName}"
        val displayName = uniqueMediaStoreName(request.displayName, relativePath)
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, displayName)
            put(MediaStore.Images.Media.MIME_TYPE, request.mimeType)
            put(MediaStore.Images.Media.RELATIVE_PATH, relativePath)
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("Unable to create MediaStore entry")
        try {
            resolver.openOutputStream(uri, "w")?.use { output ->
                FileInputStream(source).use { input -> input.copyTo(output) }
            } ?: throw IllegalStateException("Unable to open MediaStore output")
            resolver.update(
                uri,
                ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) },
                null,
                null,
            )
            request.result.success(
                mapOf(
                    "locator" to uri.toString(),
                    "displayLocation" to "$relativePath/$displayName",
                ),
            )
        } catch (error: Exception) {
            resolver.delete(uri, null, null)
            throw error
        }
    }

    private fun uniqueMediaStoreName(displayName: String, relativePath: String): String {
        val dot = displayName.lastIndexOf('.')
        val base = if (dot > 0) displayName.substring(0, dot) else displayName
        val extension = if (dot > 0) displayName.substring(dot) else ""
        var candidate = displayName
        var suffix = 1
        while (mediaStoreNameExists(candidate, relativePath)) {
            candidate = "$base ($suffix)$extension"
            suffix += 1
        }
        return candidate
    }

    private fun mediaStoreNameExists(displayName: String, relativePath: String): Boolean {
        val projection = arrayOf(MediaStore.Images.Media._ID)
        val selection =
            "${MediaStore.Images.Media.DISPLAY_NAME}=? AND ${MediaStore.Images.Media.RELATIVE_PATH}=?"
        val normalizedPath = if (relativePath.endsWith('/')) relativePath else "$relativePath/"
        return contentResolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            arrayOf(displayName, normalizedPath),
            null,
        )?.use { it.moveToFirst() } == true
    }

    @Suppress("DEPRECATION")
    private fun saveToLegacyPictures(request: PendingExport, source: File) {
        val directory = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
            request.albumName,
        )
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Unable to create Pictures directory")
        }
        val destination = uniqueLegacyFile(directory, request.displayName)
        FileInputStream(source).use { input ->
            FileOutputStream(destination).use { output -> input.copyTo(output) }
        }
        MediaScannerConnection.scanFile(
            this,
            arrayOf(destination.absolutePath),
            arrayOf(request.mimeType),
        ) { _, uri ->
            request.result.success(
                mapOf(
                    "locator" to (uri ?: Uri.fromFile(destination)).toString(),
                    "displayLocation" to "Pictures/${request.albumName}/${destination.name}",
                ),
            )
        }
    }

    private fun uniqueLegacyFile(directory: File, displayName: String): File {
        val dot = displayName.lastIndexOf('.')
        val base = if (dot > 0) displayName.substring(0, dot) else displayName
        val extension = if (dot > 0) displayName.substring(dot) else ""
        var candidate = File(directory, displayName)
        var suffix = 1
        while (candidate.exists()) {
            candidate = File(directory, "$base ($suffix)$extension")
            suffix += 1
        }
        return candidate
    }

    private data class PendingExport(
        val sourcePath: String,
        val displayName: String,
        val mimeType: String,
        val albumName: String,
        val result: MethodChannel.Result,
    )
}
