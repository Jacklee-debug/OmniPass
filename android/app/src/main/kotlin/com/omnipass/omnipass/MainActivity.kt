package com.omnipass.omnipass

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.Executors

/** SAF keeps selected documents owned by one transfer until finish or discard. */
class MainActivity : FlutterActivity() {
    private data class Choice(val request: Int, val reply: MethodChannel.Result)

    private class Destination(val uri: Uri, val persisted: Boolean) {
        @Volatile var cancelled = false
        var writing = false
        var written = false
        var cleanupStarted = false
        val discardReplies = mutableListOf<MethodChannel.Result>()
    }

    private class Import(val uri: Uri) {
        val token = UUID.randomUUID().toString()
        var input: InputStream? = null
    }

    private val requestSave = 0x0F11
    private val requestOpen = 0x0F12
    private val io = Executors.newSingleThreadExecutor()
    private var pendingChoice: Choice? = null
    private var selectedDestination: Destination? = null
    private var selectedImport: Import? = null
    private var destroyed = false
    private val exportJournal by lazy { getSharedPreferences("omnipass_saf", MODE_PRIVATE) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val abandoned = exportJournal.getStringSet("pending", emptySet()).orEmpty().toList()
        io.execute {
            clearLegacyImportCopies()
            for (value in abandoned) {
                val uri = Uri.parse(value)
                if (deleteUnfinished(uri) && rememberPending(uri, false)) releaseWriteGrant(uri)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "omnipass/secure_screen")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setSecure" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            }
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "omnipass/saf")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "chooseDestination" -> choose(requestSave, call.argument<String>("name"), result)
                    "chooseImport" -> choose(requestOpen, null, result)
                    "writeFile" -> write(
                        call.argument<String>("destination"),
                        call.argument<String>("source"),
                        result,
                    )
                    "finishDestination" -> finish(call.argument<String>("destination"), result)
                    "discardDestination" -> discard(call.argument<String>("destination"), result)
                    "readImportChunk" -> readImport(call.argument<String>("source"), result)
                    "closeImport" -> closeImport(call.argument<String>("source"), result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun choose(request: Int, name: String?, result: MethodChannel.Result) {
        if (pendingChoice != null || selectedDestination != null || selectedImport != null) {
            result.error("busy", "上一次文件操作还未结束", null)
            return
        }
        pendingChoice = Choice(request, result)
        val saving = request == requestSave
        val intent = Intent(if (saving) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = if (!saving) "*/*" else if (name?.endsWith(".csv") == true) "text/csv" else "application/json"
            if (saving) {
                putExtra(Intent.EXTRA_TITLE, name ?: "omnipass.json")
            } else {
                putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/json", "text/json", "text/plain", "application/octet-stream"))
            }
        }
        try {
            startActivityForResult(intent, request)
        } catch (error: Exception) {
            pendingChoice = null
            result.error("saf_unavailable", error.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val choice = pendingChoice ?: return
        if (choice.request != requestCode) return
        pendingChoice = null
        val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (uri == null) {
            choice.reply.success(null)
        } else if (requestCode == requestSave) {
            val persisted = runCatching {
                contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                rememberPending(uri, true).also { if (!it) releaseWriteGrant(uri) }
            }.getOrDefault(false)
            selectedDestination = Destination(uri, persisted)
            choice.reply.success(uri.toString())
        } else {
            val source = Import(uri)
            selectedImport = source
            choice.reply.success(source.token)
        }
    }

    private fun write(destination: String?, source: String?, result: MethodChannel.Result) {
        val target = selectedDestination
        if (target == null || target.uri.toString() != destination || source == null ||
            target.writing || target.written || target.cancelled
        ) {
            result.error("saf_write", "保存位置已失效", null)
            return
        }
        target.writing = true
        io.execute {
            val failure = runCatching {
                File(source).inputStream().use { input ->
                    val output = contentResolver.openOutputStream(target.uri, "wt")
                        ?: throw IllegalStateException("无法写入所选位置")
                    output.use {
                        val buffer = ByteArray(64 * 1024)
                        while (!target.cancelled) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            if (!target.cancelled) it.write(buffer, 0, count)
                        }
                    }
                }
            }.exceptionOrNull()
            runOnUiThread {
                target.writing = false
                if (target.cancelled) {
                    removeDestination(target)
                    result.error("saf_cancelled", "文件交付已撤销", null)
                } else if (failure != null) {
                    result.error("saf_write", failure.message, null)
                } else {
                    target.written = true
                    result.success(null)
                }
            }
        }
    }

    private fun finish(destination: String?, result: MethodChannel.Result) {
        val target = selectedDestination
        if (target == null || target.uri.toString() != destination || !target.written || target.cancelled) {
            result.error("saf_write", "文件尚未完成交付", null)
            return
        }
        if (target.persisted && !rememberPending(target.uri, false)) {
            result.error("saf_write", "无法确认文件交付", null)
            return
        }
        selectedDestination = null
        if (target.persisted) releaseWriteGrant(target.uri)
        result.success(null)
    }

    private fun discard(destination: String?, result: MethodChannel.Result) {
        val target = selectedDestination
        if (target == null || target.uri.toString() != destination) {
            result.success(null)
            return
        }
        target.cancelled = true
        target.discardReplies.add(result)
        if (!target.writing) removeDestination(target)
    }

    private fun removeDestination(target: Destination) {
        if (target.cleanupStarted) return
        target.cleanupStarted = true
        // Keep ownership until cleanup settles so another picker cannot replace it.
        io.execute {
            val removed = deleteUnfinished(target.uri)
            if (removed && target.persisted && rememberPending(target.uri, false)) {
                releaseWriteGrant(target.uri)
            }
            runOnUiThread {
                if (selectedDestination === target) selectedDestination = null
                if (destroyed) io.shutdown()
                for (reply in target.discardReplies) {
                    if (removed) reply.success(null)
                    else reply.error("saf_cleanup", "未能删除未完成的导出文件", null)
                }
                target.discardReplies.clear()
            }
        }
    }

    @Synchronized
    private fun rememberPending(uri: Uri, add: Boolean): Boolean {
        val pending = exportJournal.getStringSet("pending", emptySet()).orEmpty().toMutableSet()
        if (add) pending.add(uri.toString()) else pending.remove(uri.toString())
        return exportJournal.edit().putStringSet("pending", pending).commit()
    }

    private fun releaseWriteGrant(uri: Uri) {
        runCatching {
            contentResolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        }
    }

    private fun deleteUnfinished(uri: Uri): Boolean {
        val removed = try {
            DocumentsContract.deleteDocument(contentResolver, uri)
        } catch (_: FileNotFoundException) {
            true
        } catch (_: Exception) {
            false
        }
        if (!removed) {
            // Some providers cannot delete. Attempt to clear partial plaintext
            // while reporting that an invalid destination remains.
            runCatching { contentResolver.openOutputStream(uri, "wt")?.close() }
        }
        return removed
    }

    private fun readImport(token: String?, result: MethodChannel.Result) {
        val source = selectedImport
        if (source == null || source.token != token) {
            result.error("saf_read", "所选文件已失效", null)
            return
        }
        io.execute {
            val chunk = runCatching {
                val input = source.input ?: (contentResolver.openInputStream(source.uri)
                    ?: throw IllegalStateException("无法读取所选文件")).also { source.input = it }
                val buffer = ByteArray(64 * 1024)
                var count: Int
                do {
                    count = input.read(buffer)
                } while (count == 0)
                if (count < 0) null else buffer.copyOf(count)
            }
            runOnUiThread {
                chunk.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("saf_read", it.message, null) },
                )
            }
        }
    }

    private fun closeImport(token: String?, result: MethodChannel.Result) {
        val source = selectedImport
        if (source == null || source.token != token) {
            result.success(null)
            return
        }
        selectedImport = null
        io.execute {
            runCatching { source.input?.close() }
            runOnUiThread { result.success(null) }
        }
    }

    override fun onDestroy() {
        destroyed = true
        selectedImport?.let { source -> io.execute { runCatching { source.input?.close() } } }
        selectedImport = null
        val target = selectedDestination
        if (target == null) {
            io.shutdown()
        } else {
            target.cancelled = true
            if (!target.writing) removeDestination(target)
        }
        super.onDestroy()
    }

    private fun clearLegacyImportCopies() {
        // Older builds opened only JSON via file_selector. Its Android plugin
        // stored those copies under a deterministic version-3 UUID in cache.
        val legacyFolder = Regex("[0-9a-f]{8}-[0-9a-f]{4}-3[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")
        cacheDir.listFiles()?.forEach { directory ->
            runCatching {
                if (directory.isDirectory && legacyFolder.matches(directory.name) &&
                    directory.canonicalFile.parentFile == cacheDir.canonicalFile
                ) {
                    val file = directory.listFiles()?.singleOrNull()
                    if (file != null && file.isFile && file.extension.equals("json", ignoreCase = true) &&
                        file.canonicalFile.parentFile == directory.canonicalFile
                    ) {
                        if (file.delete()) directory.delete()
                    }
                }
            }
        }
    }
}
