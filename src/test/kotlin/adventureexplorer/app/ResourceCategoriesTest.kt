package adventureexplorer.app

import adventureexplorer.model.ExportCategory
import adventureexplorer.model.ResourceCategories
import adventureexplorer.model.ResourceNode
import org.junit.Assert.*
import org.junit.Test

class ResourceCategoriesTest {
    private val background = ResourceNode("room_bg_1", "Background", "image")
    private val sprite = ResourceNode("cost:1", "Costume", "animation")
    private val palette = ResourceNode("pal_1", "Background palette", "palette")
    private val tree = listOf(
        ResourceNode("rooms", "Rooms", "category", listOf(
            ResourceNode("room_1", "Room 1", "category", listOf(background, palette,
                ResourceNode("notes", "Background notes", "text"))),
            ResourceNode("room_2", "Room 2", "category", listOf(ResourceNode("empty", "Empty", "category")))
        )),
        ResourceNode("actors", "Sprites & Animations", "category", listOf(sprite,
            ResourceNode("pixels", "Frame", "image"))),
        ResourceNode("anim", "Intro", "animation"),
        ResourceNode("icon", "Inventory icon", "image"),
        ResourceNode("sfx", "Sound effect", "sound"),
        ResourceNode("song", "Song", "midi"),
        ResourceNode("raw", "Raw data", "data")
    )

    @Test fun `category counts use types and inherit background and sprite roles`() {
        val counts = ResourceCategories.counts(tree)
        assertEquals(1, counts[ExportCategory.BACKGROUNDS])
        assertEquals(2, counts[ExportCategory.SPRITES])
        assertEquals(2, counts[ExportCategory.ANIMATIONS])
        assertEquals(3, counts[ExportCategory.IMAGES])
        assertEquals(1, counts[ExportCategory.PALETTES])
        assertEquals(1, counts[ExportCategory.SOUNDS])
        assertEquals(1, counts[ExportCategory.MUSIC])
        assertEquals(1, counts[ExportCategory.TEXT])
        assertEquals(1, counts[ExportCategory.DATA])
    }

    @Test fun `filter retains only matching leaves and their ancestor hierarchy`() {
        val filtered = ResourceCategories.filter(tree, ExportCategory.BACKGROUNDS)
        assertEquals(1, filtered.size)
        assertEquals("rooms", filtered.single().id)
        val room = filtered.single().children.single()
        assertEquals("room_1", room.id)
        assertEquals(listOf(background), room.children)
        assertEquals(2, tree.first().children.size)
        assertEquals(3, tree.first().children.first().children.size)
    }

    @Test fun `sprite animations appear in both relevant categories`() {
        val sprites = ResourceCategories.filter(tree, ExportCategory.SPRITES)
        assertEquals(listOf(sprite, tree[1].children[1]), sprites.single().children)
        val animations = ResourceCategories.filter(tree, ExportCategory.ANIMATIONS)
        assertEquals(listOf(sprite), animations.first().children)
        assertEquals("anim", animations.last().id)
    }

    @Test fun `roles are inferred from folder labels and delimited identifiers`() {
        val nodes = listOf(
            ResourceNode("backgrounds", "Room views", "category", listOf(ResourceNode("1", "Room", "image"))),
            ResourceNode("spr_2", "Frame", "image"),
            ResourceNode("object", "A sprite", "image"),
            ResourceNode("diagram", "BackgroundSprite diagram", "image")
        )
        assertEquals(1, ResourceCategories.counts(nodes)[ExportCategory.BACKGROUNDS])
        assertEquals(2, ResourceCategories.counts(nodes)[ExportCategory.SPRITES])
        assertTrue(ResourceCategories.filter(nodes, ExportCategory.SOUNDS).isEmpty())
        assertTrue(ResourceCategories.counts(emptyList()).isEmpty())
    }
    @Test fun `UI folders support image counts and export filtering`() {
        val icon = ResourceNode("button", "Button", "image")
        val nodes = listOf(ResourceNode("lgop2_ui", "UI (1)", "category", listOf(icon)))
        val counts = ResourceCategories.counts(nodes)
        assertEquals(1, counts[ExportCategory.UI])
        assertEquals(1, counts[ExportCategory.IMAGES])
        assertEquals(listOf(icon), ResourceCategories.filter(nodes, ExportCategory.UI).single().children)
        assertTrue(ResourceCategories.filter(nodes, ExportCategory.SPRITES).isEmpty())
    }


    @Test fun `composites have their own category and remain images`() {
        val scene = ResourceNode("comp:1", "Composite", "composite")
        val nodes = listOf(ResourceNode("room", "Room 1", "category", listOf(background, scene)))
        assertEquals(1, ResourceCategories.counts(nodes)[ExportCategory.COMPOSITES])
        assertEquals(2, ResourceCategories.counts(nodes)[ExportCategory.IMAGES])
        assertEquals(listOf(scene), ResourceCategories.filter(nodes, ExportCategory.COMPOSITES).single().children)
    }

    @Test fun `blank search without a category returns the tree unchanged`() {
        assertSame(tree, ResourceCategories.filter(tree, null, "  "))
    }

    @Test fun `search matches names and ids case-insensitively and keeps ancestors`() {
        val result = ResourceCategories.filter(tree, null, "COSTUME")
        assertEquals(listOf("actors"), result.map { it.id })
        assertEquals(listOf(sprite), result.single().children)
        assertEquals(listOf(sprite), ResourceCategories.filter(tree, null, "cost:1").single().children)
    }

    @Test fun `every search term must match across the folder path`() {
        val result = ResourceCategories.filter(tree, null, "room 1 notes")
        val room = result.single().children.single()
        assertEquals("room_1", room.id)
        assertEquals(listOf("notes"), room.children.map { it.id })
        assertTrue(ResourceCategories.filter(tree, null, "room notes sound").isEmpty())
    }

    @Test fun `folder name matches keep its whole non-empty subtree`() {
        val room = ResourceCategories.filter(tree, null, "room 1").single().children.single()
        assertEquals(listOf("room_bg_1", "pal_1", "notes"), room.children.map { it.id })
    }

    @Test fun `search combines with a category`() {
        val result = ResourceCategories.filter(tree, ExportCategory.IMAGES, "frame")
        assertEquals(listOf("pixels"), result.single().children.map { it.id })
        assertTrue(ResourceCategories.filter(tree, ExportCategory.SOUNDS, "frame").isEmpty())
    }
}
