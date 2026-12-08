package icu.moyubooks.tavern.portrait

import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class PortraitMediaCacheTest {
    @get:Rule val temporary = TemporaryFolder()
    private lateinit var server: MockWebServer
    private lateinit var cache: PortraitMediaCache

    @Before fun setup() {
        server = MockWebServer()
        server.start()
        cache = PortraitMediaCache(temporary.root)
    }

    @After fun cleanup() {
        cache.close()
        server.shutdown()
    }

    @Test fun imageSurvivesRestartAndWorksOffline() {
        server.enqueue(MockResponse().setBody("image-content"))
        val url = server.url("/portrait.webp").toString()
        assertEquals("image-content", cache.imageBytes(url).decodeToString())
        cache.close()
        cache = PortraitMediaCache(temporary.root)
        server.shutdown()
        assertEquals("image-content", cache.imageBytes(url).decodeToString())
        assertEquals(1, server.requestCount)
    }

    @Test fun videoAndLive2dResourcesAreReused() {
        server.enqueue(MockResponse().setBody("video-content"))
        val url = server.url("/loop.mp4").toString()
        val first = cache.videoFile(url)
        assertEquals("video-content", first.readText())
        first.delete()
        val second = cache.videoFile(url)
        assertEquals("video-content", second.readText())
        second.delete()
        for (path in listOf("model.model3.json", "model.moc3", "texture.png", "runtime.js")) {
            server.enqueue(MockResponse().setBody(path))
            val resource = server.url("/live2d/$path").toString()
            repeat(2) { cache.open(resource).use { assertEquals(path, it.body!!.string()) } }
        }
        assertEquals(5, server.requestCount)
        assertTrue(temporary.root.resolve("playback").listFiles()!!.isEmpty())
    }

    @Test fun concurrentImageRequestsShareOneDownload() {
        server.enqueue(MockResponse().setBody("shared"))
        val url = server.url("/portrait.png").toString()
        val executor = Executors.newFixedThreadPool(6)
        try {
            val results = (1..6).map { executor.submit<String> { cache.imageBytes(url).decodeToString() } }
            results.forEach { assertEquals("shared", it.get(5, TimeUnit.SECONDS)) }
            assertEquals(1, server.requestCount)
        } finally {
            executor.shutdownNow()
        }
    }

    @Test fun expiredImageUsesEtagAndReceivesReplacement() {
        val url = server.url("/portrait.png").toString()
        server.enqueue(MockResponse().setBody("first").addHeader("Cache-Control", "max-age=0")
            .addHeader("ETag", "\"v1\""))
        assertEquals("first", cache.imageBytes(url).decodeToString())
        server.takeRequest()
        server.enqueue(MockResponse().setResponseCode(304).addHeader("Cache-Control", "max-age=0"))
        assertEquals("first", cache.imageBytes(url).decodeToString())
        assertEquals("\"v1\"", server.takeRequest().getHeader("If-None-Match"))
        server.enqueue(MockResponse().setBody("replacement").addHeader("Cache-Control", "max-age=60"))
        assertEquals("replacement", cache.imageBytes(url).decodeToString())
    }

    @Test fun expiredImageFallsBackOfflineButNotAfterServerDeletion() {
        val url = server.url("/portrait.png").toString()
        server.enqueue(MockResponse().setBody("saved").addHeader("Cache-Control", "max-age=0"))
        cache.imageBytes(url)
        server.enqueue(MockResponse().setResponseCode(503))
        assertEquals("saved", cache.imageBytes(url).decodeToString())
        server.enqueue(MockResponse().setResponseCode(404))
        assertThrows(IOException::class.java) { cache.imageBytes(url) }
    }

    @Test fun expiredImageCanBeReadWhenNetworkIsUnavailable() {
        val url = server.url("/portrait.png").toString()
        server.enqueue(MockResponse().setBody("saved").addHeader("Cache-Control", "max-age=0"))
        cache.imageBytes(url)
        server.shutdown()
        assertEquals("saved", cache.imageBytes(url).decodeToString())
    }

    @Test fun noStoreAndUrlVersionChangesAreHonored() {
        val url = server.url("/portrait.png").toString()
        repeat(2) {
            server.enqueue(MockResponse().setBody("private-$it").addHeader("Cache-Control", "no-store"))
            assertEquals("private-$it", cache.imageBytes(url).decodeToString())
        }
        for (version in 1..2) {
            server.enqueue(MockResponse().setBody("version-$version"))
            assertEquals("version-$version", cache.imageBytes("$url?v=$version").decodeToString())
        }
        assertEquals(4, server.requestCount)
    }

    @Test fun incompleteVideoIsNotKeptAndCanRetry() {
        val url = server.url("/loop.mp4").toString()
        server.enqueue(MockResponse().setBody("broken".repeat(1024))
            .setSocketPolicy(SocketPolicy.DISCONNECT_DURING_RESPONSE_BODY))
        assertThrows(IOException::class.java) { cache.videoFile(url) }
        assertTrue(temporary.root.resolve("playback").listFiles()!!.isEmpty())
        server.enqueue(MockResponse().setBody("complete"))
        val file = cache.videoFile(url)
        assertEquals("complete", file.readText())
        file.delete()
        assertEquals(2, server.requestCount)
    }

    @Test fun leastRecentlyUsedResourcesAreEvictedAndClearRemovesEverything() {
        cache.close()
        cache = PortraitMediaCache(temporary.root, maxBytes = 5000)
        for (index in 1..3) {
            server.enqueue(MockResponse().setBody("x".repeat(2500)))
            cache.imageBytes(server.url("/portrait-$index.png").toString())
        }
        assertTrue(cache.size() <= 5000)
        cache.clear()
        assertEquals(0L, cache.size())
        server.enqueue(MockResponse().setBody("new"))
        assertEquals("new", cache.imageBytes(server.url("/portrait-3.png").toString()).decodeToString())
        assertEquals(4, server.requestCount)
    }
}
