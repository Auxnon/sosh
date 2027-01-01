package app.sosh.ui

import android.graphics.BitmapFactory
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.sosh.AppState
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

val COLORS = listOf(
    "FFDBAC", "F1C27D", "E8B796", "C68642", "8D5524", "4A3020",
    "302820", "F4F0E6", "A8B0BC", "40404A", "C04040", "E07040",
    "E0C040", "40A060", "4F7FC0", "8050C0", "E04080", "6A4A30",
)

/**
 * How someone looks (the server's `Sosh.Character`): height, skin, a face,
 * hair, clothes and a hat, most with a colour. The preview is drawn from the
 * front, to the measures of the game's model (`client/tools/gen_character.py`).
 */
@Composable
fun CreatorScreen(app: AppState, back: () -> Unit) {
    val spec = remember { JSONObject((app.me?.character ?: JSONObject()).toString()) }
    var version by remember { mutableIntStateOf(0) }
    val faces = rememberFaces(app.catalog.faces)
    val scroll = rememberScrollState()
    fun changed() { version++ }

    Page("Your look", back) {
        // read `version` so edits redraw
        val v = version
        Box(Modifier.fillMaxWidth().height(300.dp).background(Color(0xFF6F98C8)), contentAlignment = Alignment.Center) {
            Canvas(Modifier.size(260.dp, 300.dp)) {
                @Suppress("UNUSED_EXPRESSION") v
                drawCharacter(spec, faces[spec.optString("face")] ?: faces["smirk"])
            }
        }
        key(v) {
            Column(Modifier.weight(1f).verticalScroll(scroll).padding(12.dp)) {
                BodyControls(app, spec, faces) { changed() }
            }
        }
        Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.End) {
            TextButton(back) { Text("Cancel") }
            Button({ app.saveCharacter(spec) { back() } }) { Text("Save") }
        }
    }
}

/** The faces' pictures, by name: `client/faces`, packed in the app. One it doesn't have is left out. */
@Composable
private fun rememberFaces(names: List<String>): Map<String, ImageBitmap> {
    val assets = LocalContext.current.assets
    return remember(names) {
        names.mapNotNull { n ->
            runCatching { assets.open("$n.png").use { BitmapFactory.decodeStream(it) } }.getOrNull()?.let { n to it.asImageBitmap() }
        }.toMap()
    }
}

@Composable
private fun BodyControls(app: AppState, spec: JSONObject, faces: Map<String, ImageBitmap>, changed: () -> Unit) {
    val cat = app.catalog
    Text("Height ${(spec.optDouble("height", 1.0) * 100).toInt()}%", color = TextDim)
    Slider(
        spec.optDouble("height", 1.0).toFloat(), { spec.put("height", it.toDouble()); changed() },
        valueRange = 0.85f..1.2f,
    )
    Text("Skin", color = TextDim)
    Swatches(spec.optString("skin")) { spec.put("skin", it); changed() }
    Text("Face", color = TextDim, modifier = Modifier.padding(top = 10.dp, bottom = 4.dp))
    Faces(cat.faces, faces, spec) { spec.put("face", it); changed() }
    Option("Hair", cat.hair, spec.optString("hair", "none")) { spec.put("hair", it); changed() }
    Swatches(spec.optString("hair_color")) { spec.put("hair_color", it); changed() }
    for (slot in listOf("top", "bottom", "shoes", "hat")) {
        Option(slot.replaceFirstChar { it.uppercase() }, cat.clothes[slot] ?: listOf("none"), spec.optString(slot, "none")) {
            spec.put(slot, it); changed()
        }
        Swatches(spec.optString("${slot}_color")) { spec.put("${slot}_color", it); changed() }
    }
}

@Composable
private fun Option(title: String, options: List<String>, value: String, pick: (String) -> Unit) {
    Text(title, color = TextDim, modifier = Modifier.padding(top = 10.dp))
    ChipFlow(options, value, label = { it }, pick = pick)
}

@Composable
private fun Swatches(selected: String, pick: (String) -> Unit) {
    Column {
        COLORS.chunked(9).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.padding(vertical = 3.dp)) {
                row.forEach { c ->
                    Surface(
                        onClick = { pick(c) },
                        shape = CircleShape,
                        color = hex(c),
                        border = if (c.equals(selected, ignoreCase = true)) androidx.compose.foundation.BorderStroke(2.dp, Accent) else null,
                        modifier = Modifier.size(28.dp),
                    ) {}
                }
            }
        }
    }
}

