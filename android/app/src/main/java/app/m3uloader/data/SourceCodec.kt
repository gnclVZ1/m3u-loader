package app.m3uloader.data

import app.m3uloader.model.SourceConfig
import app.m3uloader.model.SourceType
import org.json.JSONArray
import org.json.JSONObject

/** Source settings as JSON, the form that is encrypted into the database. */
object SourceCodec {
    fun toJson(s: SourceConfig): String = JSONObject()
        .put("name", s.name).put("url", s.url).put("epgUrl", s.epgUrl)
        .put("useHeaderEpg", s.useHeaderEpg).put("transcode", s.transcode)
        .put("username", s.username).put("password", s.password)
        .put("packages", JSONArray(s.packages))
        .toString()

    fun fromJson(id: Long, type: SourceType, enabled: Boolean, json: String): SourceConfig {
        val o = JSONObject(json)
        val pk = o.optJSONArray("packages")
        return SourceConfig(
            id = id, type = type, enabled = enabled,
            name = o.optString("name"), url = o.optString("url"), epgUrl = o.optString("epgUrl"),
            useHeaderEpg = o.optBoolean("useHeaderEpg", true),
            transcode = o.optBoolean("transcode", false),
            username = o.optString("username"), password = o.optString("password"),
            packages = if (pk == null) emptyList() else List(pk.length()) { pk.optString(it) }.filter { it.isNotEmpty() },
        )
    }
}
