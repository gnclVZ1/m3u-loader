package app.m3uloader

import app.m3uloader.data.Http
import app.m3uloader.data.SourceCodec
import app.m3uloader.model.SourceConfig
import app.m3uloader.model.SourceType
import app.m3uloader.source.ServerLogin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.IOException
import java.io.StringReader

class ServerLoginTest {
    private val cfg = SourceConfig(id = 5, type = SourceType.SERVER, name = "Server", url = "http://tv.example:8080/", username = "me", password = "p w/1")
    private val ok = """{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8","ts"]},"server_info":{}}"""

    private fun load(account: String = ok, categories: String = "[]", streams: String = "[]", c: SourceConfig = cfg) = ServerLogin.load(c) { url ->
        StringReader(when { "get_live_categories" in url -> categories; "get_live_streams" in url -> streams; else -> account })
    }

    @Test fun readsChannelsWithGroupsAndGuide() {
        val r = load(
            categories = """[{"category_id":"7","category_name":"News \"24h\" {PT}"}]""",
            streams = """[{"num":1,"name":"One","stream_id":101,"stream_icon":"http://x/1.png","epg_channel_id":"one.pt","category_id":"7","category_ids":[7]},
                {"num":"2","name":"Tw\u00f3 ]}","stream_id":"102","stream_icon":"","epg_channel_id":null,"category_id":null},{"name":"no id"}]""",
        )
        assertEquals(1, r.skipped)
        assertEquals(listOf("One", "Twó ]}"), r.channels.map { it.name })
        val one = r.channels[0]
        assertEquals("News \"24h\" {PT}", one.group); assertEquals("1", one.number); assertEquals("one.pt", one.tvgId)
        assertEquals("http://tv.example:8080/live/me/p%20w%2F1/101.ts", one.url)
        assertEquals(listOf(null, null, null), r.channels[1].let { listOf(it.logo, it.tvgId, it.group) })
        assertEquals(listOf("http://tv.example:8080/xmltv.php?username=me&password=p%20w%2F1"), r.epgUrls)
        assertEquals(emptyList<String>(), load(streams = """[{"stream_id":1}]""", c = cfg.copy(useHeaderEpg = false)).epgUrls)
    }

    @Test fun acceptsAMapOfStreamsAndHlsOnly() {
        val r = load(account = ok.replace(""""m3u8","ts"""", """"m3u8""""), streams = """{"1":{"stream_id":1,"name":"A"},"2":{"stream_id":2,"name":"B"}}""")
        assertEquals(listOf("A", "B"), r.channels.map { it.name })
        assertEquals("http://tv.example:8080/live/me/p%20w%2F1/1.m3u8", r.channels[0].url)
    }

    @Test fun saysWhatIsWrong() {
        fun message(account: String = ok, streams: String = "[]") = Http.friendly(assertThrows(IOException::class.java) { load(account, streams = streams) }).message
        assertEquals("The server refused the user name or password", message("""{"user_info":{"auth":0}}"""))
        assertEquals("The server says this account is Expired", message(ok.replace("Active", "Expired")))
        assertEquals("That address did not answer like a playlist server", message("<html>"))
        assertEquals("That address did not answer like a playlist server", message(streams = """[{"stream_id":1},"""))
        assertEquals("This account has no live channels", message())
    }

    @Test fun baseUrlDropsAPastedLink() {
        assertEquals("http://h:80", ServerLogin.baseUrl(" http://h:80/get.php?username=a&password=b "))
        assertEquals("http://h/x", ServerLogin.baseUrl("http://h/x/"))
    }

    @Test fun loginSurvivesStorage() = assertEquals(cfg, SourceCodec.fromJson(5, SourceType.SERVER, true, SourceCodec.toJson(cfg)))
}