/** Every face to pick from, on the skin chosen. */
@Composable
private fun Faces(names: List<String>, faces: Map<String, ImageBitmap>, spec: JSONObject, pick: (String) -> Unit) {
    val skin = hex(spec.optString("skin"), Color(0xFFE8B796))
    val now = spec.optString("face")
    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        names.forEach { n ->
            Surface(
                onClick = { pick(n) },
                shape = RoundedCornerShape(12.dp),
                color = skin,
                border = if (n == now) BorderStroke(3.dp, Accent) else null,
                modifier = Modifier.size(80.dp, 60.dp),
            ) {
                val im = faces[n]
                if (im == null) Box(contentAlignment = Alignment.Center) { Text(n, color = Color.Black, fontSize = 12.sp) }
                else Image(im, n, Modifier.padding(4.dp), filterQuality = FilterQuality.None)
            }
        }
    }
}

// -- the preview

/**
 * The character from the front, arms down. Everything's in the model's own
 * measures (blocks; `y` out from the middle, `z` up from the floor).
 */
private fun DrawScope.drawCharacter(spec: JSONObject, face: ImageBitmap?) {
    val tall = spec.optDouble("height", 1.0).toFloat()
    val skin = hex(spec.optString("skin"), Color(0xFFE8B796))
    // room for the tallest in a top hat
    val u = size.height / 1.95f
    val cx = size.width / 2
    val floor = size.height - 8
    // the body stretches with height, the head doesn't: it's lifted
    fun at(y: Float, z: Float) = Offset(cx + y * u, floor - z * tall * u)
    val lift = 0.85f * (tall - 1)
    fun onHead(y: Float, z: Float) = Offset(cx + y * u, floor - (z + lift) * u)
    fun shape(c: Color, pts: List<Offset>) = drawPath(Path().apply {
        moveTo(pts[0].x, pts[0].y); pts.drop(1).forEach { lineTo(it.x, it.y) }; close()
    }, c)
    // the same on both sides: y, z, y, z...
    fun both(c: Color, vararg p: Float, place: (Float, Float) -> Offset = ::at) {
        for (side in listOf(-1, 1)) shape(c, (p.indices step 2).map { place(p[it] * side, p[it + 1]) })
    }
    fun middle(c: Color, vararg p: Float, place: (Float, Float) -> Offset = ::at) {
        val right = (p.indices step 2).map { p[it] to p[it + 1] }
        shape(c, right.map { place(it.first, it.second) } + right.reversed().map { place(-it.first, it.second) })
    }
    fun oval(c: Color, y: Float, z: Float, ry: Float, rz: Float) {
        val m = onHead(y, z)
        drawOval(c, Offset(m.x - ry * u, m.y - rz * u), Size(ry * 2 * u, rz * 2 * u))
    }
    fun worn(slot: String) = spec.optString(slot, "none")
    fun colour(slot: String) = hex(spec.optString("${slot}_color"))

    val hair = worn("hair")
    val hairColor = colour("hair")
    // long hair hangs behind everything
    if (hair == "long") middle(hairColor, 0.3f, 1.2f, 0.29f, 0.8f, 0.2f, 0.68f, place = ::onHead)

    // legs and feet
    both(skin, 0.01f, 0.43f, 0.14f, 0.45f, 0.15f, 0.07f, 0.065f, 0.07f)
    both(skin, 0.06f, 0.08f, 0.155f, 0.08f, 0.17f, 0f, 0.05f, 0f)
    val shoes = worn("shoes")
    if (shoes != "none") {
        if (shoes == "boots") both(colour("shoes"), 0.05f, 0.2f, 0.16f, 0.2f, 0.16f, 0.05f, 0.055f, 0.05f)
        both(colour("shoes"), 0.055f, 0.08f, 0.16f, 0.08f, 0.175f, 0f, 0.045f, 0f)
    }
    val bottom = worn("bottom")
    when (bottom) {
        "pants" -> both(colour("bottom"), 0f, 0.43f, 0f, 0.52f, 0.145f, 0.52f, 0.157f, 0.07f, 0.058f, 0.07f)
        "shorts" -> both(colour("bottom"), 0f, 0.42f, 0f, 0.52f, 0.145f, 0.52f, 0.158f, 0.28f, 0.03f, 0.28f)
    }

    // torso, neck and arms
    val top = worn("top")
    val shirt = if (top == "none") skin else colour("top")
    middle(skin, 0.05f, 0.95f, 0.05f, 0.85f, 0.11f, 0.834f, 0.13f, 0.72f, 0.138f, 0.45f, 0.06f, 0.42f)
    both(skin, 0.1f, 0.83f, 0.17f, 0.8f, 0.245f, 0.5f, 0.235f, 0.41f, 0.185f, 0.41f, 0.17f, 0.5f, 0.115f, 0.7f)
    if (top != "none") {
        middle(shirt, 0.065f, 0.852f, 0.115f, 0.838f, 0.135f, 0.72f, 0.145f, 0.45f)
        if (top == "tee") both(shirt, 0.1f, 0.838f, 0.178f, 0.81f, 0.21f, 0.69f, 0.12f, 0.66f)
        else both(shirt, 0.1f, 0.838f, 0.18f, 0.81f, 0.255f, 0.51f, 0.165f, 0.49f, 0.115f, 0.7f)
        if (top == "jacket") {
            middle(shirt, 0.066f, 0.9f, 0.08f, 0.84f)
            drawLine(Color.Black.copy(alpha = 0.3f), at(0f, 0.89f), at(0f, 0.45f), 3f)
        }
        // the arms' edge against the body
        for (side in listOf(-1, 1)) drawLine(Color.Black.copy(alpha = 0.18f), at(side * 0.125f, 0.75f), at(side * 0.14f, 0.62f), 2f)
    }
    if (bottom == "skirt") middle(colour("bottom"), 0.14f, 0.52f, 0.15f, 0.45f, 0.21f, 0.26f)

    // head
    val headZ = 1.18f
    for (side in listOf(-1, 1)) oval(skin, side * 0.3f, 1.162f, 0.07f, 0.08f)
    if (hair == "bob") oval(hairColor, 0f, headZ, 0.345f, 0.31f)
    oval(skin, 0f, headZ, 0.3f, 0.265f)
    if (face != null) {
        // the picture wraps 54 degrees round each way, and 45 up and down
        val w = 0.3f * 0.81f * 2
        val h = 0.265f * 0.71f * 2
        val a = onHead(-w / 2, headZ + h / 2)
        drawImage(
            face, dstOffset = IntOffset(a.x.roundToInt(), a.y.roundToInt()),
            dstSize = IntSize((w * u).roundToInt(), (h * u).roundToInt()), filterQuality = FilterQuality.None,
        )
    }
    // the top of the head's round, from `z` up, grown a little
    fun cap(c: Color, grow: Float, z: Float) {
        val a = onHead(-0.3f - grow, headZ + 0.265f + grow)
        clipRect(bottom = onHead(0f, z).y) { drawOval(c, a, Size((0.3f + grow) * 2 * u, (0.265f + grow) * 2 * u)) }
    }
    if (hair != "none") {
        cap(hairColor, if (hair == "bob") 0.045f else 0.022f, 1.31f)
        if (worn("hat") == "none") when (hair) {
            "tuft" -> for (i in -1..1) shape(hairColor, listOf(onHead(i * 0.06f - 0.045f, 1.43f), onHead(i * 0.1f, 1.57f - abs(i) * 0.05f), onHead(i * 0.06f + 0.045f, 1.43f)))
            "spikes" -> for (i in -3..3) {
                val a = Math.toRadians(90.0 - i * 27.0)
                fun out(k: Double, d: Double) = onHead((cos(k) * (0.3 + d)).toFloat(), headZ + (sin(k) * (0.265 + d)).toFloat())
                shape(hairColor, listOf(out(a - 0.22, 0.01), out(a, 0.17), out(a + 0.22, 0.01)))
            }
        }
    }
    when (worn("hat")) {
        "cap" -> {
            cap(colour("hat"), 0.035f, 1.3f)
            drawOval(colour("hat"), onHead(-0.2f, 1.325f), Size(0.4f * u, 0.07f * u))
        }
        "beanie" -> {
            cap(colour("hat"), 0.045f, 1.3f)
            val a = onHead(-0.33f, 1.345f)
            drawRoundRect(colour("hat"), a, Size(0.66f * u, 0.075f * u), CornerRadius(10f))
            oval(colour("hat"), 0f, 1.51f, 0.06f, 0.055f)
        }
        "tophat" -> {
            middle(colour("hat"), 0.25f, 1.61f, 0.23f, 1.46f, 0.25f, 1.34f, place = ::onHead)
            middle(colour("hat"), 0.39f, 1.362f, 0.39f, 1.34f, place = ::onHead)
        }
    }
}
