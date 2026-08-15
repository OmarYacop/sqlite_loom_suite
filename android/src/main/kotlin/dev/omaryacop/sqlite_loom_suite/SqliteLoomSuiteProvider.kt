package dev.omaryacop.sqlite_loom_suite

import android.content.ContentProvider
import android.content.ContentValues
import android.content.pm.PackageManager
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.os.Process
import java.io.File
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Signature-checked, operation-scoped broker for an Android suite host.
 *
 * The host app must declare this provider with a signature permission. The
 * database journal remains authoritative; provider notifications are wake hints.
 */
class SqliteLoomSuiteProvider : ContentProvider() {
    private lateinit var providerAuthority: String

    override fun attachInfo(context: android.content.Context?, info: ProviderInfo?) {
        providerAuthority = info?.authority ?: ""
        super.attachInfo(context, info)
    }

    override fun onCreate(): Boolean = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        enforceSameSigner()
        val input = extras ?: throw IllegalArgumentException("Missing broker arguments")
        val suiteId = input.getString("suiteId")?.takeIf(SuiteBrokerContract::isValidSuiteId)
            ?: throw IllegalArgumentException("Invalid suiteId")
        val db = openSuiteDatabase(suiteId)
        try {
            return when (method) {
                "handshake" -> handshake(db, input)
                "health" -> health(db)
                "valueRead" -> valueRead(db, input)
                "valueList" -> valueList(db, input)
                "valueWrite" -> valueWrite(db, input)
                "valueDelete" -> valueDelete(db, input)
                "eventPublish" -> eventPublish(db, input)
                "eventRead" -> eventRead(db, input)
                "eventAcknowledge" -> eventAcknowledge(db, input)
                "eventCleanup" -> eventCleanup(db, input)
                "appRegister" -> appRegister(db, input)
                "appList" -> appList(db, input)
                "appRemoveStale" -> appRemoveStale(db, input)
                "leaseAcquire" -> leaseAcquire(db, input)
                "leaseRenew" -> leaseRenew(db, input)
                "leaseRelease" -> leaseRelease(db, input)
                else -> throw IllegalArgumentException("Unknown suite broker operation")
            }
        } catch (error: SQLiteException) {
            throw IllegalStateException("Suite storage is unavailable or busy", error)
        } finally {
            db.close()
        }
    }

    private fun enforceSameSigner() {
        val appContext = context ?: throw IllegalStateException("Provider is detached")
        val callingUid = Binder.getCallingUid()
        val hostUid = Process.myUid()
        val signatureResult = appContext.packageManager.checkSignatures(callingUid, hostUid)
        if (!SuiteBrokerContract.isAuthorized(callingUid, hostUid, signatureResult)) {
            throw SecurityException("Suite caller is not signed by the host publisher")
        }
    }

    private fun openSuiteDatabase(suiteId: String): SQLiteDatabase {
        val appContext = context ?: throw IllegalStateException("Provider is detached")
        val root = appContext.getDatabasePath("sqlite_loom_suite").canonicalFile
        val file = File(root, "$suiteId.sqlite3").canonicalFile
        if (!file.path.startsWith(root.path + File.separator) || !file.isFile) {
            throw IllegalStateException("Suite host has not initialized this database")
        }
        return SQLiteDatabase.openDatabase(
            file.path,
            null,
            SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.ENABLE_WRITE_AHEAD_LOGGING,
        ).apply {
            setForeignKeyConstraintsEnabled(true)
            execSQL("PRAGMA busy_timeout = 5000")
        }
    }

    private fun handshake(db: SQLiteDatabase, input: Bundle): Bundle {
        db.rawQuery(
            "SELECT schema_version, protocol_version FROM suite_metadata LIMIT 1",
            null,
        ).use { cursor ->
            if (!cursor.moveToFirst()) throw IllegalStateException("Suite metadata is missing")
            val schema = cursor.getInt(0)
            val protocol = cursor.getInt(1)
            val minimum = input.getInt("protocolMin")
            val maximum = input.getInt("protocolMax")
            return Bundle().apply {
                putInt("schemaVersion", schema)
                putInt("protocolVersion", protocol)
                putBoolean("compatible", protocol in minimum..maximum && schema <= 3)
            }
        }
    }

    private fun health(db: SQLiteDatabase): Bundle = Bundle().apply {
        db.rawQuery("PRAGMA quick_check", null).use { cursor ->
            putBoolean("healthy", cursor.moveToFirst() && cursor.getString(0) == "ok")
        }
    }

    private fun valueRead(db: SQLiteDatabase, input: Bundle): Bundle {
        val namespace = required(input, "namespace")
        val key = required(input, "key")
        db.query(
            "suite_values",
            null,
            "namespace = ? AND value_key = ? AND (expires_at IS NULL OR expires_at > ?)",
            arrayOf(namespace, key, now()),
            null,
            null,
            null,
            "1",
        ).use { cursor ->
            return Bundle().apply {
                if (cursor.moveToFirst()) putBundle("value", valueBundle(cursor))
            }
        }
    }

    private fun valueList(db: SQLiteDatabase, input: Bundle): Bundle {
        val namespace = required(input, "namespace")
        db.query(
            "suite_values",
            null,
            "namespace = ? AND (expires_at IS NULL OR expires_at > ?)",
            arrayOf(namespace, now()),
            null,
            null,
            "value_key ASC",
        ).use { cursor ->
            return Bundle().apply { putParcelableArrayList("values", cursorBundles(cursor, ::valueBundle)) }
        }
    }

    private fun valueWrite(db: SQLiteDatabase, input: Bundle): Bundle {
        val namespace = required(input, "namespace")
        val key = required(input, "key")
        val valueJson = required(input, "valueJson")
        val byteSize = valueJson.toByteArray(Charsets.UTF_8).size
        if (byteSize > MAX_VALUE_BYTES) throw IllegalArgumentException("Value payload is too large")
        val expected = nullableLong(input, "ifRevision")
        var row: Bundle? = null
        var applied = false
        db.beginTransaction()
        try {
            val current = db.rawQuery(
                "SELECT revision FROM suite_values WHERE namespace = ? AND value_key = ?",
                arrayOf(namespace, key),
            ).use { if (it.moveToFirst()) it.getLong(0) else null }
            if (expected == null || expected == current) {
                val currentSize = db.rawQuery(
                    "SELECT byte_size FROM suite_values WHERE namespace = ? AND value_key = ?",
                    arrayOf(namespace, key),
                ).use { if (it.moveToFirst()) it.getLong(0) else 0L }
                val namespaceSize = db.rawQuery(
                    "SELECT COALESCE(SUM(byte_size), 0) FROM suite_values WHERE namespace = ?",
                    arrayOf(namespace),
                ).use { it.moveToFirst(); it.getLong(0) }
                if (namespaceSize - currentSize + byteSize > MAX_NAMESPACE_BYTES) {
                    throw IllegalArgumentException("Namespace payload is too large")
                }
                val revision = nextRevision(db)
                val values = ContentValues().apply {
                    put("namespace", namespace)
                    put("value_key", key)
                    put("value_json", valueJson)
                    put("byte_size", byteSize)
                    put("revision", revision)
                    put("updated_at", now())
                    put("expires_at", input.getString("expiresAt"))
                }
                db.insertWithOnConflict(
                    "suite_values",
                    null,
                    values,
                    SQLiteDatabase.CONFLICT_REPLACE,
                )
                row = valueRead(db, Bundle(input).apply {
                    putString("namespace", namespace)
                    putString("key", key)
                }).getBundle("value")
                applied = true
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
        notifyChanged()
        return Bundle().apply {
            putBoolean("applied", applied)
            if (row != null) putBundle("value", row)
        }
    }

    private fun valueDelete(db: SQLiteDatabase, input: Bundle): Bundle {
        val where = StringBuilder("namespace = ? AND value_key = ?")
        val args = mutableListOf(required(input, "namespace"), required(input, "key"))
        nullableLong(input, "ifRevision")?.let {
            where.append(" AND revision = ?")
            args.add(it.toString())
        }
        val count = db.delete("suite_values", where.toString(), args.toTypedArray())
        if (count > 0) {
            nextRevision(db)
            notifyChanged()
        }
        return Bundle().apply { putBoolean("deleted", count > 0) }
    }

    private fun eventPublish(db: SQLiteDatabase, input: Bundle): Bundle {
        val dedup = input.getString("deduplicationKey")
        if (dedup != null) {
            db.query(
                "suite_events",
                null,
                "deduplication_key = ?",
                arrayOf(dedup),
                null,
                null,
                null,
                "1",
            ).use { cursor ->
                if (cursor.moveToFirst()) {
                    return Bundle().apply { putBundle("event", eventBundle(db, cursor)) }
                }
            }
        }
        val created = now()
        val payloadJson = required(input, "payloadJson")
        val payloadBytes = payloadJson.toByteArray(Charsets.UTF_8).size
        if (payloadBytes > MAX_EVENT_BYTES) throw IllegalArgumentException("Event payload is too large")
        val ttl = nullableLong(input, "ttlMilliseconds")
        val values = ContentValues().apply {
            put("event_id", token())
            put("event_type", required(input, "type"))
            put("payload_json", payloadJson)
            put("byte_size", payloadBytes)
            put("broadcast", if (input.getBoolean("broadcast")) 1 else 0)
            put("created_at", created)
            put("expires_at", ttl?.let { timestamp(System.currentTimeMillis() + it) })
            put("deduplication_key", dedup)
        }
        val sequence = db.insertOrThrow("suite_events", null, values)
        for (app in input.getStringArrayList("targetApps") ?: arrayListOf()) {
            db.insertOrThrow("suite_event_targets", null, ContentValues().apply {
                put("event_sequence", sequence)
                put("app_id", app)
            })
        }
        notifyChanged()
        db.query("suite_events", null, "sequence = ?", arrayOf(sequence.toString()), null, null, null)
            .use { cursor ->
                cursor.moveToFirst()
                return Bundle().apply { putBundle("event", eventBundle(db, cursor)) }
            }
    }

    private fun eventRead(db: SQLiteDatabase, input: Bundle): Bundle {
        val appId = required(input, "appId")
        val rows = db.rawQuery(
            """
SELECT DISTINCT e.* FROM suite_events e
LEFT JOIN suite_event_targets t ON t.event_sequence = e.sequence
LEFT JOIN suite_event_acks a ON a.event_sequence = e.sequence AND a.app_id = ?
WHERE e.sequence > ? AND (e.expires_at IS NULL OR e.expires_at > ?)
AND (e.broadcast = 1 OR t.app_id = ?) AND (? = 1 OR a.event_sequence IS NULL)
ORDER BY e.sequence ASC LIMIT ?
""".trimIndent(),
            arrayOf(
                appId,
                input.getLong("after").toString(),
                now(),
                appId,
                if (input.getBoolean("includeAcknowledged")) "1" else "0",
                input.getInt("limit").coerceIn(1, 1000).toString(),
            ),
        )
        rows.use { cursor ->
            return Bundle().apply {
                putParcelableArrayList("events", cursorBundles(cursor) { eventBundle(db, it) })
            }
        }
    }

    private fun eventAcknowledge(db: SQLiteDatabase, input: Bundle): Bundle {
        db.insertWithOnConflict("suite_event_acks", null, ContentValues().apply {
            put("event_sequence", input.getLong("sequence"))
            put("app_id", required(input, "appId"))
            put("acknowledged_at", now())
        }, SQLiteDatabase.CONFLICT_IGNORE)
        notifyChanged()
        return Bundle.EMPTY
    }

    private fun eventCleanup(db: SQLiteDatabase, input: Bundle): Bundle {
        val cutoff = timestamp(System.currentTimeMillis() - input.getLong("retainMilliseconds"))
        val count = db.delete(
            "suite_events",
            "(expires_at IS NOT NULL AND expires_at <= ?) OR " +
                "(created_at <= ? AND EXISTS (SELECT 1 FROM suite_event_acks a " +
                "WHERE a.event_sequence = suite_events.sequence))",
            arrayOf(now(), cutoff),
        )
        if (count > 0) notifyChanged()
        return Bundle().apply { putInt("count", count) }
    }

    private fun appRegister(db: SQLiteDatabase, input: Bundle): Bundle {
        val row = ContentValues().apply {
            put("app_id", required(input, "appId"))
            put("name", required(input, "name"))
            put("version", required(input, "version"))
            put("protocol_min", input.getInt("protocolMin"))
            put("protocol_max", input.getInt("protocolMax"))
            put("capabilities_json", required(input, "capabilitiesJson"))
            put("metadata_json", required(input, "metadataJson"))
            put("last_seen_at", now())
        }
        db.insertWithOnConflict("suite_apps", null, row, SQLiteDatabase.CONFLICT_REPLACE)
        notifyChanged()
        db.query("suite_apps", null, "app_id = ?", arrayOf(required(input, "appId")), null, null, null)
            .use { cursor ->
                cursor.moveToFirst()
                return Bundle().apply { putBundle("app", appBundle(cursor)) }
            }
    }

    private fun appList(db: SQLiteDatabase, input: Bundle): Bundle {
        val seen = nullableLong(input, "seenWithinMilliseconds")
        val cursor = if (seen == null) {
            db.query("suite_apps", null, null, null, null, null, "app_id ASC")
        } else {
            db.query(
                "suite_apps",
                null,
                "last_seen_at > ?",
                arrayOf(timestamp(System.currentTimeMillis() - seen)),
                null,
                null,
                "app_id ASC",
            )
        }
        cursor.use {
            return Bundle().apply { putParcelableArrayList("apps", cursorBundles(it, ::appBundle)) }
        }
    }

    private fun appRemoveStale(db: SQLiteDatabase, input: Bundle): Bundle {
        val count = db.delete(
            "suite_apps",
            "last_seen_at <= ?",
            arrayOf(timestamp(System.currentTimeMillis() - input.getLong("ageMilliseconds"))),
        )
        if (count > 0) notifyChanged()
        return Bundle().apply { putInt("count", count) }
    }

    private fun leaseAcquire(db: SQLiteDatabase, input: Bundle): Bundle {
        val name = required(input, "name")
        val current = now()
        db.delete("suite_leases", "lease_name = ? AND expires_at <= ?", arrayOf(name, current))
        val owner = required(input, "owner")
        val leaseToken = token()
        val expires = timestamp(System.currentTimeMillis() + input.getLong("durationMilliseconds"))
        val inserted = db.insertWithOnConflict("suite_leases", null, ContentValues().apply {
            put("lease_name", name)
            put("owner", owner)
            put("token", leaseToken)
            put("expires_at", expires)
            put("updated_at", current)
        }, SQLiteDatabase.CONFLICT_IGNORE)
        return Bundle().apply {
            if (inserted != -1L) putBundle("lease", leaseBundle(name, owner, leaseToken, expires))
        }
    }

    private fun leaseRenew(db: SQLiteDatabase, input: Bundle): Bundle {
        val expires = timestamp(System.currentTimeMillis() + input.getLong("durationMilliseconds"))
        val count = db.update("suite_leases", ContentValues().apply {
            put("expires_at", expires)
            put("updated_at", now())
        }, "lease_name = ? AND token = ? AND expires_at > ?", arrayOf(
            required(input, "name"), required(input, "token"), now(),
        ))
        if (count == 0) throw IllegalStateException("Lease is missing or expired")
        return Bundle().apply {
            putBundle("lease", leaseBundle(
                required(input, "name"), required(input, "owner"), required(input, "token"), expires,
            ))
        }
    }

    private fun leaseRelease(db: SQLiteDatabase, input: Bundle): Bundle {
        val count = db.delete(
            "suite_leases",
            "lease_name = ? AND token = ?",
            arrayOf(required(input, "name"), required(input, "token")),
        )
        return Bundle().apply { putBoolean("released", count > 0) }
    }

    private fun valueBundle(cursor: Cursor): Bundle = Bundle().apply {
        putString("namespace", cursor.string("namespace"))
        putString("key", cursor.string("value_key"))
        putString("valueJson", cursor.string("value_json"))
        putLong("revision", cursor.long("revision"))
        putString("updatedAt", cursor.string("updated_at"))
        putNullableString("expiresAt", cursor.nullableString("expires_at"))
    }

    private fun eventBundle(db: SQLiteDatabase, cursor: Cursor): Bundle = Bundle().apply {
        val sequence = cursor.long("sequence")
        putString("id", cursor.string("event_id"))
        putLong("sequence", sequence)
        putString("type", cursor.string("event_type"))
        putString("payloadJson", cursor.string("payload_json"))
        putBoolean("broadcast", cursor.long("broadcast") == 1L)
        putString("createdAt", cursor.string("created_at"))
        putNullableString("expiresAt", cursor.nullableString("expires_at"))
        putNullableString("deduplicationKey", cursor.nullableString("deduplication_key"))
        val targets = arrayListOf<String>()
        db.query(
            "suite_event_targets", arrayOf("app_id"), "event_sequence = ?",
            arrayOf(sequence.toString()), null, null, "app_id ASC",
        ).use { rows -> while (rows.moveToNext()) targets.add(rows.getString(0)) }
        putStringArrayList("targetApps", targets)
    }

    private fun appBundle(cursor: Cursor): Bundle = Bundle().apply {
        putString("appId", cursor.string("app_id"))
        putString("name", cursor.string("name"))
        putString("version", cursor.string("version"))
        putInt("protocolMin", cursor.long("protocol_min").toInt())
        putInt("protocolMax", cursor.long("protocol_max").toInt())
        putString("capabilitiesJson", cursor.string("capabilities_json"))
        putString("metadataJson", cursor.string("metadata_json"))
        putString("lastSeenAt", cursor.string("last_seen_at"))
    }

    private fun leaseBundle(name: String, owner: String, token: String, expires: String) =
        Bundle().apply {
            putString("name", name)
            putString("owner", owner)
            putString("token", token)
            putString("expiresAt", expires)
        }

    private fun nextRevision(db: SQLiteDatabase): Long {
        db.execSQL("UPDATE suite_metadata SET revision = revision + 1")
        return db.rawQuery("SELECT revision FROM suite_metadata LIMIT 1", null).use {
            it.moveToFirst()
            it.getLong(0)
        }
    }

    private fun notifyChanged() {
        context?.contentResolver?.notifyChange(Uri.parse("content://$providerAuthority/changes"), null)
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = throw UnsupportedOperationException("Use the operation-scoped call contract")

    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException("Use the operation-scoped call contract")
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Use the operation-scoped call contract")
    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("Use the operation-scoped call contract")

    private fun required(bundle: Bundle, key: String): String =
        bundle.getString(key)?.takeIf { it.isNotEmpty() }
            ?: throw IllegalArgumentException("Missing $key")

    private fun nullableLong(bundle: Bundle, key: String): Long? =
        bundle.getLong(key, Long.MIN_VALUE).takeUnless { it == Long.MIN_VALUE }

    private fun Cursor.string(name: String): String = getString(getColumnIndexOrThrow(name))
    private fun Cursor.long(name: String): Long = getLong(getColumnIndexOrThrow(name))
    private fun Cursor.nullableString(name: String): String? {
        val index = getColumnIndexOrThrow(name)
        return if (isNull(index)) null else getString(index)
    }

    private fun Bundle.putNullableString(key: String, value: String?) {
        if (value != null) putString(key, value)
    }

    private fun cursorBundles(cursor: Cursor, mapper: (Cursor) -> Bundle): ArrayList<Bundle> {
        val rows = arrayListOf<Bundle>()
        while (cursor.moveToNext()) rows.add(mapper(cursor))
        return rows
    }

    private fun now(): String = timestamp(System.currentTimeMillis())
    private fun timestamp(milliseconds: Long): String = ISO_FORMAT.get()!!.format(Date(milliseconds))
    private fun token(): String {
        val bytes = ByteArray(24)
        RANDOM.nextBytes(bytes)
        return android.util.Base64.encodeToString(
            bytes,
            android.util.Base64.URL_SAFE or android.util.Base64.NO_PADDING or android.util.Base64.NO_WRAP,
        )
    }

    companion object {
        private val RANDOM = SecureRandom()
        private const val MAX_VALUE_BYTES = 256 * 1024
        private const val MAX_NAMESPACE_BYTES = 4 * 1024 * 1024
        private const val MAX_EVENT_BYTES = 256 * 1024
        private val ISO_FORMAT = ThreadLocal.withInitial {
            SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }
        }
    }
}

internal object SuiteBrokerContract {
    private val id = Regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,199}$")

    fun isValidSuiteId(value: String): Boolean = id.matches(value)

    fun isAuthorized(callingUid: Int, hostUid: Int, signatureResult: Int): Boolean =
        callingUid == hostUid || signatureResult == PackageManager.SIGNATURE_MATCH
}
