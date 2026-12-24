package app.m3uloader.source

import app.m3uloader.data.Http
import app.m3uloader.model.RawChannel
import app.m3uloader.model.SourceConfig
import app.m3uloader.parse.M3uParser
import org.json.JSONException
import org.json.JSONObject
import java.io.Reader
import java.net.URLEncoder

/**
 * A login on a playlist server: address, user name and password. Reads the channel list from the
 * server's player_api.php, for servers that give no M3U address. Only live channels are read.
 */
object ServerLogin {
    /** Large services list more than the 50,000 a playlist may have. */
    private const val MAX_CHANNELS = 100_000
    private const val MAX_BYTES = 64L * 1024 * 1024

    fun load(cfg: SourceConfig, open: (String) -> Reader = ::http): ProviderResult {
        val base = baseUrl(cfg.url)
        if (!M3uParser.isHttp(base)) throw Http.HttpError("The address must start with http:// or https://")
        try {
            val api = "$base/player_api.php?${login(cfg)}"
            val format = streamFormat(open(api).use { it.readText() })
            val groups = HashMap<String, String>()
            open("$api&action=get_live_categories").use { r ->
                objects(r) { o -> text(o, "category_id")?.let { id -> text(o, "category_name")?.let { groups[id] = it } } }
            }
            val channels = ArrayList<RawChannel>()
            var skipped = 0
            open("$api&action=get_live_streams").use { r ->
                objects(r) { o ->
                    val id = text(o, "stream_id")
                    if (id == null || channels.size >= MAX_CHANNELS) { skipped++; return@objects }
                    channels += RawChannel(
                        sourceId = cfg.id,
                        sourceName = cfg.name,
                        name = text(o, "name") ?: id,
                        number = text(o, "num"),
                        tvgId = text(o, "epg_channel_id"),
                        logo = text(o, "stream_icon")?.takeIf { M3uParser.isHttp(it) },
                        group = text(o, "category_id")?.let { groups[it] },
                        url = "$base/live/${encode(cfg.username)}/${encode(cfg.password)}/${encode(id)}.$format",
                        uid = id,
                    )
                }
            }
            if (channels.isEmpty()) throw Http.HttpError("This account has no live channels")
            val epg = if (cfg.useHeaderEpg) listOf("$base/xmltv.php?${login(cfg)}") else emptyList()
            return ProviderResult(channels, epg, skipped)
        } catch (e: JSONException) {
            throw Http.HttpError("That address did not answer like a playlist server")
        }
    }

    /** The server's address alone, also when a whole get.php or player_api.php link was typed. */
    fun baseUrl(typed: String): String =
        typed.trim().substringBefore('?').removeSuffix("/get.php").removeSuffix("/player_api.php").trimEnd('/')

    /** Checks the account and picks MPEG-TS when the server offers it (one connection per channel), else HLS. */
    internal fun streamFormat(json: String): String {
        val user = JSONObject(json).optJSONObject("user_info") ?: throw Http.HttpError("That address did not answer like a playlist server")
        if (user.optInt("auth", 0) != 1) throw Http.HttpError("The server refused the user name or password")
        val status = text(user, "status")
        if (status != null && !status.equals("Active", true)) throw Http.HttpError("The server says this account is $status")
        val formats = user.optJSONArray("allowed_output_formats") ?: return "ts"
        val list = List(formats.length()) { formats.optString(it) }
        return if (list.isEmpty() || "ts" in list || "m3u8" !in list) "ts" else "m3u8"
    }

    /**
     * Hands over the objects inside the outer array (or the outer object, as some servers send one),
     * one at a time: a list of tens of thousands of channels never sits in memory whole.
     */
    internal fun objects(reader: Reader, each: (JSONObject) -> Unit) {
        val item = StringBuilder()
        val buffer = CharArray(16 * 1024)
        var depth = 0
        var quoted = false
        var escaped = false
        var started = false
        while (true) {
            val n = reader.read(buffer)
            if (n < 0) break
            for (i in 0 until n) {
                val c = buffer[i]
                if (!started) {
                    if (c == '[' || c == '{') { started = true; depth = 1 }
                    else if (!c.isWhitespace() && c != '\uFEFF') throw JSONException("Not a list")
                    continue
                }
                val inside = item.isNotEmpty()
                if (inside) item.append(c)
                if (quoted) {
                    if (escaped) escaped = false else if (c == '\\') escaped = true else if (c == '"') quoted = false
                    continue
                }
                when (c) {
                    '"' -> quoted = true
                    '{', '[' -> { if (!inside && depth == 1 && c == '{') item.append(c); depth++ }
                    '}', ']' -> {
                        depth--
                        if (depth == 1 && item.isNotEmpty()) { each(JSONObject(item.toString())); item.setLength(0) }
                    }
                }
            }
        }
        if (!started || depth != 0) throw JSONException("The list was cut short")
    }

    /** A value as text whether the server sent a string or a number; null when missing or empty. */
    private fun text(o: JSONObject, key: String): String? =
        if (o.isNull(key)) null else o.optString(key).trim().takeIf { it.isNotEmpty() }

    private fun login(cfg: SourceConfig) = "username=${encode(cfg.username)}&password=${encode(cfg.password)}"
    private fun encode(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")

    private fun http(url: String): Reader =
        try { Http.open(url, MAX_BYTES).bufferedReader(Charsets.UTF_8) } catch (e: Exception) { throw Http.friendly(e) }
}
