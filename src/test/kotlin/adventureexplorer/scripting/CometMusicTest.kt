package adventureexplorer.scripting

import adventureexplorer.audio.MidiOplRenderer
import adventureexplorer.model.ResourceNode
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test

/** Shadow of the Comet `MUS.PAK` songs (Infogrames ADLM) play as CMF through the OPL device. */
class CometMusicTest {
    private fun leaves(nodes: List<ResourceNode>): List<ResourceNode> =
        nodes.flatMap { if (it.isCategory) leaves(it.children) else listOf(it) }

    @Test fun `every MUS PAK song loads as MIDI and renders audible OPL output`() = runBlocking {
        val path = System.getenv("COMET_TEST_PATH")
        assumeTrue("Set COMET_TEST_PATH to the Shadow of the Comet game folder (SHADOW or MUSEE)", path != null)
        val manager = ScriptManager()
        try {
            val game = manager.detectGame(path!!)!!
            assertEquals("comet", game.engineId)
            val songs = leaves(game.resources).filter { it.type == "midi" }
            assertTrue("No songs listed", songs.isNotEmpty())
            for (song in songs) {
                val midi = manager.loadResource(path, song.id)?.midiData ?: error("${song.id} did not load")
                val audio = MidiOplRenderer.render(midi)
                assertTrue("${song.name} is silent", audio.samples.any { it != 0.toByte() })
                println("${song.name}: ${audio.durationMs / 1000} s")
                manager.releaseDecodedResources()
            }
        } finally { manager.close() }
    }
}
