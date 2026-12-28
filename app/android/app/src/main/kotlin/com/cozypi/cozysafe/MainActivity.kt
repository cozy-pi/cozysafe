package com.cozypi.cozysafe

import android.app.Activity
import android.app.LocaleManager
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.LocaleList
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.view.WindowManager
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** The foreground service that keeps a sync going with the phone locked: off until Google
 *  Play's declaration is filed (AndroidManifest.xml has its permissions commented out). */
private const val SYNC_SERVICE = false

class MainActivity : FlutterFragmentActivity() {
    // "cozysafe/originals" (lib/originals.dart): pick photos, videos or files keeping
    // where each came from, so that after they are encrypted into the vault the person can
    // remove the originals. Android itself asks before anything is deleted.
    private var pickResult: MethodChannel.Result? = null
    private var originals: MethodChannel? = null
    private var pickSession = 0
    @Volatile private var copyStopped = false
    private var deleteResult: MethodChannel.Result? = null
    private var pendingDocDeleted = 0
    private var pendingFailed = 0
    private var pendingMedia = 0
    private lateinit var pickMedia: ActivityResultLauncher<PickVisualMediaRequest>
    private lateinit var pickDocs: ActivityResultLauncher<Array<String>>
    private lateinit var confirmDelete: ActivityResultLauncher<IntentSenderRequest>
    // "cozysafe/open": Android's own "Open with" for one decrypted copy; answers once the
    // person is back in the app (the copy is removed then).
    private lateinit var openWith: ActivityResultLauncher<Intent>
    // "cozysafe/qr": QR codes for 2FA setup (QrCode.kt).
    private lateinit var qr: QrCode
    // "cozysafe/privacy": what Dart asked for (lib/screens/settings.dart, Settings.apply).
    private var privacy: MethodChannel? = null
    private var secureWanted = true
    private var recentsHidden = true
    // Android 14+ says when a screenshot is taken; Dart shows the warning (owner
    // 2026-11-04: with screenshots allowed, Android said nothing at all).
    private val screenshotSeen: Any? =
        if (Build.VERSION.SDK_INT >= 34) Activity.ScreenCaptureCallback { privacy?.invokeMethod("screenshot", null) } else null
    private var openResult: MethodChannel.Result? = null
    // "Save to a file" for the 24 words: the system's Save dialog, so the .txt lands in a
    // folder the person picks (Downloads, a USB drive…). Android's share sheet has no
    // "save to this phone" (a tester asked for it, 2026-11-17).
    private lateinit var saveDoc: ActivityResultLauncher<String>
    // The same, for the Recovery Key as a page to print: CreateDocument's type is fixed
    // when it is registered, and a .pdf saved as text/plain may get ".txt" added.
    private lateinit var savePdf: ActivityResultLauncher<String>
    private var saveResult: MethodChannel.Result? = null
    private var saveBytes: ByteArray? = null
    // Android 9 and older: leave to write to shared storage before saving to the gallery
    // (10+ adds to MediaStore without any permission).
    private lateinit var askWrite: ActivityResultLauncher<String>
    private var writeAsked: ((Boolean) -> Unit)? = null

