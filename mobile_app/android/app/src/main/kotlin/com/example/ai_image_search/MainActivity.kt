package com.example.ai_image_search

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.example.ai_image_search/pdf_export"
        private const val UPDATER_CHANNEL = "com.example.ai_image_search/app_updater"
        private const val STORAGE_PERMISSION_REQUEST_CODE = 4401
    }

    private var pendingBytes: ByteArray? = null
    private var pendingFileName: String? = null
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "savePdf" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val rawName = call.argument<String>("fileName") ?: "doculens_export.pdf"
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("INVALID_PDF", "PDF payload is empty.", null)
                        return@setMethodCallHandler
                    }
                    val safeName = sanitizePdfName(rawName)
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.WRITE_EXTERNAL_STORAGE
                        ) == PackageManager.PERMISSION_GRANTED
                        if (!granted) {
                            pendingBytes = bytes
                            pendingFileName = safeName
                            pendingResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                                STORAGE_PERMISSION_REQUEST_CODE
                            )
                            return@setMethodCallHandler
                        }
                    }
                    finishSavePdf(bytes, safeName, allowPublicDownloads = true, result = result)
                }

                "openPdf" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_PATH", "No PDF file path provided.", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = File(path)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "Exported PDF file could not be found.", null)
                            return@setMethodCallHandler
                        }
                        val uri = FileProvider.getUriForFile(
                            this,
                            "${applicationContext.packageName}.fileprovider",
                            file
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/pdf")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(Intent.createChooser(intent, "Open Searchable PDF"))
                        result.success(true)
                    } catch (_: ActivityNotFoundException) {
                        result.error("NO_VIEWER", "No PDF viewer app is installed on this device.", null)
                    } catch (e: Exception) {
                        result.error("OPEN_FAILED", e.message ?: "Unable to open PDF.", null)
                    }
                }

                "sharePdf" -> {
                    val path = call.argument<String>("path")
                    val title = call.argument<String>("title") ?: "Share Searchable PDF"
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_PATH", "No PDF file path provided.", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = File(path)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "Exported PDF file could not be found.", null)
                            return@setMethodCallHandler
                        }
                        val uri = FileProvider.getUriForFile(
                            this,
                            "${applicationContext.packageName}.fileprovider",
                            file
                        )
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            type = "application/pdf"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            putExtra(Intent.EXTRA_SUBJECT, title)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(Intent.createChooser(intent, title))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SHARE_FAILED", e.message ?: "Unable to share PDF.", null)
                    }
                }

                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppVersionCode" -> {
                    try {
                        val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        val vCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pkgInfo.longVersionCode.toInt()
                        } else {
                            @Suppress("DEPRECATION")
                            pkgInfo.versionCode
                        }
                        result.success(
                            mapOf(
                                "versionCode" to vCode,
                                "versionName" to (pkgInfo.versionName ?: "1.0.0"),
                                "lastUpdateTime" to (pkgInfo.lastUpdateTime / 1000L).toInt()
                            )
                        )
                    } catch (e: Exception) {
                        result.error("VERSION_ERROR", e.message ?: "Failed to read version", null)
                    }
                }

                "getUpdatesDir" -> {
                    val dir = File(cacheDir, "updates").apply { mkdirs() }
                    result.success(dir.absolutePath)
                }

                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_PATH", "No APK path provided.", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = File(path)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "Downloaded APK file not found.", null)
                            return@setMethodCallHandler
                        }
                        val uri = FileProvider.getUriForFile(
                            this,
                            "${applicationContext.packageName}.fileprovider",
                            file
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_FAILED", e.message ?: "Unable to launch installer.", null)
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == STORAGE_PERMISSION_REQUEST_CODE && pendingResult != null) {
            val bytes = pendingBytes
            val name = pendingFileName ?: "doculens_export.pdf"
            val res = pendingResult!!
            pendingBytes = null
            pendingFileName = null
            pendingResult = null

            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (bytes != null) {
                finishSavePdf(bytes, name, allowPublicDownloads = granted, result = res)
            } else {
                res.error("INVALID_PDF", "PDF payload was lost during permission request.", null)
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppVersionCode" -> {
                    try {
                        val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        val vCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pkgInfo.longVersionCode.toInt()
                        } else {
                            @Suppress("DEPRECATION")
                            pkgInfo.versionCode
                        }
                        result.success(
                            mapOf(
                                "versionCode" to vCode,
                                "versionName" to (pkgInfo.versionName ?: "1.0.0"),
                                "lastUpdateTime" to (pkgInfo.lastUpdateTime / 1000L).toInt()
                            )
                        )
                    } catch (e: Exception) {
                        result.error("VERSION_ERROR", e.message ?: "Failed to read version", null)
                    }
                }

                "getUpdatesDir" -> {
                    val dir = File(cacheDir, "updates").apply { mkdirs() }
                    result.success(dir.absolutePath)
                }

                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_PATH", "No APK path provided.", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = File(path)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "Downloaded APK file not found.", null)
                            return@setMethodCallHandler
                        }
                        val uri = FileProvider.getUriForFile(
                            this,
                            "${applicationContext.packageName}.fileprovider",
                            file
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_FAILED", e.message ?: "Unable to launch installer.", null)
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun sanitizePdfName(rawName: String): String {
        val base = rawName.replace(Regex("[^A-Za-z0-9._-]"), "_").trim('_')
        val nonEmpty = if (base.isEmpty()) "doculens_export" else base
        return if (nonEmpty.lowercase().endsWith(".pdf")) nonEmpty else "$nonEmpty.pdf"
    }

    private fun finishSavePdf(
        bytes: ByteArray,
        fileName: String,
        allowPublicDownloads: Boolean,
        result: MethodChannel.Result
    ) {
        try {
            // Write shareable/openable FileProvider copy in cacheDir/exports
            val exportCacheDir = File(cacheDir, "exports").apply { mkdirs() }
            val cacheFile = File(exportCacheDir, fileName)
            FileOutputStream(cacheFile).use { it.write(bytes) }

            var displayLocation = cacheFile.absolutePath
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, "application/pdf")
                    put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/DocuLens")
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val resolver = applicationContext.contentResolver
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                if (uri != null) {
                    resolver.openOutputStream(uri)?.use { out ->
                        out.write(bytes)
                    }
                    values.clear()
                    values.put(MediaStore.Downloads.IS_PENDING, 0)
                    resolver.update(uri, values, null, null)
                    displayLocation = "Downloads/DocuLens/$fileName"
                }
            } else if (allowPublicDownloads) {
                @Suppress("DEPRECATION")
                val downloadsDir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                    "DocuLens"
                ).apply { mkdirs() }
                val targetFile = File(downloadsDir, fileName)
                FileOutputStream(targetFile).use { it.write(bytes) }
                displayLocation = targetFile.absolutePath
            } else {
                val appDownloads = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: filesDir
                val targetFile = File(appDownloads, fileName).apply { parentFile?.mkdirs() }
                FileOutputStream(targetFile).use { it.write(bytes) }
                displayLocation = targetFile.absolutePath
            }

            result.success(
                mapOf(
                    "cachePath" to cacheFile.absolutePath,
                    "displayLocation" to displayLocation,
                    "fileName" to fileName
                )
            )
        } catch (e: Exception) {
            result.error("SAVE_FAILED", e.message ?: "Failed to save PDF to device.", null)
        }
    }
}
