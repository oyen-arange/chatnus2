package com.catslovecut.editor

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.app.ActivityManager
import android.graphics.Bitmap
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaPlayer
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.util.Size
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import android.os.StatFs
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.view.Surface
import androidx.core.content.FileProvider
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

/// Opens the phone media an AM project names (`content://media/...`) for the renderer, saves
/// exported videos and frames to the gallery, and gives the editor's preview a texture the
/// renderer draws straight into.
class MainActivity : FlutterActivity() {
    // File descriptors of the open project's media; closed when the next project opens them.
    private val open = mutableListOf<Int>()
    private var afterPermission: (() -> Unit)? = null
    // The add popup's mini browsers: MediaStore work off the main thread, one audio preview.
    private val io = Executors.newSingleThreadExecutor()
    // Thumbnails on their own threads, so a long queue of them never holds up a list.
    private val thumbs = Executors.newFixedThreadPool(2)
    private val main = Handler(Looper.getMainLooper())
    private var preview: MediaPlayer? = null

    // The preview's texture, and the viewer (an `am_viewer_open` pointer) drawing into it.
    private var producer: TextureRegistry.SurfaceProducer? = null
    private var viewer = 0L
    private var width = 1
    private var height = 1

    /// Rust (`render/src/ffi.rs`): draws `viewer`'s preview into `surface`, or stops when null.
    private external fun nativeAttach(viewer: Long, surface: Surface?, width: Int, height: Int): Boolean

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        System.loadLibrary("am_render")
        val surface = MethodChannel(engine.dartExecutor.binaryMessenger, "motive/surface")
        surface.setMethodCallHandler { call, result ->
            when (call.method) {
                "create" -> {
                    releasePreview()
                    val p = engine.renderer.createSurfaceProducer()
                    p.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                        // The app came back: draw into the new surface and ask for a frame.
                        override fun onSurfaceAvailable() {
                            if (viewer != 0L) nativeAttach(viewer, p.surface, width, height)
                            surface.invokeMethod("redraw", null)
                        }

                        override fun onSurfaceCleanup() {
                            if (viewer != 0L) nativeAttach(viewer, null, 0, 0)
                        }
                    })
                    producer = p
                    result.success(p.id())
                }
                // A new size, or the first one: the producer may hand out a new surface.
                "size" -> {
                    val p = producer ?: return@setMethodCallHandler result.error("size", "no texture", null)
                    viewer = call.argument<Number>("viewer")!!.toLong()
                    width = call.argument<Int>("width")!!
                    height = call.argument<Int>("height")!!
                    p.setSize(width, height)
                    result.success(nativeAttach(viewer, p.surface, width, height))
                }
                // Only the caller's own texture: a page closing after the next one opened (the
                // template editor's Next) would otherwise take the new page's surface away.
                "release" -> {
                    val id = (call.arguments as Number?)?.toLong()
                    if (id == null || producer?.id() == id) releasePreview()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "motive/media").setMethodCallHandler { call, result ->
            when (call.method) {
                "openAll" -> {
                    val uris = call.arguments as List<*>
                    withPermission { result.success(openAll(uris.filterIsInstance<String>())) }
                }
                "toast" -> {
                    // AM's messages outside the editor are plain Android toasts.
                    android.widget.Toast.makeText(this, call.arguments as String, android.widget.Toast.LENGTH_SHORT).show()
                    result.success(null)
                }
                "saveMedia" -> withWrite {
                    runCatching {
                        saveMedia(call.argument<String>("path")!!, call.argument<String>("name")!!, call.argument<String>("mime")!!)
                    }
                        .onSuccess { result.success(it) }
                        .onFailure { result.error("save", it.message, null) }
                }
                "galleryCopy" -> {
                    val path = call.argument<String>("path")!!
                    val mime = call.argument<String>("mime")!!
                    withWrite {
                        io.execute {
                            val r = runCatching { galleryCopy(path, mime) }
                            main.post { r.fold({ result.success(it) }, { result.error("gallery", it.message, null) }) }
                        }
                    }
                }
                // Compress Video keeps a video's own frame rate.
                "videoFps" -> result.success(runCatching { videoFps(call.arguments as String) }.getOrNull())
                "freeSpace" -> result.success(StatFs(filesDir.path).availableBytes)
                // AM's SceneExporterKt.isEncoderSupported: an H.265 encoder takes this frame size.
                "hevcEncoder" -> result.success(
                    runCatching {
                        val f = MediaFormat.createVideoFormat("video/hevc", call.argument<Int>("width")!!, call.argument<Int>("height")!!)
                        !MediaCodecList(MediaCodecList.REGULAR_CODECS).findEncoderForFormat(f).isNullOrBlank()
                    }.getOrDefault(false)
                )
                "about" -> result.success(about())
                "listMedia" -> {
                    val audio = call.argument<Boolean>("audio") == true
                    withPermission {
                        io.execute {
                            val r = runCatching { listMedia(audio) }
                            main.post { r.fold({ result.success(it) }, { result.error("list", it.message, null) }) }
                        }
                    }
                }
                "thumb" -> {
                    val uri = call.argument<String>("uri")!!
                    val size = call.argument<Int>("size") ?: 240
                    thumbs.execute {
                        val r = runCatching { thumb(uri, size) }
                        main.post { result.success(r.getOrNull()) }
                    }
                }
                "copyUri" -> {
                    val uri = call.argument<String>("uri")!!
                    val path = call.argument<String>("path")!!
                    io.execute {
                        val r = runCatching {
                            contentResolver.openInputStream(Uri.parse(uri))!!.use { i -> File(path).outputStream().use { i.copyTo(it) } }
                        }
                        main.post { r.fold({ result.success(null) }, { result.error("copy", it.message, null) }) }
                    }
                }
                "previewAudio" -> {
                    preview?.release()
                    preview = null
                    val uri = call.argument<String>("uri")
                    if (uri != null) {
                        preview = runCatching { MediaPlayer.create(this, Uri.parse(uri))?.apply { start() } }.getOrNull()
                    }
                    result.success(preview != null)
                }
                // CatsLoveCut's settings links: the browser or the site's app opens them.
                "openUrl" -> runCatching {
                    val url = call.arguments as String
                    require(url.startsWith("https://")) { "only https links open" }
                    startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url)))
                }
                    .onSuccess { result.success(null) }
                    .onFailure { result.error("openUrl", it.message, null) }
                "share" -> runCatching { share(call.argument<String>("path")!!, call.argument<String>("mime")!!) }
                    .onSuccess { result.success(null) }
                    .onFailure { result.error("share", it.message, null) }
                else -> result.notImplemented()
            }
        }
    }

    /// Stops drawing into the preview's texture and frees it. The viewer may close after this.
    private fun releasePreview() {
        if (viewer != 0L) nativeAttach(viewer, null, 0, 0)
        viewer = 0L
        producer?.release()
        producer = null
    }

    /// Copies an exported video into Movies/CatsLoveCut, an image into Pictures/CatsLoveCut or a sound into
    /// Music/CatsLoveCut, and returns its content URI.
    private fun saveMedia(path: String, name: String, mime: String): String {
        if (Build.VERSION.SDK_INT < 29) return saveFile(path, name, mime)
        // Images and video go to the gallery; anything else (an image sequence ZIP) to Download.
        val (folder, collection) = when {
            mime.startsWith("image/") -> "Pictures/CatsLoveCut" to MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            mime.startsWith("video/") -> "Movies/CatsLoveCut" to MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            mime.startsWith("audio/") -> "Music/CatsLoveCut" to MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            else -> "Download/CatsLoveCut" to MediaStore.Downloads.EXTERNAL_CONTENT_URI
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, folder)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(collection, values) ?: error("the gallery refused the file")
        try {
            contentResolver.openOutputStream(uri)!!.use { out -> File(path).inputStream().use { it.copyTo(out) } }
            contentResolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            contentResolver.delete(uri, null, null)
            throw e
        }
        return uri.toString()
    }

    /// `saveMedia` before Android 10, which has no RELATIVE_PATH: a plain file in the same folder,
    /// then listed in the gallery. Needs WRITE_EXTERNAL_STORAGE (`withWrite`).
    @Suppress("DEPRECATION")
    private fun saveFile(path: String, name: String, mime: String): String {
        val (folder, collection) = when {
            mime.startsWith("image/") -> "Pictures/CatsLoveCut" to MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            mime.startsWith("video/") -> "Movies/CatsLoveCut" to MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            mime.startsWith("audio/") -> "Music/CatsLoveCut" to MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            else -> "Download/CatsLoveCut" to null
        }
        val dir = File(Environment.getExternalStorageDirectory(), folder).apply { mkdirs() }
        // Never over an earlier save: "name (1).mp4", as Android 10 names them itself.
        val asked = File(name)
        val file = generateSequence(0) { it + 1 }
            .map { File(dir, if (it == 0) name else "${asked.nameWithoutExtension} ($it).${asked.extension}") }
            .first { !it.exists() }
        try {
            File(path).copyTo(file)
        } catch (e: Exception) {
            file.delete()
            throw e
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DATA, file.path)
            put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.SIZE, file.length())
        }
        return (collection?.let { contentResolver.insert(it, values) } ?: Uri.fromFile(file)).toString()
    }

    /// A gallery copy of a project's media file for AM, reused while one of the same name and size
    /// is there. Pooled media are named by their content (`media_store.rs`), so equal files share
    /// one copy across projects and exports.
    private fun galleryCopy(path: String, mime: String): String {
        val file = File(path)
        val pooled = file.canonicalFile
        val name = if (Regex("[0-9a-f]{16}-\\d+.*").matches(pooled.name)) pooled.name else "${file.length()}-${file.name}"
        val collection = when {
            mime.startsWith("image/") -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            mime.startsWith("video/") -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            else -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        }
        contentResolver.query(
            collection,
            arrayOf(MediaStore.MediaColumns._ID),
            "${MediaStore.MediaColumns.DISPLAY_NAME} = ? AND ${MediaStore.MediaColumns.SIZE} = ?",
            arrayOf(name, file.length().toString()),
            null,
        )?.use { if (it.moveToFirst()) return android.content.ContentUris.withAppendedId(collection, it.getLong(0)).toString() }
        return saveMedia(path, name, mime)
    }

    /// The frame rate a video file states for its picture track, or null when it states none.
    private fun videoFps(path: String): Double? {
        val x = android.media.MediaExtractor()
        try {
            x.setDataSource(path)
            for (i in 0 until x.trackCount) {
                val f = x.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("video/") != true) continue
                if (!f.containsKey(MediaFormat.KEY_FRAME_RATE)) return null
                return runCatching { f.getInteger(MediaFormat.KEY_FRAME_RATE).toDouble() }
                    .getOrElse { f.getFloat(MediaFormat.KEY_FRAME_RATE).toDouble() }
            }
            return null
        } finally {
            x.release()
        }
    }

    /// Opens the system share sheet for an exported file in cache/export.
    private fun share(path: String, mime: String) {
        val uri = FileProvider.getUriForFile(this, "$packageName.files", File(path))
        val send = Intent(Intent.ACTION_SEND).apply {
            // The URI as data too: AM lists itself for a package only by its .amproj ending.
            setDataAndType(uri, mime)
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(send, null))
    }

    /// Each URI that opens, mapped to a path the renderer can read; the rest are left out.
    private fun openAll(uris: List<String>): Map<String, String> {
        open.forEach { runCatching { ParcelFileDescriptor.adoptFd(it).close() } }
        open.clear()
        return uris.mapNotNull { uri ->
            runCatching { contentResolver.openFileDescriptor(Uri.parse(uri), "r")?.detachFd() }
                .getOrNull()
                ?.let { fd -> open.add(fd); uri to "/proc/self/fd/$fd" }
        }.toMap()
    }

    private fun withPermission(then: () -> Unit) {
        val wanted = if (Build.VERSION.SDK_INT >= 33) {
            arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_AUDIO)
        } else if (Build.VERSION.SDK_INT >= 29) {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE)
        }
        val missing = wanted.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) return then()
        afterPermission = then
        requestPermissions(missing.toTypedArray(), 1)
    }

    /// Before Android 10 saving to the shared folders needs the storage permission.
    private fun withWrite(then: () -> Unit) = if (Build.VERSION.SDK_INT >= 29) then() else withPermission(then)

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        // Denied media simply fail to open; the renderer then lists them as not drawn.
        afterPermission?.invoke()
        afterPermission = null
    }

    /** The add popup's mini browser (gLa/kU0, gLa/V4u): photos and videos, or sounds, newest first. */
    private fun listMedia(audio: Boolean): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        val (base, kinds) = if (audio) {
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI to null
        } else {
            MediaStore.Files.getContentUri("external") to listOf(
                MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE,
                MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO,
            )
        }
        // The audio table has no media_type column (MediaStore refuses unknown columns), and before
        // Android 10 none of a picture's columns either.
        val picture = !audio || Build.VERSION.SDK_INT >= 29
        val cols = listOfNotNull(
            MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.MIME_TYPE, "duration",
            if (audio) null else MediaStore.Files.FileColumns.MEDIA_TYPE,
            if (picture) MediaStore.MediaColumns.WIDTH else null,
            if (picture) MediaStore.MediaColumns.HEIGHT else null,
            if (picture) MediaStore.MediaColumns.ORIENTATION else null,
        ).toTypedArray()
        val where = kinds?.let { "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (${it.joinToString()})" }
        contentResolver.query(base, cols, where, null, "${MediaStore.MediaColumns.DATE_MODIFIED} DESC")?.use { c ->
            fun int(column: String) = c.getColumnIndex(column).takeIf { it >= 0 }?.let { c.getInt(it) } ?: 0
            while (c.moveToNext() && out.size < 300) {
                val id = c.getLong(0)
                val type = int(MediaStore.Files.FileColumns.MEDIA_TYPE)
                val uri = when {
                    audio -> android.content.ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id)
                    type == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO ->
                        android.content.ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id)
                    else -> android.content.ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
                }
                // A turned picture's stored size may or may not be swapped: sent as unknown, so
                // the app measures it.
                val known = int(MediaStore.MediaColumns.ORIENTATION) % 180 == 0
                out.add(mapOf(
                    "uri" to uri.toString(), "name" to (c.getString(1) ?: "media"), "mime" to c.getString(2),
                    "width" to (if (known) int(MediaStore.MediaColumns.WIDTH) else 0),
                    "height" to (if (known) int(MediaStore.MediaColumns.HEIGHT) else 0),
                    "duration" to c.getLong(3),
                ))
            }
        }
        return out
    }

    /** A JPEG thumbnail of a MediaStore item, or null when the phone gives none. */
    @Suppress("DEPRECATION")
    private fun thumb(uri: String, size: Int): ByteArray? {
        val item = Uri.parse(uri)
        val bmp = if (Build.VERSION.SDK_INT >= 29) {
            contentResolver.loadThumbnail(item, Size(size, size), null)
        } else {
            val id = android.content.ContentUris.parseId(item)
            if (uri.startsWith(MediaStore.Video.Media.EXTERNAL_CONTENT_URI.toString())) {
                MediaStore.Video.Thumbnails.getThumbnail(contentResolver, id, MediaStore.Video.Thumbnails.MINI_KIND, null)
            } else {
                MediaStore.Images.Thumbnails.getThumbnail(contentResolver, id, MediaStore.Images.Thumbnails.MINI_KIND, null)
            }
        } ?: return null
        return ByteArrayOutputStream().also { bmp.compress(Bitmap.CompressFormat.JPEG, 80, it) }.toByteArray()
    }

    /** AM's About table (AboutActivity): the values CatsLoveCut can read the same way. */
    private fun about(): Map<String, Any> {
        val p = packageManager.getPackageInfo(packageName, 0)
        @Suppress("DEPRECATION")
        val code = if (Build.VERSION.SDK_INT >= 28) p.longVersionCode else p.versionCode.toLong()
        val mem = ActivityManager.MemoryInfo().also {
            (getSystemService(ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(it)
        }
        val fs = StatFs(filesDir.path)
        return mapOf(
            "version" to "${p.versionName} (${String.format("%04d", code)})",
            "device" to "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL} (${Build.PRODUCT})",
            "system" to "Android ${Build.VERSION.RELEASE}",
            "ramFree" to mem.availMem, "ramTotal" to mem.totalMem,
            "storageFree" to fs.availableBytes, "storageTotal" to fs.totalBytes,
        )
    }
}