    /// Where the system's Save dialog put the file: write the bytes held for it.
    private fun saved(uri: android.net.Uri?) {
        val r = saveResult
        val bytes = saveBytes
        saveResult = null
        saveBytes = null
        if (r == null) return
        if (uri == null || bytes == null) return r.success(false)
        try {
            contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes) } ?: return r.success(false)
            r.success(true)
        } catch (_: Throwable) {
            r.success(false)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Edge to edge on every Android, as Android 15 already does for SDK 35 (Google Play's
        // warning, 0.2.25): Flutter's SafeArea and MediaQuery padding keep clear of the bars.
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        // Hide the vault from the recent-apps preview and from screenshots
        // (docs/ui.md, review 2). Settings can turn it off ("cozysafe/privacy").
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        // Recent apps never show the vault, even with screenshots allowed: with "Lock as
        // soon as I leave the app" off it stays open behind that preview (Android 13+).
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
        // The system photo picker: no permission to read the whole library.
        pickMedia = registerForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(100)) { deliver(it) }
        pickDocs = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { deliver(it) }
        saveDoc = registerForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { saved(it) }
        savePdf = registerForActivityResult(ActivityResultContracts.CreateDocument("application/pdf")) { saved(it) }
        qr = QrCode(this)
        askWrite = registerForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
            writeAsked?.invoke(ok)
            writeAsked = null
        }
        openWith = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            openResult?.success(true)
            openResult = null
        }
        confirmDelete = registerForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { r ->
            val ok = r.resultCode == RESULT_OK
            finishDelete(
                deleted = pendingDocDeleted + if (ok) pendingMedia else 0,
                failed = pendingFailed,
                cancelled = !ok,
            )
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // Maker and model ("Google", "Pixel 8"), for the name nearby sync shows the other
        // device (lib/sync/device_name.dart). Not the device's own name: it often holds
        // the owner's name.
        MethodChannel(messenger, "cozysafe/device").setMethodCallHandler { call, result ->
            when (call.method) {
                "model" -> result.success(listOf(Build.MANUFACTURER ?: "", Build.MODEL ?: ""))
                // Top Secret Mode turned on or off (lib/top_secret_mode.dart): start again in a
                // fresh process, the old one and everything it held gone.
                "restart" -> {
                    packageManager.getLaunchIntentForPackage(packageName)?.component?.let {
                        startActivity(Intent.makeRestartActivityTask(it))
                    }
                    Runtime.getRuntime().exit(0)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "cozysafe/savefile").setMethodCallHandler { call, result ->
            if (call.method != "saveBytes") return@setMethodCallHandler result.notImplemented()
            val name = call.argument<String>("name") ?: "file.txt"
            val bytes = call.argument<ByteArray>("bytes") ?: return@setMethodCallHandler result.success(false)
            val launcher = if (call.argument<String>("mime") == "application/pdf") savePdf else saveDoc
            saveResult?.success(false) // one still open is given up
            saveResult = result
            saveBytes = bytes
            try {
                launcher.launch(name)
            } catch (_: Throwable) {
                saveResult = null
                saveBytes = null
                result.success(false)
            }
        }
        MethodChannel(messenger, "cozysafe/open").setMethodCallHandler { call, result ->
            if (call.method != "openWith") return@setMethodCallHandler result.notImplemented()
            val path = call.argument<String>("path") ?: return@setMethodCallHandler result.success(false)
            val mime = call.argument<String>("mime")?.ifEmpty { null } ?: "*/*"
            try {
                val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.open", File(path))
                val view = Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, mime)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                // Nothing opens this kind of file: false, and Dart offers the share sheet
                // (the manifest's <queries> lets this see the viewers).
                if (packageManager.queryIntentActivities(view, 0).isEmpty()) {
                    return@setMethodCallHandler result.success(false)
                }
                openResult?.success(true)
                openResult = result
                openWith.launch(Intent.createChooser(view, call.argument<String>("title")))
            } catch (_: Throwable) {
                openResult = null
                result.success(false)
            }
        }
        // The 24 words in Google Block Store, when Settings turns it on (BlockStore).
        MethodChannel(messenger, "cozysafe/blockstore").setMethodCallHandler { call, result ->
            BlockStore.handle(this, call.method, call.argument<String>("key"), call.argument<ByteArray>("bytes"), result)
        }
        MethodChannel(messenger, "cozysafe/qr").setMethodCallHandler { call, result -> qr.handle(call, result) }
        // The PIN's device key wrapped by a key in the Android Keystore (HwKey).
        MethodChannel(messenger, "cozysafe/hwkey").setMethodCallHandler { call, result ->
            val bytes = call.argument<ByteArray>("bytes")
            when (call.method) {
                "wrap" -> result.success(bytes?.let { HwKey.wrap(it) })
                "unwrap" -> result.success(bytes?.let { HwKey.unwrap(it) })
                else -> result.notImplemented()
            }
        }
        // While a sync runs (lib/sync/awake.dart): the screen stays on, and a foreground
        // service with a notification (SyncService) keeps it going with the phone locked.
        MethodChannel(messenger, "cozysafe/awake").setMethodCallHandler { call, result ->
            when (call.method) {
                "set" -> {
                    if (call.arguments as? Boolean == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        if (SYNC_SERVICE) SyncService.stop(this)
                    }
                    result.success(null)
                }
                "progress" -> {
                    if (!SYNC_SERVICE) return@setMethodCallHandler result.success(null)
                    askNotifications()
                    SyncService.show(
                        this,
                        call.argument<String>("title") ?: "",
                        call.argument<String>("text") ?: "",
                        call.argument<String>("channel") ?: "",
                        call.argument<Number>("done")?.toInt() ?: 0,
                        call.argument<Number>("total")?.toInt() ?: 0,
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        privacy = MethodChannel(messenger, "cozysafe/privacy")
        privacy!!.setMethodCallHandler { call, result ->
            if (call.method == "openUrl") {
                // Our own pages only (lib/links.dart); the system opens the browser.
                val uri = Uri.parse(call.arguments as? String ?: "")
                if (uri.scheme != "https" || uri.host != "safe.cozypi.com") return@setMethodCallHandler result.success(false)
                try {
                    startActivity(Intent(Intent.ACTION_VIEW, uri))
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            } else if (call.method == "openExternal") {
                // A link tapped in a note, after the person confirmed its host (lib/links.dart,
                // docs/security.md): http or https with a host, nothing else (no intent:,
                // file:, javascript: or app schemes), and only to a browsable app.
                val uri = Uri.parse(call.arguments as? String ?: "")
                val scheme = uri.scheme?.lowercase()
                if ((scheme != "https" && scheme != "http") || uri.host.isNullOrEmpty()) {
                    return@setMethodCallHandler result.success(false)
                }
                try {
                    startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            } else if (call.method == "copySecret") {
                // A password or one-time code (lib/entries/secure_clipboard.dart).
                SecureClipboard.copy(this, call.argument<String>("text") ?: "", call.argument<Int>("seconds") ?: 90)
                result.success(true)
            } else if (call.method == "clearClipboard") {
                // Text copied from a note, wiped as the vault locks or after its minute
                // while the app is not in front and cannot read the clipboard to compare
                // (lib/lock_guard.dart): emptied as it is.
                result.success(SecureClipboard.clear(this, false))
            } else if (call.method == "setSecure") {
                secureWanted = call.arguments == true
                setSecure(secureWanted)
                result.success(null)
            } else if (call.method == "setRecentsHidden") {
                // Hidden for every vault but a test build's test vault (owner 2026-11-04).
                recentsHidden = call.arguments != false
                if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(!recentsHidden)
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        // The app's own language (lib/language.dart), the same value as Settings → Apps →
        // Cozy Safe → Language. Android 13+ only; null tells Dart to keep its own pref.
        MethodChannel(messenger, "cozysafe/language").setMethodCallHandler { call, result ->
            if (Build.VERSION.SDK_INT < 33) return@setMethodCallHandler result.success(null)
            val manager = getSystemService(LocaleManager::class.java)
            when (call.method) {
                "get" -> result.success(manager.applicationLocales.takeIf { !it.isEmpty }?.toLanguageTags())
                "set" -> {
                    val tag = call.argument<String>("tag") ?: ""
                    // Applied at once: the activity handles locale changes itself.
                    manager.applicationLocales = LocaleList.forLanguageTags(tag)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        // Thumbnails for imported photos, made by the platform's decoder at the small size
        // directly (lib/screens/file_view.dart imageThumbnail): several at once, off the UI
        // thread. Pixels stay in memory; the JPEG goes back to Dart and is sealed there.
        MethodChannel(messenger, "cozysafe/media").setMethodCallHandler { call, result ->
            if (call.method == "decode") {
                // A photo to show that Flutter may not decode here (an iPhone's HEIC): the
                // platform decodes it in memory and hands back a JPEG; nothing is written.
                val bytes = call.argument<ByteArray>("bytes") ?: return@setMethodCallHandler result.success(null)
                val max = call.argument<Int>("maxSide") ?: 4096
                val main = android.os.Handler(android.os.Looper.getMainLooper())
                thumbnailPool.execute {
                    val jpeg = try { decodedJpeg(bytes, max) } catch (_: Throwable) { null }
                    main.post { result.success(jpeg) }
                }
                return@setMethodCallHandler
            }
            if (call.method != "thumbnail") return@setMethodCallHandler result.notImplemented()
            val path = call.argument<String>("path") ?: return@setMethodCallHandler result.success(null)
            val side = call.argument<Int>("shortSide") ?: 320
            val main = android.os.Handler(android.os.Looper.getMainLooper())
            thumbnailPool.execute {
                val bytes = try { thumbnailJpeg(path, side) } catch (_: Throwable) { null }
                main.post { result.success(bytes) }
            }
        }
        originals = MethodChannel(messenger, "cozysafe/originals").apply { setMethodCallHandler { call, result ->
            when (call.method) {
                "pickMedia", "pickFiles" -> {
                    // Dart waits for this answer: a pick still open (a second tap) is closed
                    // as "nothing picked", and a picker that cannot open answers the same,
                    // instead of leaving the app waiting for good (a tester's "it freezes",
                    // 2026-11-17).
                    pickResult?.success(0)
                    pickResult = result
                    pickSession = call.argument<Int>("session") ?: 0
                    try {
                        if (call.method == "pickMedia") {
                            pickMedia.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
                        } else {
                            pickDocs.launch(arrayOf("*/*"))
                        }
                    } catch (_: Throwable) {
                        pickResult = null
                        result.success(0)
                    }
                }
                "stopCopy" -> {
                    copyStopped = true
                    result.success(null)
                }
                "delete" -> delete(call.argument<List<String>>("ids") ?: emptyList(), result)
                "release" -> result.success(null)
                "saveToPhotos" -> {
                    @Suppress("UNCHECKED_CAST")
                    val files = (call.arguments as? List<Map<String, Any?>>) ?: emptyList()
                    saveToPhotos(files, result)
                }
                else -> result.notImplemented()
            }
        } }
        // "cozysafe/autofill" (lib/autofill.dart): whether Cozy Safe is the Autofill service,
        // and Android's own request to become it (CozyAutofillService).
        MethodChannel(messenger, "cozysafe/autofill").setMethodCallHandler { call, result ->
            when (call.method) {
                "enabled" -> result.success(
                    Build.VERSION.SDK_INT >= 26 &&
                        getSystemService(android.view.autofill.AutofillManager::class.java)?.hasEnabledAutofillServices() == true
                )
                // "turnOn" is Android's own choice of service too: it already takes one tap.
                "openSettings", "turnOn" -> {
                    if (Build.VERSION.SDK_INT >= 26) {
                        try {
                            startActivity(Intent(android.provider.Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE, Uri.parse("package:$packageName")))
                        } catch (_: Throwable) {
                            try { startActivity(Intent(android.provider.Settings.ACTION_SETTINGS)) } catch (_: Throwable) {}
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private var askedNotifications = false

    /// Android 13+: the sync notification needs the person's yes. Asked when a sync
    /// starts, once per launch; if they say no the sync still keeps running, only the
    /// notification is hidden.
    private fun askNotifications() {
        if (Build.VERSION.SDK_INT < 33 || askedNotifications) return
        askedNotifications = true
        if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7302)
    }

    private fun setSecure(on: Boolean) {
        if (on) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    override fun onStart() {
        super.onStart()
        if (Build.VERSION.SDK_INT >= 34) registerScreenCaptureCallback(mainExecutor, screenshotSeen as Activity.ScreenCaptureCallback)
    }

    override fun onStop() {
        if (Build.VERSION.SDK_INT >= 34) unregisterScreenCaptureCallback(screenshotSeen as Activity.ScreenCaptureCallback)
        super.onStop()
    }

    // Before Android 13 only FLAG_SECURE keeps the vault out of recent apps: on while the
    // app is away, back to what was asked on return.
    override fun onPause() {
        if (Build.VERSION.SDK_INT < 33 && recentsHidden) setSecure(true)
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (Build.VERSION.SDK_INT < 33) setSecure(secureWanted)
    }

    // A password copied before the process died is cleared once the app is in front
    // again, where the clipboard can be read (SecureClipboard).
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) SecureClipboard.leftBehind(this)
    }

    override fun onDestroy() {
        // The app is closing (not just turning): no sync is left to keep alive.
        if (isFinishing && SYNC_SERVICE) SyncService.stop(this)
        super.onDestroy()
    }

    /// When a picked item was taken or last changed, if its provider says: the photo
    /// picker and MediaStore answer "datetaken", document providers "last_modified"
    /// (both in milliseconds). A provider that does not know a column is skipped.
    private fun originalMs(uri: Uri): Long? {
        for (column in arrayOf("datetaken", DocumentsContract.Document.COLUMN_LAST_MODIFIED)) {
            try {
                contentResolver.query(uri, arrayOf(column), null, null, null)?.use { c ->
                    if (c.moveToFirst() && c.columnCount > 0 && !c.isNull(0)) {
                        val ms = c.getLong(0)
                        if (ms > 0) return ms
                    }
                }
            } catch (e: Exception) {
                // Not a column this provider has.
            }
        }
        return null
    }

    /// Copy each picked item into the app's cache (the vault encrypts from there; the copy
    /// is deleted right after) and say where it came from.
    private fun deliver(uris: List<Uri>) {
        val result = pickResult ?: return
        pickResult = null
        // The count first, then each file as soon as it is copied, so the vault encrypts
        // while the rest are still being copied (owner 2026-10-23). Three at a time.
        result.success(uris.size)
        if (uris.isEmpty()) return
        copyStopped = false
        val session = pickSession
        val dir = File(cacheDir, "pick").apply { mkdirs() }
        val pool = java.util.concurrent.Executors.newFixedThreadPool(3)
        for (uri in uris) pool.execute {
            val item = mutableMapOf<String, Any>("session" to session)
            val started = System.nanoTime()
            if (!copyStopped) try {
                var name = "file"
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst() && !c.isNull(0)) name = c.getString(0)
                }
                val safe = name.replace('/', '-')
                val copy = File(dir, "${System.nanoTime()}-$safe")
                contentResolver.openInputStream(uri)?.use { input -> copy.outputStream().use { input.copyTo(it) } }
                // The copy keeps the original's date: the vault files a photo under the day
                // it was made when the picture itself does not say (lib/media_date.dart).
                originalMs(uri)?.let { copy.setLastModified(it) }
                item.putAll(mapOf(
                    "path" to copy.path,
                    "name" to safe,
                    "mime" to (contentResolver.getType(uri) ?: ""),
                    "id" to uri.toString(),
                    "ms" to ((System.nanoTime() - started) / 1_000_000).toInt(),
                ))
            } catch (e: Exception) {
                // Not readable: sent without a path, and left out.
            }
            runOnUiThread { originals?.invokeMethod("copied", item) }
        }
        pool.shutdown()
    }

    /// A MediaStore item behind a photo-picker or media-documents URI, so Android can ask
    /// to delete it without this app reading the whole library.
    private fun mediaStoreUri(uri: Uri): Uri? {
        val type = contentResolver.getType(uri) ?: ""
        val collection = when {
            type.startsWith("video/") -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            type.startsWith("image/") -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            else -> return null
        }
        val id = when {
            uri.authority == "media" && uri.pathSegments.contains("picker") -> uri.lastPathSegment?.toLongOrNull()
            uri.authority == "com.android.providers.media.documents" ->
                DocumentsContract.getDocumentId(uri).substringAfter(':').toLongOrNull()
            uri.authority == "media" -> uri.lastPathSegment?.toLongOrNull()
            else -> null
        } ?: return null
        return ContentUris.withAppendedId(collection, id)
    }

    /// Decrypted copies the vault exported, added to the gallery under "Cozy Safe" (a review
    /// on the App Store asked for many at once, 2026-12-17). Answers how many were added;
    /// `denied` when Android 9 or older refused leave to write.
    private fun saveToPhotos(files: List<Map<String, Any?>>, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 29 &&
            checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
            writeAsked = { ok -> if (ok) saveToPhotos(files, result) else result.error("denied", null, null) }
            try { askWrite.launch(android.Manifest.permission.WRITE_EXTERNAL_STORAGE) } catch (_: Throwable) {
                writeAsked = null
                result.error("denied", null, null)
            }
            return
        }
        val main = android.os.Handler(android.os.Looper.getMainLooper())
        Thread {
            var saved = 0
            var failure: Throwable? = null
            for (f in files) {
                val path = f["path"] as? String ?: continue
                val video = f["video"] as? Boolean ?: false
                try {
                    addToGallery(File(path), video)
                    saved++
                } catch (e: Throwable) {
                    failure = e
                }
            }
            main.post {
                val e = failure
                if (saved == 0 && e != null) result.error("failed", e.toString(), null) else result.success(saved)
            }
        }.start()
    }

    private fun addToGallery(file: File, video: Boolean) {
        val ext = file.extension.lowercase()
        val mime = android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
            ?: if (video) "video/mp4" else "image/jpeg"
        val values = android.content.ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
        }
        val collection = if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        if (Build.VERSION.SDK_INT >= 29) {
            val folder = if (video) android.os.Environment.DIRECTORY_MOVIES else android.os.Environment.DIRECTORY_PICTURES
            values.put(MediaStore.MediaColumns.RELATIVE_PATH, "$folder/Cozy Safe")
            values.put(MediaStore.MediaColumns.IS_PENDING, 1)
        } else {
            @Suppress("DEPRECATION")
            val base = android.os.Environment.getExternalStoragePublicDirectory(
                if (video) android.os.Environment.DIRECTORY_MOVIES else android.os.Environment.DIRECTORY_PICTURES)
            val dir = File(base, "Cozy Safe").apply { mkdirs() }
            var target = File(dir, file.name)
            var n = 1
            while (target.exists()) target = File(dir, "${file.nameWithoutExtension} ($n).${file.extension}").also { n++ }
            @Suppress("DEPRECATION")
            values.put(MediaStore.MediaColumns.DATA, target.absolutePath)
        }
        val uri = contentResolver.insert(collection, values) ?: throw java.io.IOException("insert")
        try {
            contentResolver.openOutputStream(uri)?.use { out -> file.inputStream().use { it.copyTo(out) } }
                ?: throw java.io.IOException("open")
            if (Build.VERSION.SDK_INT >= 29) {
                contentResolver.update(uri, android.content.ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
            }
        } catch (e: Throwable) {
            try { contentResolver.delete(uri, null, null) } catch (_: Throwable) {}
            throw e
        }
    }

    private fun delete(ids: List<String>, result: MethodChannel.Result) {
        if (deleteResult != null) return result.error("busy", null, null)
        deleteResult = result
        pendingDocDeleted = 0
        pendingFailed = 0
        val media = mutableListOf<Uri>()
        for (s in ids) {
            val uri = Uri.parse(s)
            val m = if (Build.VERSION.SDK_INT >= 30) mediaStoreUri(uri) else null
            if (m != null) {
                media.add(m)
                continue
            }
            try {
                if (DocumentsContract.deleteDocument(contentResolver, uri)) pendingDocDeleted++ else pendingFailed++
            } catch (e: Exception) {
                pendingFailed++
            }
        }
        if (media.isEmpty() || Build.VERSION.SDK_INT < 30) {
            return finishDelete(pendingDocDeleted, pendingFailed, false)
        }
        try {
            // Android shows the items and asks; they go to its trash where it has one.
            val ask = MediaStore.createDeleteRequest(contentResolver, media)
            pendingMedia = media.size
            confirmDelete.launch(IntentSenderRequest.Builder(ask.intentSender).build())
        } catch (e: Exception) {
            finishDelete(pendingDocDeleted, pendingFailed + media.size, false)
        }
    }

    private fun finishDelete(deleted: Int, failed: Int, cancelled: Boolean) {
        val result = deleteResult ?: return
        deleteResult = null
        pendingMedia = 0
        result.success(mapOf("deleted" to deleted, "failed" to failed, "cancelled" to cancelled))
    }

    private val thumbnailPool = java.util.concurrent.Executors.newFixedThreadPool(3)

    /// A JPEG whose shorter side is about [side] pixels, upright. ImageDecoder (Android 9+)
    /// decodes straight at the target size; older phones subsample with BitmapFactory and
    /// turn the picture by its EXIF orientation.
    /// [bytes] (a picture in memory) as a JPEG at most [maxSide] px on its longer side,
    /// turned upright. Android 9+ (ImageDecoder reads HEIF); null before that.
    private fun decodedJpeg(bytes: ByteArray, maxSide: Int): ByteArray? {
        if (Build.VERSION.SDK_INT < 28) return null
        val source = android.graphics.ImageDecoder.createSource(java.nio.ByteBuffer.wrap(bytes))
        val bitmap = android.graphics.ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            val w = info.size.width
            val h = info.size.height
            val scale = maxSide.toFloat() / maxOf(w, h)
            if (scale < 1f) decoder.setTargetSize(maxOf(1, (w * scale).toInt()), maxOf(1, (h * scale).toInt()))
            decoder.allocator = android.graphics.ImageDecoder.ALLOCATOR_SOFTWARE
        }
        val out = java.io.ByteArrayOutputStream()
        bitmap.compress(android.graphics.Bitmap.CompressFormat.JPEG, 92, out)
        bitmap.recycle()
        return out.toByteArray()
    }

    private fun thumbnailJpeg(path: String, side: Int): ByteArray? {
        val bitmap: android.graphics.Bitmap = if (Build.VERSION.SDK_INT >= 28) {
            val source = android.graphics.ImageDecoder.createSource(java.io.File(path))
            android.graphics.ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                val w = info.size.width
                val h = info.size.height
                val scale = side.toFloat() / minOf(w, h)
                if (scale < 1f) decoder.setTargetSize(maxOf(1, (w * scale).toInt()), maxOf(1, (h * scale).toInt()))
                decoder.allocator = android.graphics.ImageDecoder.ALLOCATOR_SOFTWARE
            }
        } else {
            val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            android.graphics.BitmapFactory.decodeFile(path, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            var sample = 1
            while (minOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= side) sample *= 2
            val decoded = android.graphics.BitmapFactory.decodeFile(
                path, android.graphics.BitmapFactory.Options().apply { inSampleSize = sample }
            ) ?: return null
            val degrees = when (android.media.ExifInterface(path).getAttributeInt(
                android.media.ExifInterface.TAG_ORIENTATION, android.media.ExifInterface.ORIENTATION_NORMAL
            )) {
                android.media.ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                android.media.ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                android.media.ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
            if (degrees == 0f) decoded else android.graphics.Bitmap.createBitmap(
                decoded, 0, 0, decoded.width, decoded.height,
                android.graphics.Matrix().apply { postRotate(degrees) }, true
            )
        }
        val out = java.io.ByteArrayOutputStream()
        bitmap.compress(android.graphics.Bitmap.CompressFormat.JPEG, 80, out)
        bitmap.recycle()
        return out.toByteArray()
    }
}
