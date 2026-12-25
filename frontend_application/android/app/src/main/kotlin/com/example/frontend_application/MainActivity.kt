package com.example.frontend_application

import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "com.dailyvisitor/offline_map"
    private val copyExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dailyvisitor/dialer")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openDialer" -> {
                        val phone = call.argument<String>("phoneNumber")?.trim() ?: ""
                        if (phone.isEmpty()) {
                            result.error("INVALID_PHONE", "Phone number is required.", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val intent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:$phone"))
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("DIAL_FAILED", e.message ?: "Could not open phone dialer.", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "copyAssetToFile" -> {
                        val assetKey = call.argument<String>("assetKey")
                        val targetPath = call.argument<String>("targetPath")
                        if (assetKey.isNullOrBlank() || targetPath.isNullOrBlank()) {
                            result.error("INVALID_ARGS", "assetKey and targetPath are required.", null)
                            return@setMethodCallHandler
                        }
                        copyAssetInBackground(assetKey, targetPath, result)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun copyAssetInBackground(
        assetKey: String,
        targetPath: String,
        result: MethodChannel.Result
    ) {
        copyExecutor.execute {
            val targetFile = File(targetPath)
            val parentDir = targetFile.parentFile
            if (parentDir != null && !parentDir.exists()) {
                parentDir.mkdirs()
            }

            val tmpFile = File("$targetPath.tmp")
            val flutterAssetPath = "flutter_assets/$assetKey"

            try {
                if (tmpFile.exists()) {
                    tmpFile.delete()
                }

                // Estimate required space from AssetFileDescriptor if uncompressed (noCompress)
                var expectedBytes = -1L
                try {
                    assets.openFd(flutterAssetPath).use { afd ->
                        expectedBytes = afd.length
                    }
                } catch (_: Exception) {
                    // Fallback if compressed asset
                }

                val checkDir = parentDir ?: filesDir
                val usableBytes = checkDir.usableSpace
                if (expectedBytes > 0 && usableBytes < expectedBytes + (16L * 1024L * 1024L)) {
                    mainHandler.post {
                        result.error(
                            "INSUFFICIENT_STORAGE",
                            "Not enough free device storage to initialize Punjab offline map.",
                            null
                        )
                    }
                    return@execute
                }

                assets.open(flutterAssetPath).use { input ->
                    FileOutputStream(tmpFile).use { output ->
                        val buffer = ByteArray(64 * 1024)
                        var bytesRead: Int
                        while (input.read(buffer).also { bytesRead = it } != -1) {
                            output.write(buffer, 0, bytesRead)
                        }
                        output.fd.sync()
                    }
                }

                if (targetFile.exists()) {
                    targetFile.delete()
                }
                if (!tmpFile.renameTo(targetFile)) {
                    throw IOException("Failed to finalize offline map database file.")
                }

                mainHandler.post {
                    result.success(targetFile.length())
                }
            } catch (e: Exception) {
                if (tmpFile.exists()) {
                    tmpFile.delete()
                }
                val code = if (e.message?.contains("ENOSPC", ignoreCase = true) == true ||
                    e.message?.contains("No space", ignoreCase = true) == true
                ) {
                    "INSUFFICIENT_STORAGE"
                } else {
                    "COPY_FAILED"
                }
                mainHandler.post {
                    result.error(code, e.message ?: "Failed to copy offline map dataset.", null)
                }
            }
        }
    }
}
