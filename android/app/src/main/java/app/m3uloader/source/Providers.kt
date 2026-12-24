package app.m3uloader.source

import app.m3uloader.data.Http
import app.m3uloader.model.RawChannel
import app.m3uloader.model.SourceConfig
import app.m3uloader.model.SourceType
import app.m3uloader.parse.M3uParser
import java.io.IOException

/** What one source gives a refresh: its streams and the guides it names. */
data class ProviderResult(val channels: List<RawChannel>, val epgUrls: List<String>, val skipped: Int = 0)

/** Blocking; the refresh calls it off the main thread. Throws an IOException with a message for the owner. */
fun interface Provider {
    fun load(cfg: SourceConfig): ProviderResult
}

object Providers {
    private const val PLAYLIST_MAX = 64L * 1024 * 1024

    fun forType(t: SourceType): Provider = when (t) {
        SourceType.SERVER -> Provider { ServerLogin.load(it) }
        SourceType.M3U -> Provider(::m3u)
        SourceType.XMLTV -> Provider { ProviderResult(emptyList(), listOf(it.url)) }
        SourceType.HDHOMERUN -> Provider { HdHomeRun.load(it) }
        SourceType.APPS -> Provider { ProviderResult(emptyList(), emptyList()) }
    }

    private fun m3u(cfg: SourceConfig): ProviderResult {
        val r = readPlaylist(cfg.url, cfg)
        val epg = buildList {
            if (cfg.epgUrl.isNotBlank()) add(cfg.epgUrl.trim())
            if (cfg.useHeaderEpg) addAll(r.epgUrls)
        }.distinct()
        return ProviderResult(r.channels, epg, r.skipped)
    }

    private fun readPlaylist(url: String, cfg: SourceConfig): M3uParser.Result {
        if (!M3uParser.isHttp(url.trim())) throw IOException("The address must start with http:// or https://")
        val r = try {
            Http.open(url.trim(), PLAYLIST_MAX).bufferedReader(Charsets.UTF_8).use { M3uParser.parse(it, cfg.id, cfg.name) }
        } catch (e: Exception) { throw Http.friendly(e) }
        if (!r.isPlaylist) throw IOException("That address did not return an M3U playlist")
        return r
    }
}
